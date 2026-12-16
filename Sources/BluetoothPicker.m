#import "BluetoothPicker.h"
#import "PairEngine.h"
#import "ScreenLabels.h"
#import <IOBluetooth/IOBluetooth.h>
#import <math.h>

static NSString *pickerAddress(NSString *value) {
    NSString *s = [value.uppercaseString stringByReplacingOccurrencesOfString:@"-" withString:@":"];
    if (s.length != 17) return nil;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if ((i % 3 == 2) ? c != ':' : !((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F'))) return nil;
    }
    return s;
}

static BOOL pickerMini(NSString *name) {
    if (!name.length) return NO;
    NSString *flat = [name.lowercaseString stringByReplacingOccurrencesOfString:@" " withString:@""];
    NSRange match = [flat rangeOfString:@"minitoo"];
    if (match.location == NSNotFound) return NO;
    // Avoid unrelated names such as “MiniTools”. Some Macs omit the space
    // before Audio, while others put a dash there.
    NSString *tail = [flat substringFromIndex:NSMaxRange(match)];
    return !tail.length || [tail hasPrefix:@"audio"] ||
        ![[NSCharacterSet letterCharacterSet] characterIsMember:[tail characterAtIndex:0]];
}

static NSString *pickerSuffix(NSString *address, NSArray<NSString *> *others) {
    NSString *compact = [address stringByReplacingOccurrencesOfString:@":" withString:@""];
    for (NSUInteger n = 4; n < compact.length; n += 2) {
        NSString *suffix = [compact substringFromIndex:compact.length - n];
        BOOL unique = YES;
        for (NSString *other in others) {
            if (![other isEqual:address] &&
                [[other stringByReplacingOccurrencesOfString:@":" withString:@""] hasSuffix:suffix]) {
                unique = NO;
                break;
            }
        }
        if (unique) return suffix;
    }
    return compact;
}

// A baseband connection, screen endpoint or HFP connection alone is insufficient.
// Never construct a Core Audio UID from the name or address. Join real live
// outputs to paired, connected devices by their complete Bluetooth addresses.
static NSDictionary<NSString *,NSString *> *pickerOutputs(NSArray<NSDictionary *> *outputs, NSSet *connected) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    NSMutableSet *ambiguous = [NSMutableSet set];
    for (NSDictionary *entry in outputs) {
        NSString *uid = entry[@"uid"];
        double rate = [entry[@"sampleRate"] doubleValue];
        if (!uid.length || [uid.lowercaseString hasSuffix:@":input"] || !pickerMini(entry[@"name"]) ||
            ![entry[@"bluetooth"] boolValue] || [entry[@"channels"] unsignedIntegerValue] != 2 ||
            !isfinite(rate) || rate < 32000) continue;
        NSString *address = pickerAddress([ScreenLabels addressForAudioUID:uid]);
        if (!address || ![connected containsObject:address]) continue;
        if (result[address] && ![result[address] isEqual:uid]) [ambiguous addObject:address];
        result[address] = uid;
    }
    [result removeObjectsForKeys:ambiguous.allObjects];
    return result;
}

static BOOL pickerReady(NSDictionary *outputs, NSString *left, NSString *right) {
    return left.length && right.length && ![left isEqual:right] &&
        [outputs[left] length] && [outputs[right] length] && ![outputs[left] isEqual:outputs[right]];
}

@interface PickerRows : NSView
@end
@implementation PickerRows
- (BOOL)isFlipped { return YES; }
@end

@interface PickerButton : NSButton
@property (copy) NSString *address;
@end
@implementation PickerButton
@end

static NSTextField *pickerText(NSString *title, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *label = [NSTextField labelWithString:title];
    label.font = [NSFont systemFontOfSize:size weight:weight];
    label.textColor = color;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

static void place(NSView *parent, NSView *child, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    child.frame = NSMakeRect(x,y,w,h);
    [parent addSubview:child];
}

@interface BluetoothPicker () <IOBluetoothDeviceInquiryDelegate, IOBluetoothDevicePairDelegate>
@property (weak) NSWindow *parent;
@property (strong) NSPanel *sheet;
@property (strong) NSTimer *timer;
@property (copy) void (^done)(NSString *, NSString *);
@property (strong) IOBluetoothDeviceInquiry *inquiry;
@property (strong) IOBluetoothDevicePair *pair;
@property (strong) NSAlert *prompt;
@property (strong) NSMutableDictionary<NSString *,IOBluetoothDevice *> *nearby;
@property (copy) NSDictionary<NSString *,IOBluetoothDevice *> *devices;
@property (copy) NSDictionary<NSString *,NSString *> *outputs;
@property (copy) NSArray *rows;
@property (copy) NSString *left, *right, *targetAddress;
@property (strong) IOBluetoothDevice *target;
@property NSTimeInterval deadline;
@property NSUInteger generation, attempt;
@property BOOL opening, opened, identifying, previewed;
@property (strong) NSButton *scan, *identify, *apply, *swap;
@property (strong) NSPopUpButton *leftMenu, *rightMenu;
@property (strong) NSTextField *status;
@property (strong) PickerRows *list;
@property (strong) NSScrollView *scroll;
@end

@implementation BluetoothPicker

- (void)message:(NSString *)text {
    self.status.stringValue = text ?: @"";
    self.status.toolTip = text;
}

- (void)makeSheet {
    self.sheet = [[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,520,430)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    self.sheet.releasedWhenClosed = NO;
    self.sheet.title = @"配对 MiniToo";
    PickerRows *body = [[PickerRows alloc] initWithFrame:self.sheet.contentView.bounds];
    self.sheet.contentView = body;
    place(body,pickerText(@"MiniToo 音箱",21,NSFontWeightSemibold,NSColor.labelColor),22,15,258,32);
    self.scan = [NSButton buttonWithTitle:@"搜索附近" target:self action:@selector(search:)];
    place(body,self.scan,382,14,119,32);
    self.scroll = [NSScrollView new];
    self.scroll.borderType = NSBezelBorder;
    self.scroll.hasVerticalScroller = YES;
    self.scroll.autohidesScrollers = YES;
    self.scroll.drawsBackground = NO;
    place(body,self.scroll,22,58,476,172);
    self.list = [[PickerRows alloc] initWithFrame:NSMakeRect(0,0,454,170)];
    self.scroll.documentView = self.list;
    self.status = [NSTextField wrappingLabelWithString:@""];
    self.status.font = [NSFont systemFontOfSize:12];
    self.status.textColor = NSColor.secondaryLabelColor;
    self.status.maximumNumberOfLines = 2;
    place(body,self.status,24,238,472,36);
    self.leftMenu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.rightMenu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (int i=0;i<2;i++) {
        NSPopUpButton *menu = i ? self.rightMenu : self.leftMenu;
        menu.target = self;
        menu.action = @selector(choose:);
        [menu setAccessibilityLabel:i ? @"右声道音箱" : @"左声道音箱"];
        place(body,pickerText(i ? @"R" : @"L",21,NSFontWeightBold,
            i ? NSColor.systemOrangeColor : NSColor.systemBlueColor),i ? 289 : 23,282,24,31);
        place(body,menu,i ? 312 : 46,282,188,31);
    }
    self.swap = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.left.arrow.right"
        accessibilityDescription:@"交换左右音箱"] target:self action:@selector(exchange:)];
    self.swap.toolTip = @"交换左右音箱";
    [self.swap setAccessibilityLabel:self.swap.toolTip];
    place(body,self.swap,239,282,42,31);
    self.identify = [NSButton buttonWithTitle:@"亮屏识别" target:self action:@selector(identify:)];
    self.identify.toolTip = @"在选中的两台音箱上显示临时 L 和 R";
    place(body,self.identify,18,318,108,31);
    NSBox *line = [NSBox new];
    line.boxType = NSBoxSeparator;
    place(body,line,0,362,520,1);
    NSButton *settings = [NSButton buttonWithTitle:@"蓝牙设置…" target:self action:@selector(settings:)];
    place(body,settings,18,380,115,32);
    NSButton *cancel = [NSButton buttonWithTitle:@"取消" target:self action:@selector(cancelAction:)];
    cancel.keyEquivalent = @"\e";
    place(body,cancel,296,380,89,32);
    self.apply = [NSButton buttonWithTitle:@"使用双箱" target:self action:@selector(accept:)];
    place(body,self.apply,386,380,116,32);
    self.sheet.initialFirstResponder = self.scan;
}

- (void)presentForWindow:(NSWindow *)window left:(NSString *)leftUID right:(NSString *)rightUID
              completion:(void (^)(NSString *,NSString *))done {
    if (self.sheet || !window || window.attachedSheet || !done) return;
    self.generation++;
    self.parent = window;
    self.done = done;
    self.nearby = [NSMutableDictionary dictionary];
    self.left = leftUID.length ? [ScreenLabels addressForAudioUID:leftUID] : nil;
    self.right = rightUID.length ? [ScreenLabels addressForAudioUID:rightUID] : nil;
    if ([self.left isEqual:self.right]) self.right = nil;
    [self makeSheet];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(parentClosing:)
        name:NSWindowWillCloseNotification object:window];
    [window beginSheet:self.sheet completionHandler:nil];
    [self reload];
    [self message:self.ready ? @"两台音箱均可播放。可用「亮屏识别」核对左右。" :
        @"让音箱进入蓝牙配对模式，再点「搜索附近」。"];
    __weak BluetoothPicker *weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        [weakSelf reload];
    }];
}
- (void)settings:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.BluetoothSettings"]];
}
- (void)parentClosing:(NSNotification *)note { [self cancel]; }
- (void)cancelAction:(id)sender { [self cancel]; }
- (void)cancel {
    // A preview is a real static screen write. If still in flight, its
    // completion must release the control channel before we restore L/R.
    BOOL restore = self.previewed && !self.identifying;
    self.previewed = NO;
    self.generation++;
    [self.timer invalidate];
    self.timer = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowWillCloseNotification object:self.parent];
    [self stopInquiry];
    [self clearAttempt];
    self.identifying = NO;
    self.done = nil;
    if (self.sheet.sheetParent) [self.sheet.sheetParent endSheet:self.sheet];
    self.sheet = nil;
    self.parent = nil;
    self.nearby = nil;
    self.devices = nil;
    self.outputs = nil;
    self.rows = nil;
    self.left = self.right = nil;
    // On confirmation, let the caller commit the new audio route first.
    if (restore && self.didPreview) dispatch_async(dispatch_get_main_queue(),self.didPreview);
}
- (void)dealloc {
    [_timer invalidate];
    _inquiry.delegate = nil;
    [_inquiry stop];
    _pair.delegate = nil;
}

- (BOOL)ready { return pickerReady(self.outputs,self.left,self.right); }
- (BOOL)busy { return self.identifying || self.targetAddress.length; }
- (void)refreshControls {
    self.scan.title = self.inquiry ? @"停止搜索" : @"搜索附近";
    self.scan.enabled = !self.busy;
    self.leftMenu.enabled = self.rightMenu.enabled = self.outputs.count > 0 && !self.busy;
    self.swap.enabled = self.ready && !self.busy;
    self.identify.enabled = self.apply.enabled = self.ready && !self.busy;
    for (NSView *child in self.list.subviews) {
        if ([child isKindOfClass:PickerButton.class]) ((PickerButton *)child).enabled = !self.busy;
    }
}

- (void)renderList:(NSArray<NSDictionary *> *)rows {
    if ([self.rows isEqual:rows]) return;
    self.rows = rows;
    for (NSView *child in self.list.subviews.copy) [child removeFromSuperview];
    CGFloat height = MAX(170,rows.count * 56);
    [self.list setFrameSize:NSMakeSize(454,height)];
    if (!rows.count) {
        NSTextField *empty = pickerText(@"尚未发现 MiniToo",14,NSFontWeightRegular,NSColor.secondaryLabelColor);
        empty.alignment = NSTextAlignmentCenter;
        place(self.list,empty,10,74,434,24);
        return;
    }
    CGFloat y = 0;
    for (NSDictionary *r in rows) {
        if (y) {
            NSBox *line = [NSBox new]; line.boxType = NSBoxSeparator;
            place(self.list,line,12,y-1,430,1);
        }
        NSString *address = r[@"address"];
        NSTextField *name = pickerText(r[@"name"],14,NSFontWeightMedium,NSColor.labelColor);
        name.toolTip = r[@"name"];
        place(self.list,name,12,y+6,211,22);
        NSTextField *suffix = pickerText(r[@"suffix"],13,NSFontWeightMedium,NSColor.secondaryLabelColor);
        suffix.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
        place(self.list,suffix,225,y+7,107,21);
        place(self.list,pickerText(r[@"status"],12,NSFontWeightRegular,NSColor.secondaryLabelColor),12,y+29,315,21);
        if ([r[@"action"] length]) {
            PickerButton *button = [[PickerButton alloc] initWithFrame:NSZeroRect];
            button.bezelStyle = NSBezelStylePush;
            button.title = r[@"action"];
            button.address = address;
            button.target = self;
            button.action = @selector(connect:);
            [button setAccessibilityLabel:[NSString stringWithFormat:@"%@ MiniToo %@",button.title,r[@"suffix"]]];
            place(self.list,button,332,y+12,117,32);
        }
        y += 56;
    }
}

- (void)populate:(NSPopUpButton *)menu selected:(NSString *)address {
    NSArray *addresses = [self.outputs.allKeys sortedArrayUsingSelector:@selector(compare:)];
    [menu removeAllItems];
    [menu addItemWithTitle:address.length && !self.outputs[address] ?
        [NSString stringWithFormat:@"%@ · 未就绪",pickerSuffix(address,self.devices.allKeys)] : @"选择音箱…"];
    menu.lastItem.enabled = NO;
    for (NSString *item in addresses) {
        [menu addItemWithTitle:[NSString stringWithFormat:@"MiniToo · %@",pickerSuffix(item,self.devices.allKeys)]];
        menu.lastItem.representedObject = item;
    }
    NSInteger index = address.length ? [menu indexOfItemWithRepresentedObject:address] : 0;
    [menu selectItemAtIndex:MAX(0,index)];
}
- (void)renderSelection {
    [self populate:self.leftMenu selected:self.left];
    [self populate:self.rightMenu selected:self.right];
    [self refreshControls];
}
- (void)choose:(NSPopUpButton *)sender {
    if (self.busy) return;
    NSString *selected = sender.selectedItem.representedObject;
    if (!selected.length || !self.outputs[selected]) return;
    if (sender == self.leftMenu) {
        if ([selected isEqual:self.right]) self.right = self.left;
        self.left = selected;
    } else {
        if ([selected isEqual:self.left]) self.left = self.right;
        self.right = selected;
    }
    [self renderSelection];
    [self message:self.ready ? @"已选择左右音箱，可用「亮屏识别」核对。" : @"请选择另一台音箱。"];
}
- (void)exchange:(id)sender {
    if (self.busy || !self.ready) return;
    NSString *old = self.left;
    self.left = self.right;
    self.right = old;
    [self renderSelection];
    [self message:@"已交换选择，点「亮屏识别」可重新显示字母。"];
}

- (void)reload {
    if (!self.sheet) return;
    NSMutableDictionary<NSString *,IOBluetoothDevice *> *devices = self.nearby.mutableCopy;
    NSMutableSet *connected = [NSMutableSet set], *paired = [NSMutableSet set];
    for (IOBluetoothDevice *d in [IOBluetoothDevice pairedDevices]) {
        NSString *address = pickerAddress(d.addressString);
        if (!address || !pickerMini(d.name)) continue;
        devices[address] = d;
        [paired addObject:address];
        if (d.isConnected) [connected addObject:address];
    }
    NSArray *addresses = [devices.allKeys sortedArrayUsingSelector:@selector(compare:)];
    NSDictionary *outputs = pickerOutputs([PairEngine outputDevices],connected);
    BOOL changed = ![self.outputs isEqual:outputs] || ![[self.devices.allKeys sortedArrayUsingSelector:@selector(compare:)] isEqual:addresses];
    BOOL wasReady = self.ready;
    self.devices = devices;
    self.outputs = outputs;
    if (changed) {
        NSArray *music = [outputs.allKeys sortedArrayUsingSelector:@selector(compare:)];
        if (music.count == 2) {
            if (!self.left) self.left = [music[0] isEqual:self.right] ? music[1] : music[0];
            if (!self.right) self.right = [music[0] isEqual:self.left] ? music[1] : music[0];
        }
        [self renderSelection];
        if (!self.busy && !self.inquiry && wasReady != self.ready)
            [self message:self.ready ? @"两台音箱均可播放。" : @"音频连接已变化，请重新核对左右音箱。"];
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *address in addresses) {
        IOBluetoothDevice *d = devices[address];
        BOOL known = [paired containsObject:address], online = [connected containsObject:address];
        NSString *state = outputs[address] ? @"双声道 · 可播放" : online ? @"已连接 · 等待音乐模式" :
            known ? @"已配对 · 未连接" : @"附近设备";
        NSString *action = outputs[address] ? @"" : online ? @"蓝牙设置…" : known ? @"连接" : @"配对并连接";
        [rows addObject:@{@"address":address, @"name":d.name ?: @"MiniToo",
                          @"suffix":pickerSuffix(address,addresses), @"status":state, @"action":action}];
    }
    [self renderList:rows];
    [self advanceAttempt];
    [self refreshControls];
}

- (void)identify:(id)sender {
    if (self.busy) return;
    [self reload];
    if (!self.ready) return;
    [self stopInquiry];
    self.identifying = YES;
    self.previewed = YES;
    dispatch_block_t restore = self.didPreview;
    [self refreshControls];
    [self message:@"正在发送 L、R…"];
    NSUInteger generation = self.generation;
    NSString *left = self.left, *right = self.right;
    [ScreenLabels sendLeft:left right:right completion:^(BOOL l, BOOL r, NSString *detail) {
        if (generation != self.generation || !self.sheet) {
            if (restore) dispatch_async(dispatch_get_main_queue(),restore);
            return;
        }
        self.identifying = NO;
        [self reload];
        if (![left isEqual:self.left] || ![right isEqual:self.right] || !self.ready)
            [self message:@"音箱连接已变化，请重新识别。"];
        else [self message:l && r ? @"两台小屏已确认 L、R。摆位相反时请交换左右。" :
              detail.length ? detail : @"小屏未确认，请检查连接后重试。"];
    }];
}

- (void)accept:(id)sender {
    if (self.busy || !self.ready) return;
    NSString *left = self.outputs[self.left], *right = self.outputs[self.right];
    [self reload];
    if (!self.ready || ![self.outputs[self.left] isEqual:left] || ![self.outputs[self.right] isEqual:right]) {
        [self message:@"音频连接已变化，请重新核对后再选择。"];
        return;
    }
    void (^done)(NSString *,NSString *) = self.done;
    [self cancel];
    if (done) done(left,right);
}

- (void)stopInquiry {
    self.inquiry.delegate = nil;
    [self.inquiry stop];
    self.inquiry = nil;
}
- (void)search:(id)sender {
    if (self.busy) return;
    if (self.inquiry) {
        [self stopInquiry];
        [self message:@"已停止搜索。"];
    } else {
        [self.nearby removeAllObjects];
        self.inquiry = [IOBluetoothDeviceInquiry inquiryWithDelegate:self];
        self.inquiry.searchType = kIOBluetoothDeviceSearchClassic;
        self.inquiry.inquiryLength = 8;
        self.inquiry.updateNewDeviceNames = YES;
        if (!self.inquiry || [self.inquiry start] != kIOReturnSuccess) {
            [self stopInquiry];
            [self message:@"无法搜索。请在系统设置中打开蓝牙，并允许本 App 使用蓝牙。"];
        } else [self message:@"正在搜索，请将 MiniToo 设为蓝牙配对模式…"];
    }
    [self reload];
}

- (void)rememberDevice:(IOBluetoothDevice *)d {
    NSString *address = pickerAddress(d.addressString);
    if (address && pickerMini(d.name)) self.nearby[address] = d;
}
- (void)deviceInquiryDeviceFound:(IOBluetoothDeviceInquiry *)sender device:(IOBluetoothDevice *)device {
    // Never issue a remote name request during inquiry. Use only cached names
    // and the inquiry's own name-update notifications.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.inquiry == sender) [self rememberDevice:device];
    });
}
- (void)deviceInquiryDeviceNameUpdated:(IOBluetoothDeviceInquiry *)sender device:(IOBluetoothDevice *)device
                      devicesRemaining:(uint32_t)remaining {
    [self deviceInquiryDeviceFound:sender device:device];
}
- (void)deviceInquiryComplete:(IOBluetoothDeviceInquiry *)sender error:(IOReturn)error aborted:(BOOL)aborted {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.inquiry != sender) return;
        for (IOBluetoothDevice *d in sender.foundDevices) [self rememberDevice:d];
        sender.delegate = nil;
        self.inquiry = nil;
        if (self.targetAddress) {
            [self beginAttempt];
            return;
        }
        [self reload];
        [self message:error ? @"搜索中断，请检查蓝牙后重试。" :
            !self.devices.count ? @"未找到 MiniToo。请让音箱进入配对模式后重新搜索。" :
            self.ready ? @"两台音箱均可播放。" : @"搜索完成。请连接两台 MiniToo 音频设备。"];
    });
}

- (void)clearAttempt {
    self.attempt++;
    self.targetAddress = nil;
    self.pair.delegate = nil;
    // IOBluetoothDevicePair.stop can tear down a connection. Only abort an
    // unpaired, idle attempt. Never close a live or previously paired link.
    if (self.pair && !self.target.isPaired && !self.target.isConnected) [self.pair stop];
    self.pair = nil;
    if (self.prompt.window.sheetParent)
        [self.prompt.window.sheetParent endSheet:self.prompt.window returnCode:NSModalResponseCancel];
    self.prompt = nil;
    self.target = nil;
    self.opened = self.opening = NO;
    self.deadline = 0;
}
- (void)finishAttempt:(NSString *)message {
    [self clearAttempt];
    [self message:message];
    [self refreshControls];
}
- (void)connect:(PickerButton *)sender {
    if (self.busy || !sender.address.length) return;
    IOBluetoothDevice *d = self.devices[sender.address];
    if (!d || !pickerMini(d.name) || ![pickerAddress(d.addressString) isEqual:sender.address]) return;
    if (self.outputs[sender.address]) return;
    if (d.isConnected && d.isPaired) { [self settings:nil]; return; }
    self.targetAddress = sender.address;
    self.target = d;
    self.attempt++;
    [self refreshControls];
    if (self.inquiry) {
        self.deadline = NSProcessInfo.processInfo.systemUptime + 6;
        [self message:@"正在结束搜索…"];
        if ([self.inquiry stop] == kIOReturnSuccess) return;
        [self stopInquiry];
    }
    [self beginAttempt];
}

- (void)beginAttempt {
    if (!self.target || ![pickerAddress(self.target.addressString) isEqual:self.targetAddress] ||
        !pickerMini(self.target.name)) {
        [self finishAttempt:@"音箱已变化，请重新搜索。"];
        return;
    }
    self.deadline = NSProcessInfo.processInfo.systemUptime + 16;
    if (self.target.isPaired) {
        [self advanceAttempt];
        return;
    }
    self.pair = [IOBluetoothDevicePair pairWithDevice:self.target];
    self.pair.delegate = self;
    self.deadline = NSProcessInfo.processInfo.systemUptime + 60;
    [self message:[NSString stringWithFormat:@"正在配对 MiniToo %@…",pickerSuffix(self.targetAddress,self.devices.allKeys)]];
    if (!self.pair || [self.pair start] != kIOReturnSuccess)
        [self finishAttempt:@"无法开始配对。请检查蓝牙权限或在「蓝牙设置」中配对。"];
}
- (void)advanceAttempt {
    if (!self.targetAddress) return;
    if (self.outputs[self.targetAddress] && !self.pair) {
        [self finishAttempt:self.ready ? @"两台音箱均可播放。" : @"连接成功，请选择另一台音箱。"];
        return;
    }
    if (NSProcessInfo.processInfo.systemUptime >= self.deadline) {
        [self stopInquiry];
        [self finishAttempt:self.target.isConnected && self.target.isPaired ?
            @"已连接但没有双声道音频。请在「蓝牙设置」中连接 MiniToo Audio，并退出通话模式。" :
            @"连接超时。请让音箱进入配对模式，断开其他播放器后重试。"];
        return;
    }
    if (self.inquiry || self.pair || self.opening || self.opened) return;
    IOBluetoothDevice *d = self.devices[self.targetAddress] ?: self.target;
    if (![pickerAddress(d.addressString) isEqual:self.targetAddress] || !pickerMini(d.name)) {
        [self finishAttempt:@"请重新搜索并选择音箱。"];
        return;
    }
    if (!d.isPaired) return; // Allow the system to publish the new pairing.
    if (d.isConnected) {
        [self message:@"蓝牙已连接，正在等待双声道音频…"];
        return;
    }
    self.opening = YES;
    NSUInteger token = self.attempt;
    [self message:@"正在连接音箱…"];
    // The synchronous API runs off the UI thread. No unretained callback
    // target can outlive the sheet, and cancellation never drops a user's link.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        IOReturn result = d.isConnected ? kIOReturnSuccess :
            [d openConnection:nil withPageTimeout:0x2000 authenticationRequired:YES];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token != self.attempt || !self.sheet) return;
            self.opening = NO;
            self.opened = YES;
            if (result && !d.isConnected) {
                [self finishAttempt:@"未能连接，请检查音箱是否被其他设备占用，或打开「蓝牙设置」。"];
                return;
            }
            [self message:@"正在等待双声道音频…"];
            [self reload];
        });
    });
}

- (void)askPairing:(IOBluetoothDevicePair *)sender number:(NSNumber *)number {
    if (sender != self.pair || !self.sheet || self.prompt) return;
    NSAlert *dialog = [NSAlert new];
    self.prompt = dialog;
    NSString *suffix = pickerSuffix(self.targetAddress,self.devices.allKeys);
    dialog.messageText = [NSString stringWithFormat:@"配对 MiniToo %@",suffix];
    NSSecureTextField *pin = nil;
    if (number) {
        dialog.informativeText = [NSString stringWithFormat:@"请核对音箱上的配对码是否为 %06u。",number.unsignedIntValue];
    } else {
        dialog.informativeText = @"请输入这台音箱的蓝牙 PIN 码（1 至 16 字节）。";
        pin = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,232,25)];
        [pin setAccessibilityLabel:@"蓝牙 PIN 码"];
        dialog.accessoryView = pin;
    }
    [dialog addButtonWithTitle:@"取消"];
    [dialog addButtonWithTitle:number ? @"一致，配对" : @"配对"];
    [dialog beginSheetModalForWindow:self.sheet completionHandler:^(NSModalResponse response) {
        if (sender != self.pair || dialog != self.prompt) return;
        self.prompt = nil;
        BOOL confirmed = response == NSAlertSecondButtonReturn;
        if (number) [sender replyUserConfirmation:confirmed];
        if (!confirmed) { [self finishAttempt:@"已取消配对。"]; return; }
        if (number) return;
        NSData *value = [pin.stringValue dataUsingEncoding:NSUTF8StringEncoding];
        pin.stringValue = @"";
        BluetoothPINCode code = {0};
        if (!value.length || value.length > sizeof(code.data)) {
            [self askPairing:sender number:nil];
            return;
        }
        [value getBytes:code.data length:value.length];
        [sender replyPINCode:value.length PINCode:&code];
        memset_s(&code,sizeof(code),0,sizeof(code));
    }];
    if (pin) [dialog.window makeFirstResponder:pin];
}
- (void)devicePairingPINCodeRequest:(id)sender {
    dispatch_async(dispatch_get_main_queue(), ^{ [self askPairing:sender number:nil]; });
}
- (void)devicePairingUserConfirmationRequest:(id)sender numericValue:(BluetoothNumericValue)value {
    dispatch_async(dispatch_get_main_queue(), ^{ [self askPairing:sender number:@(value)]; });
}
- (void)devicePairingUserPasskeyNotification:(id)sender passkey:(BluetoothPasskey)value {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (sender == self.pair) [self message:[NSString stringWithFormat:@"请在音箱上输入配对码 %06u。",(unsigned)value]];
    });
}
- (void)devicePairingFinished:(id)sender error:(IOReturn)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (sender != self.pair || !self.sheet) return;
        self.pair.delegate = nil;
        self.pair = nil;
        if (error) {
            [self finishAttempt:@"配对失败，请让音箱进入配对模式后重试。"];
            return;
        }
        self.deadline = NSProcessInfo.processInfo.systemUptime + 16;
        [self message:@"配对成功，正在连接音频…"];
        [self reload];
    });
}
@end
