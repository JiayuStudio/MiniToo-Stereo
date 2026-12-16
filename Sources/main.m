#import <AppKit/AppKit.h>
#import <fcntl.h>
#import <math.h>
#import <sys/file.h>
#import <unistd.h>
#import "PairEngine.h"
#import "DirectVolume.h"
#import "AutoSync.h"
#import <IOKit/hidsystem/ev_keymap.h>
#import "MIDIPair.h"
#import "ScreenLabels.h"
#import "BluetoothPicker.h"
#import "MiniSpectrum.h"
#import <CoreAudio/CoreAudio.h>

extern void CheckPairUpdates(void);
extern BOOL PlayMIDIPairTest(AudioDeviceID device, NSInteger mode, NSError **error);
extern void StopMIDIPairTest(void);

static NSString *const LeftKey = @"leftSpeakerUID";
static NSString *const RightKey = @"rightSpeakerUID";
static NSString *const DelayKey = @"speakerDelayMilliseconds";

static NSTextField *Label(NSString *title, CGFloat size, NSFontWeight weight) {
    NSTextField *field = [NSTextField labelWithString:title];
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    return field;
}

static NSButton *Button(NSString *title, id target, SEL action) {
    return [NSButton buttonWithTitle:title target:target action:action];
}

static NSButton *IconButton(NSString *symbol, NSString *label, id target, SEL action) {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    NSButton *button = [NSButton buttonWithImage:image target:target action:action];
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    return button;
}

// Bluetooth UIDs usually contain a six-octet address followed by a profile suffix.
static NSString *ShortID(NSString *uid) {
    static NSRegularExpression *address;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        address = [NSRegularExpression regularExpressionWithPattern:
                   @"(?i)(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}|[0-9a-f]{12}" options:0 error:nil];
    });
    NSRange match = [address rangeOfFirstMatchInString:uid options:0 range:NSMakeRange(0, uid.length)];
    if (match.location != NSNotFound) {
        NSString *hex = [[[uid substringWithRange:match] componentsSeparatedByCharactersInSet:
                          [NSCharacterSet characterSetWithCharactersInString:@":-"]] componentsJoinedByString:@""];
        return [[hex substringFromIndex:hex.length - 4] uppercaseString];
    }
    return uid;
}

static AudioDeviceID BlackHoleOutput(void) {
    CFStringRef uid = CFSTR("BlackHole2ch_UID");
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, sizeof(uid), &uid, &size, &device) != noErr) return kAudioObjectUnknown;
    return device;
}

static NSArray<NSDictionary *> *Speakers(BOOL wired, NSUInteger *callOutputs) {
    NSMutableArray *outputs = [NSMutableArray array];
    *callOutputs = 0;
    for (NSDictionary *device in [PairEngine outputDevices]) {
        NSString *name = [[device[@"name"] lowercaseString] stringByReplacingOccurrencesOfString:@" " withString:@""];
        BOOL matches = wired ? [device[@"usb"] boolValue] : ([device[@"bluetooth"] boolValue] && [name containsString:@"minitoo"]);
        if (matches && [device[@"channels"] unsignedIntegerValue] > 0 && [device[@"uid"] length]) {
            if (!wired && ([device[@"channels"] unsignedIntegerValue] < 2 || [device[@"sampleRate"] doubleValue] < 32000)) {
                (*callOutputs)++;
                continue;
            }
            [outputs addObject:device];
        }
    }
    return [outputs sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"uid" ascending:YES]]];
}

@interface SpeakerBadge : NSView
@property BOOL leftSide;
@property BOOL online;
@end

@implementation SpeakerBadge
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect frame = NSMakeRect(0, 2, 76, 58);
    NSColor *color = self.online ? (self.leftSide ? NSColor.systemBlueColor : NSColor.systemOrangeColor)
                                 : NSColor.secondaryLabelColor;
    [[color colorWithAlphaComponent:0.10] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:frame xRadius:12 yRadius:12] fill];
    NSRect monitor = NSMakeRect(8.5, 11.5, 43, 33);
    NSBezierPath *screen = [NSBezierPath bezierPathWithRoundedRect:monitor xRadius:6 yRadius:6];
    screen.lineWidth = 2.3;
    [color setStroke];
    [screen stroke];
    NSString *channel = self.leftSide ? @"L" : @"R";
    [channel drawAtPoint:NSMakePoint(22, 14) withAttributes:
        @{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:22 weight:NSFontWeightBold],
           NSForegroundColorAttributeName: color }];
    [color setFill];
    for (int row = 0; row < 3; row++) {
        for (int col = 0; col < 2; col++) {
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(58 + col * 5, 20 + row * 5, 2.6, 2.6)] fill];
        }
    }
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(12, 49, 35, 2) xRadius:1 yRadius:1] fill];
}
@end

@interface ChannelView : NSView
@property (strong) SpeakerBadge *badge;
@property (strong) NSTextField *name;
@property (strong) NSPopUpButton *picker;
- (instancetype)initWithLeftSide:(BOOL)left target:(id)target;
@end

@implementation ChannelView
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithLeftSide:(BOOL)left target:(id)target {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _badge = [SpeakerBadge new];
        _badge.leftSide = left;
        [_badge setAccessibilityElement:NO];
        _name = Label(left ? @"左声道" : @"右声道", 19, NSFontWeightSemibold);
        _picker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        _picker.target = target;
        _picker.action = @selector(pickSpeaker:);
        [_picker setAccessibilityLabel:left ? @"左声道音箱" : @"右声道音箱"];
        [self addSubview:_badge];
        [self addSubview:_name];
        [self addSubview:_picker];
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    _badge.frame = NSMakeRect(0, 0, 78, 62);
    _name.frame = NSMakeRect(88, 19, MAX(0, w - 88), 28);
    _picker.frame = NSMakeRect(-3, 72, w + 6, 29);
}
@end

static double balanceStep(double value) {
    return isfinite(value) ? fmin(12, fmax(-12, round(value * 2) / 2)) : 0;
}

@interface BalanceSlider : NSSlider
@end
@implementation BalanceSlider
- (BOOL)adjustBy:(double)step {
    if (!self.enabled) return NO;
    self.doubleValue = balanceStep(self.doubleValue + step);
    return [self sendAction:self.action to:self.target];
}
- (BOOL)accessibilityPerformIncrement { return [self adjustBy:0.5]; }
- (BOOL)accessibilityPerformDecrement { return [self adjustBy:-0.5]; }
- (void)keyDown:(NSEvent *)event {
    switch (event.keyCode) {
        case 123: case 125: [self adjustBy:-0.5]; return;
        case 124: case 126: [self adjustBy:0.5]; return;
        default: [super keyDown:event]; return;
    }
}
@end

@interface PairWindow : NSView
@property (strong) NSTextField *modelName, *count, *delayHeading, *delayValue, *status;
@property (strong) ChannelView *left, *right;
@property (strong) NSButton *settings, *swap, *reset, *start, *systemVolume, *testLeft, *testRight, *testBoth;
@property (strong) NSSlider *slider;
@property (strong) BalanceSlider *balanceSlider;
@property (strong) NSStepper *balanceStepper;
@property (strong) NSButton *balanceReset;
@property (strong) NSTextField *balanceHeading, *balanceValue, *balanceHint;
@property (strong) NSSlider *directSlider;
@property (strong) NSButton *directMute;
@property (strong) NSButton *syncToggle, *syncRetry;
@property (strong) NSTextField *syncStatus;
@property (strong) NSStepper *stepper;
@property (strong) NSBox *divider, *advancedDivider, *footerDivider;
@property (strong) NSButton *makePair, *usePair, *midiSettings, *screenLabels, *verifyScreens, *spectrumButton;
@property (strong) NSTextField *screenResult;
@property (strong) NSSegmentedControl *mode;
@property (strong) NSTextField *pairHeading, *delayInfo, *volumeHint;
- (instancetype)initWithTarget:(id)target;
@end

@implementation PairWindow
- (BOOL)isFlipped { return YES; }

- (instancetype)initWithTarget:(id)target {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 656, 714)])) {
        _modelName = Label(@"Mini Too", 29, NSFontWeightBold);
        _count = Label(@"", 13, NSFontWeightRegular);
        _count.textColor = NSColor.secondaryLabelColor;
        _mode = [NSSegmentedControl new];
        _mode.hidden = YES;
        _settings = Button(@"配对音箱…", target, @selector(openBluetooth:));
        _left = [[ChannelView alloc] initWithLeftSide:YES target:target];
        _right = [[ChannelView alloc] initWithLeftSide:NO target:target];
        _swap = IconButton(@"arrow.left.arrow.right", @"交换左右声道", target, @selector(swapSpeakers:));
        _divider = [NSBox new];
        _divider.boxType = NSBoxSeparator;
        _pairHeading = Label(@"双箱播放", 18, NSFontWeightSemibold);
        _systemVolume = Button(@"启用系统音量", target, @selector(toggle:));
        _systemVolume.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
        _makePair = Button(@"创建 MIDI 聚合", target, @selector(makePair:));
        _makePair.toolTip = @"创建或更新音频 MIDI 设置里的双箱设备，保留当前默认输出。";
        _usePair = Button(@"聚合直出", target, @selector(usePair:));
        _usePair.toolTip = @"将 Mac 默认输出切到 MIDI 聚合。直出时不使用 App 的音量联动、平衡与延时。";
        _volumeHint = [NSTextField wrappingLabelWithString:@""];
        _volumeHint.font = [NSFont systemFontOfSize:12];
        _volumeHint.maximumNumberOfLines = 2;
        _volumeHint.textColor = NSColor.secondaryLabelColor;
        _midiSettings = Button(@"音频 MIDI 设置…", target, @selector(openMIDI:));
        _advancedDivider = [NSBox new];
        _advancedDivider.boxType = NSBoxSeparator;
        _screenLabels = Button(@"音箱屏幕显示 L / R", target, @selector(labelSpeakers:));
        _verifyScreens = Button(@"核对声画对应…", target, @selector(verifyScreens:));
        _verifyScreens.toolTip = @"通过左声道试听重新确认 USB 音箱与蓝牙屏幕的对应关系";
        _spectrumButton = Button(@"开启小屏频谱", target, @selector(toggleSpectrum:));
        _spectrumButton.toolTip = @"在左右音箱屏幕上显示各自声道的 16 段频谱";
        _screenResult = Label(@"", 12, NSFontWeightRegular);
        _screenResult.textColor = NSColor.secondaryLabelColor;
        _balanceHeading = Label(@"左右响度平衡", 17, NSFontWeightSemibold);
        _balanceSlider = [BalanceSlider new];
        _balanceSlider.minValue = -12;
        _balanceSlider.maxValue = 12;
        _balanceSlider.doubleValue = 0;
        _balanceSlider.altIncrementValue = 0.5;
        _balanceSlider.continuous = YES;
        _balanceSlider.target = target;
        _balanceSlider.action = @selector(changeBalance:);
        [_balanceSlider setAccessibilityLabel:@"左右响度平衡（dB），正值减左箱，负值减右箱"];
        _balanceSlider.identifier = @"channelBalance.slider";
        _balanceStepper = [NSStepper new];
        _balanceStepper.minValue = -12;
        _balanceStepper.maxValue = 12;
        _balanceStepper.increment = 0.5;
        _balanceStepper.valueWraps = NO;
        _balanceStepper.target = target;
        _balanceStepper.action = @selector(changeBalance:);
        [_balanceStepper setAccessibilityLabel:@"左右响度每步 0.5 dB，增加减左箱，减少减右箱"];
        _balanceStepper.identifier = @"channelBalance.stepper";
        _balanceValue = Label(@"居中", 13, NSFontWeightMedium);
        _balanceValue.alignment = NSTextAlignmentRight;
        _balanceReset = Button(@"归中", target, @selector(centerBalance:));
        [_balanceReset setAccessibilityLabel:@"左右响度平衡归中"];
        _balanceHint = Label(@"系统音量和兼容播放共用。向右调会减弱左箱，向左调会减弱右箱，每步 0.5 dB。", 12, NSFontWeightRegular);
        _balanceHint.textColor = NSColor.secondaryLabelColor;
        _directSlider = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:target action:@selector(changeDirectVolume:)];
        _directSlider.continuous = YES;
        _directSlider.altIncrementValue = 1.0/16.0;
        _directSlider.identifier = @"directVolume.slider";
        [_directSlider setAccessibilityLabel:@"双箱总音量"];
        _directMute = Button(@"静音", target, @selector(toggleDirectMute:));
        _directMute.identifier = @"directVolume.mute";
        _directMute.hidden = _directSlider.hidden = YES;
        _delayHeading = Label(@"左右延时校准", 18, NSFontWeightSemibold);
        _delayInfo = Label(@"需要分别补偿两台音箱的出声时间时开启。", 12, NSFontWeightRegular);
        _delayInfo.textColor = NSColor.secondaryLabelColor;
        _syncToggle = [NSButton checkboxWithTitle:@"自动校时" target:target action:@selector(toggleAutoSync:)];
        _syncToggle.identifier = @"autoSync.enabled";
        _syncToggle.toolTip = @"切到双箱时播放短校准声，仅临时使用 Mac 内置麦克风，不保存录音。";
        _syncRetry = Button(@"重新校时", target, @selector(recalibrate:));
        _syncRetry.identifier = @"autoSync.recalibrate";
        _syncRetry.toolTip = @"为当前直连的两台蓝牙音箱重新测量延时。";
        _syncStatus = [NSTextField wrappingLabelWithString:@""];
        _syncStatus.identifier = @"autoSync.status";
        _syncStatus.font = [NSFont systemFontOfSize:12];
        _syncStatus.maximumNumberOfLines = 2;
        _syncToggle.hidden = _syncRetry.hidden = _syncStatus.hidden = YES;
        _delayValue = Label(@"", 15, NSFontWeightMedium);
        _delayValue.alignment = NSTextAlignmentRight;
        _stepper = [NSStepper new];
        _stepper.minValue = -250;
        _stepper.maxValue = 250;
        _stepper.increment = 1;
        _stepper.valueWraps = NO;
        _stepper.target = target;
        _stepper.action = @selector(changeDelay:);
        [_stepper setAccessibilityLabel:@"延时，增加延迟右箱，减少延迟左箱，每步一毫秒"];
        _slider = [NSSlider sliderWithValue:0 minValue:-250 maxValue:250 target:target action:@selector(changeDelay:)];
        _slider.continuous = YES;
        _slider.altIncrementValue = 1;
        [_slider setAccessibilityLabel:@"左右延时，负数延迟左箱，正数延迟右箱（毫秒）"];
        _reset = IconButton(@"arrow.counterclockwise", @"延时归零", target, @selector(resetDelay:));
        _testLeft = Button(@"试听左箱", target, @selector(test:));
        _testRight = Button(@"试听右箱", target, @selector(test:));
        _testBoth = Button(@"同步脉冲", target, @selector(test:));
        _testLeft.tag = 1;
        _testRight.tag = 2;
        _testBoth.tag = 3;
        _testBoth.toolTip = @"两台同时播放三次短脉冲。听到两下时，给先响的音箱增加延时。";
        _footerDivider = [NSBox new];
        _footerDivider.boxType = NSBoxSeparator;
        _status = [NSTextField wrappingLabelWithString:@""];
        _status.font = [NSFont systemFontOfSize:13];
        _status.maximumNumberOfLines = 3;
        _status.selectable = YES;
        [_status setAccessibilityRole:NSAccessibilityStaticTextRole];
        _start = Button(@"启用兼容播放", target, @selector(toggle:));
        [_start setAccessibilityLabel:_start.title];
        for (NSView *child in @[_modelName, _count, _settings, _left, _right, _swap, _divider,
                                _pairHeading, _systemVolume, _makePair, _usePair, _volumeHint, _midiSettings, _screenLabels, _verifyScreens, _spectrumButton, _screenResult, _advancedDivider, _balanceHeading, _balanceSlider, _balanceValue, _balanceStepper, _balanceReset, _balanceHint, _delayInfo,
                                _directSlider, _directMute, _delayHeading, _syncToggle, _syncRetry, _syncStatus, _delayValue, _stepper, _slider, _reset, _testLeft,
                                _testRight, _testBoth, _footerDivider, _status, _start]) {
            [self addSubview:child];
        }
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat margin = 28;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat content = w - margin * 2;
    CGFloat channelWidth = floor((content - 74) / 2);
    _modelName.frame = NSMakeRect(margin, 17, 160, 40);
    _count.frame = NSMakeRect(margin, 58, content - 130, 20);
    _settings.frame = NSMakeRect(w - margin - 106, 26, 109, 31);
    _left.frame = NSMakeRect(margin, 94, channelWidth, 104);
    _right.frame = NSMakeRect(w - margin - channelWidth, 94, channelWidth, 104);
    _swap.frame = NSMakeRect((w - 44) * 0.5, 164, 44, 31);
    _divider.frame = NSMakeRect(margin, 207, content, 1);
    _pairHeading.frame = NSMakeRect(margin, 221, content - 166, 28);
    _midiSettings.frame = NSMakeRect(w - margin - 145, 216, 149, 32);
    BOOL usb = _mode.selectedSegment == 1;
    NSFont *primary = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    NSFont *normal = [NSFont systemFontOfSize:NSFont.systemFontSize];
    _usePair.font = usb ? normal : primary;
    _systemVolume.font = usb ? primary : normal;
    _systemVolume.frame = usb ? NSMakeRect(margin - 3, 257, 146, 33) : NSMakeRect(margin + 296, 257, 139, 33);
    _makePair.frame = NSMakeRect(margin + 150, 257, 139, 33);
    _usePair.frame = usb ? NSMakeRect(margin + 296, 257, 126, 33) : NSMakeRect(margin - 3, 257, 146, 33);
    _volumeHint.frame = NSMakeRect(margin, 292, content, 35);
    _testLeft.frame = NSMakeRect(margin - 3, 331, 96, 31);
    _testRight.frame = NSMakeRect(margin + 97, 331, 96, 31);
    _testBoth.frame = NSMakeRect(margin + 197, 331, 103, 31);
    _screenLabels.frame = NSMakeRect(margin - 3, 369, 146, 32);
    _verifyScreens.frame = NSMakeRect(margin + 148, 369, 132, 32);
    _spectrumButton.frame = NSMakeRect(w - margin - 136, 369, 140, 32);
    _screenResult.frame = NSMakeRect(margin, 404, content, 20);
    _advancedDivider.frame = NSMakeRect(margin, 437, content, 1);
    _balanceHeading.frame = NSMakeRect(margin, 453, 123, 26);
    _balanceSlider.frame = NSMakeRect(margin + 130, 454, content - 341, 25);
    _balanceValue.frame = NSMakeRect(w - margin - 206, 456, 105, 24);
    _balanceStepper.frame = NSMakeRect(w - margin - 90, 449, 22, 33);
    _balanceReset.frame = NSMakeRect(w - margin - 62, 450, 66, 32);
    _balanceHint.frame = NSMakeRect(margin, 488, content, 19);
    _directSlider.frame = NSMakeRect(margin + 130, 454, content - 313, 25);
    _directMute.frame = NSMakeRect(w - margin - 94, 450, 98, 32);
    if (!_directSlider.hidden) _balanceValue.frame = NSMakeRect(w - margin - 173, 456, 66, 24);
    _delayHeading.frame = NSMakeRect(margin, 520, 165, 29);
    _delayInfo.frame = NSMakeRect(margin, 552, content - 5, 19);
    _syncToggle.frame = NSMakeRect(margin - 2, 583, 97, 26);
    _syncRetry.frame = NSMakeRect(margin + 98, 579, 102, 33);
    _syncStatus.frame = NSMakeRect(margin + 210, 579, content - 210, 38);
    _start.frame = NSMakeRect(w - margin - 139, 515, 143, 33);
    _slider.frame = NSMakeRect(margin - 2, 584, content - 231, 25);
    _delayValue.frame = NSMakeRect(w - margin - 235, 586, 158, 24);
    _stepper.frame = NSMakeRect(w - margin - 67, 578, 22, 33);
    _reset.frame = NSMakeRect(w - margin - 40, 579, 40, 33);
    _footerDivider.frame = NSMakeRect(0, h - 66, w, 1);
    _status.frame = NSMakeRect(margin, h - 55, content, 51);
}
@end

@interface DirectVolume (SoundMenu)
+ (void)adjustMenu:(NSMenuItem *)item;
@end

@interface Controller : NSObject <NSApplicationDelegate>
@property (strong) BluetoothPicker *bluetoothPicker;
@property BOOL automaticallyLabel;
@property NSTimeInterval labelsDue;
@property NSInteger retryLabel;
@property (strong) NSWindow *window;
@property (strong) PairWindow *controls;
@property (strong) NSTimer *timer;
@property (strong) PairEngine *engine;
@property (strong) AutoSync *autoSync;
@property AudioDeviceID syncDevice;
- (void)updateAutoSyncRoute;
@property (strong) PairEngine *startingEngine;
@property (copy) NSString *recoveryMessage, *connectionIssue;
@property BOOL startingSystem, cancelling, quittingDuringStart, recovering;
@property (readonly) BOOL routeBusy;
- (BOOL)stopRoute;
- (void)retryRecovery;
@property (copy) NSArray<NSDictionary *> *devices;
@property (copy) NSString *leftUID, *rightUID, *lastIssue, *balanceKey;
@property BOOL balanceReversed;
@property BOOL hasBlackHole, wired, sendingLabels;
@property (copy) NSString *screenStatus, *linkedLeft, *linkedRight;
@property NSUInteger callOutputs;
@property AudioDeviceID publicDevice, spectrumDevice;
@property AudioDeviceID directDevice;
@property NSUInteger directRequest;
@property NSTimeInterval directPendingUntil;
@property (copy) NSString *directIssue;
@property (strong) MiniSpectrum *spectrum;
@property (copy) NSString *spectrumLeft, *spectrumRight, *spectrumLeftUID, *spectrumRightUID;
@property (copy) NSData *sentBandSteps;
@property (copy) NSArray<NSString *> *usbBindingKeys, *spectrumConnections;
@property (copy) NSString *endSpectrumMessage;
@property BOOL frameInFlight, restoringScreen, quittingAfterRestore, spectrumFromCompatibility, skipStaleRestore;
@property BOOL startingSpectrum, writingStatic, needsRelabel;
@property BOOL cancellingSpectrum;
@property NSUInteger screenGeneration, spectrumGeneration;
- (void)invalidateScreenContext;
- (void)resumeScreenTasks;
@property (copy) NSString *publicName;
@end

@implementation Controller
- (void)installMenus {
    NSMenu *main = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [main addItem:appItem];
    NSMenu *app = [[NSMenu alloc] initWithTitle:@"Mini Too"];
    appItem.submenu = app;
    [[app addItemWithTitle:@"关于双箱立体声" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""] setTarget:NSApp];
    [[app addItemWithTitle:@"在 GitHub 查看版本…" action:@selector(checkUpdates:) keyEquivalent:@""] setTarget:self];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"隐藏" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"退出双箱立体声" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *audioItem = [NSMenuItem new];
    [main addItem:audioItem];
    NSMenu *audio = [[NSMenu alloc] initWithTitle:@"音箱"];
    audioItem.submenu = audio;
    NSArray *titles = @[@"试听左箱", @"试听右箱", @"同步脉冲"];
    for (NSInteger i = 0; i < (NSInteger)titles.count; i++) {
        NSMenuItem *item = [audio addItemWithTitle:titles[i] action:@selector(test:)
                                     keyEquivalent:[NSString stringWithFormat:@"%ld", (long)i + 1]];
        item.tag = i + 1;
        item.target = self;
    }
    [audio addItem:NSMenuItem.separatorItem];
    [[audio addItemWithTitle:@"交换左右声道" action:@selector(swapSpeakers:) keyEquivalent:@"j"] setTarget:self];
    [[audio addItemWithTitle:@"音频 MIDI 设置…" action:@selector(openMIDI:) keyEquivalent:@","] setTarget:self];
    [[audio addItemWithTitle:@"配对音箱…" action:@selector(openBluetooth:) keyEquivalent:@""] setTarget:self];
    [audio addItem:NSMenuItem.separatorItem];
    NSArray *names = @[@"调低双箱音量", @"调高双箱音量", @"切换双箱静音"];
    NSArray *keys = @[[NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey],
                      [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey], @"0"];
    NSInteger soundKeys[] = {NX_KEYTYPE_SOUND_DOWN, NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_MUTE};
    for (int i = 0; i < 3; ++i) {
        NSMenuItem *item = [audio addItemWithTitle:names[i] action:@selector(adjustMenu:) keyEquivalent:keys[i]];
        item.target = DirectVolume.class;
        item.tag = soundKeys[i];
    }
    NSApp.mainMenu = main;
}

- (void)sendTimeWhenIdle:(NSString *)l right:(NSString *)r current:(BOOL (^)(void))current
             completion:(void (^)(BOOL,NSString *))done {
    if (!current()) { done(NO,@"设备已切换"); return; }
    if (self.frameInFlight || self.restoringScreen || self.sendingLabels) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            [self sendTimeWhenIdle:l right:r current:current completion:done];
        });
        return;
    }
    [ScreenLabels sendBeijingTimeLeftUID:l rightUID:r current:current completion:done];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [DirectVolume installVolumeKeySupport];
    self.autoSync = [AutoSync new];
    __weak Controller *owner = self;
    self.autoSync.deferMeasurement = ^BOOL{
        Controller *c=owner;
        return !c || c.window.attachedSheet || c.sendingLabels || c.restoringScreen || c.startingSpectrum ||
               (c.needsRelabel && !c.spectrum);
    };
    self.autoSync.timeWriter = ^(NSString *l, NSString *r, BOOL (^current)(void), void (^done)(BOOL,NSString *)){
        [owner sendTimeWhenIdle:l right:r current:current completion:done];
    };
    self.engine = [PairEngine new];
    self.wired = NO;
    self.automaticallyLabel = YES;
    self.bluetoothPicker = [BluetoothPicker new];
    [self loadAssignment];
    [self installMenus];
    self.controls = [[PairWindow alloc] initWithTarget:self];
    self.window = [[NSWindow alloc] initWithContentRect:self.controls.bounds
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"STEPX MINI TOO 双箱立体声";
    self.window.contentView = self.controls;
    self.window.contentMinSize = NSMakeSize(548, 692);
    self.window.contentMaxSize = NSMakeSize(1100, 760);
    self.window.releasedWhenClosed = NO;
    [self.window center];
    [self reflectDelay];
    [self.window makeKeyAndOrderFront:nil];
    [self retryRecovery];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    self.timer.tolerance = 0.2;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    // The public pair is still usable while the window is closed. Keep observing
    // output switches unless the user explicitly quits or turns automation off.
    return self.wired || !self.autoSync.enabled || self.engine.running || self.spectrum != nil;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    if (!visible) [self.window makeKeyAndOrderFront:nil];
    return YES;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [self.bluetoothPicker cancel];
    [self.autoSync stop];
    self.autoSync = nil;
    if (self.startingEngine || self.recovering) {
        self.quittingDuringStart = YES;
        [self.timer invalidate];
        [self.startingEngine cancelStartup];
        return NSTerminateLater;
    }
    // A USB confirmation sheet also sets sendingLabels. Wait only for real
    // transfers, never for an answer to a sheet after the window has closed.
    if (!self.spectrum && !self.restoringScreen && !self.writingStatic && !self.startingSpectrum) return NSTerminateNow;
    self.quittingAfterRestore = YES;
    if (self.startingSpectrum) self.screenGeneration++;
    [self.timer invalidate];
    StopMIDIPairTest();
    [self.engine stop];
    if (self.spectrum) [self endSpectrum:@"频谱已停止" swapped:NO];
    return NSTerminateLater;
}
- (void)applicationWillTerminate:(NSNotification *)notification {
    [self.autoSync stop];
    self.autoSync = nil;
    [self.timer invalidate];
    [self.spectrum stop];
    StopMIDIPairTest();
    [self.engine stop];
}

- (BOOL)isOnline:(NSString *)uid {
    if (!uid.length) return NO;
    for (NSDictionary *device in self.devices) {
        if ([uid isEqualToString:device[@"uid"]]) return YES;
    }
    return NO;
}

- (BOOL)pairReady {
    return [self isOnline:self.leftUID] && [self isOnline:self.rightUID] && ![self.leftUID isEqual:self.rightUID];
}

- (NSString *)keyForMode:(NSString *)key {
    return self.wired ? [@"usb." stringByAppendingString:key] : key;
}
- (void)loadAssignment {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    self.leftUID = [defaults stringForKey:[self keyForMode:LeftKey]];
    self.rightUID = [defaults stringForKey:[self keyForMode:RightKey]];
    self.engine.delayMilliseconds = MAX(-250, MIN(250, [defaults integerForKey:[self keyForMode:DelayKey]]));
    NSArray *linked = [defaults arrayForKey:[self keyForMode:@"labelledPair"]];
    BOOL trustworthy = !self.wired;
    if (self.wired) trustworthy = [self boundUSBScreens].count == 2;
    self.linkedLeft = self.linkedRight = nil;
    self.needsRelabel = NO;
    if (trustworthy && linked.count == 2 && self.leftUID && self.rightUID &&
        [linked[0] isEqual:self.leftUID] && [linked[1] isEqual:self.rightUID]) {
        self.linkedLeft = linked[0];
        self.linkedRight = linked[1];
        self.needsRelabel = self.screenGeneration != 0;
    } else if (trustworthy && linked.count == 2 && [linked[0] isEqual:self.rightUID] && [linked[1] isEqual:self.leftUID]) {
        // Older builds accepted an unordered pair after an external MIDI swap.
        self.needsRelabel = YES;
    }
}
- (void)changeMode:(NSSegmentedControl *)sender {
    BOOL useUSB = sender.selectedSegment == 1;
    if (useUSB == self.wired || self.startingEngine || self.recovering) return;
    [self invalidateScreenContext];
    self.connectionIssue = nil;
    if (self.spectrum) [self endSpectrum:@"已切换连接方式，频谱已停止" swapped:NO];
    StopMIDIPairTest();
    [self stopRoute];
    self.wired = useUSB;
    self.controls.needsLayout = YES;
    self.usbBindingKeys = nil;
    self.linkedLeft = self.linkedRight = self.screenStatus = nil;
    [NSUserDefaults.standardUserDefaults setBool:useUSB forKey:@"wiredOutputMode"];
    self.publicDevice = kAudioObjectUnknown;
    self.lastIssue = nil;
    self.devices = nil;
    [self loadAssignment];
    [self refreshDevices];
    [self reflectDelay];
}

- (void)saveAssignment {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:self.leftUID forKey:[self keyForMode:LeftKey]];
    [defaults setObject:self.rightUID forKey:[self keyForMode:RightKey]];
    if (!self.wired) return;
    NSMutableDictionary *names = [[defaults dictionaryForKey:@"usb.selectedNames"] mutableCopy] ?: [NSMutableDictionary dictionary];
    for (NSDictionary *device in self.devices) {
        if ([device[@"uid"] isEqual:self.leftUID] || [device[@"uid"] isEqual:self.rightUID]) {
            names[device[@"uid"]] = device[@"name"];
        }
    }
    for (NSString *uid in names.allKeys) {
        if (![uid isEqual:self.leftUID] && ![uid isEqual:self.rightUID]) [names removeObjectForKey:uid];
    }
    [defaults setObject:names forKey:@"usb.selectedNames"];

}

- (void)populate:(NSPopUpButton *)picker uid:(NSString *)uid {
    [picker removeAllItems];
    NSInteger number = 0;
    for (NSDictionary *device in self.devices) {
        number++;
        NSString *deviceUID = device[@"uid"];
        NSString *identifier = ShortID(deviceUID);
        NSString *title = self.wired ? [NSString stringWithFormat:@"USB %ld · %@", (long)number, device[@"name"]] :
            [NSString stringWithFormat:@"%@ · %@", device[@"name"], identifier];
        if ([picker itemWithTitle:title]) title = [title stringByAppendingFormat:@" (%ld)", (long)number];
        [picker addItemWithTitle:title];
        picker.lastItem.representedObject = deviceUID;
        picker.lastItem.toolTip = deviceUID;
    }
    if (![self isOnline:uid]) {
        NSString *placeholder = uid.length ? [NSString stringWithFormat:@"%@ · 暂不可用", ShortID(uid)] : (self.devices.count ? @"选择音箱…" : @"等待连接音箱");
        [picker insertItemWithTitle:placeholder atIndex:0];
        [picker selectItemAtIndex:0];
    } else {
        [picker selectItemAtIndex:[picker indexOfItemWithRepresentedObject:uid]];
    }
}

- (void)showAssignments {
    [self populate:self.controls.left.picker uid:self.leftUID];
    [self populate:self.controls.right.picker uid:self.rightUID];
    self.controls.left.badge.online = [self isOnline:self.leftUID];
    self.controls.right.badge.online = [self isOnline:self.rightUID];
    self.controls.left.badge.needsDisplay = YES;
    self.controls.right.badge.needsDisplay = YES;
    [self loadBalance];
}

- (void)matchUSBSpeakers:(NSArray<NSDictionary *> *)current {
    NSMutableArray<NSString *> *known = [NSMutableArray array];
    for (NSDictionary *device in current) {
        if ([device[@"name"] caseInsensitiveCompare:@"Divoom Audio"] == NSOrderedSame) [known addObject:device[@"uid"]];
    }
    if (known.count != 2 || [known[0] isEqual:known[1]]) return;
    // Keep unrelated USB interfaces chosen explicitly in either picker.
    BOOL leftMatches = self.leftUID && [known containsObject:self.leftUID];
    BOOL rightMatches = self.rightUID && [known containsObject:self.rightUID];
    NSDictionary *previousNames = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"usb.selectedNames"];
    for (NSString *uid in @[self.leftUID ?: @"", self.rightUID ?: @""]) {
        if (!uid.length || [known containsObject:uid]) continue;
        if ([self isOnline:uid]) return;
        NSString *previousName = previousNames[uid];
        if (previousName ? [previousName caseInsensitiveCompare:@"Divoom Audio"] != NSOrderedSame : current.count != 2) return;
    }
    NSArray<NSString *> *roles = [MIDIPair preferredUSBRolesForUIDs:known];
    if (roles.count == 2) {
        if ([self.leftUID isEqual:roles[0]] && [self.rightUID isEqual:roles[1]]) {
            [self saveAssignment];
            return;
        }
        self.leftUID = roles[0];
        self.rightUID = roles[1];
    } else if (leftMatches && rightMatches) {
        [self saveAssignment];
        return;
    } else if (self.leftUID.length && self.rightUID.length) {
        // A surviving UID can be the shared serial, now attached to the opposite
        // speaker. Do not save that guess over the last confirmed assignment.
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"usb.verifyPositions"];
        self.lastIssue = @"未能确认原 USB 插口，请重新选择两台音箱并核对左右。";
        return;
    } else if (leftMatches) {
        self.rightUID = [known[0] isEqual:self.leftUID] ? known[1] : known[0];
    } else if (rightMatches) {
        self.leftUID = [known[0] isEqual:self.rightUID] ? known[1] : known[0];
    } else {
        self.leftUID = known[0];
        self.rightUID = known[1];
    }
    self.lastIssue = nil;
    self.linkedLeft = self.linkedRight = self.screenStatus = nil;
    [self saveAssignment];
}

- (NSArray<NSString *> *)currentUSBKeys {
    if (!self.wired || !self.leftUID.length || !self.rightUID.length) return nil;
    NSString *left = [MIDIPair usbConnectionIdentityForUID:self.leftUID];
    NSString *right = [MIDIPair usbConnectionIdentityForUID:self.rightUID];
    return left && right && ![left isEqual:right] ? @[left, right] : nil;
}
- (NSArray<NSString *> *)currentUSBPorts {
    if (!self.wired || !self.leftUID.length || !self.rightUID.length) return nil;
    NSString *left = [MIDIPair usbPortIdentityForUID:self.leftUID];
    NSString *right = [MIDIPair usbPortIdentityForUID:self.rightUID];
    return left.length && right.length && ![left isEqual:right] ? @[left, right] : nil;
}
- (NSArray<NSString *> *)boundUSBScreens {
    NSArray *ports = [self currentUSBPorts];
    NSDictionary *bindings = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"usb.confirmedScreenPorts"];
    if (ports.count != 2 || bindings.count != 2) return nil;
    NSString *left = bindings[ports[0]], *right = bindings[ports[1]];
    if (![left isKindOfClass:NSString.class] || ![right isKindOfClass:NSString.class] ||
        !left.length || !right.length || [left isEqual:right]) return nil;
    return @[left, right];
}
- (void)refreshUSBConnections {
    if (!self.wired) return;
    NSArray *keys = [self currentUSBKeys];
    if (keys != self.usbBindingKeys && ![keys isEqual:self.usbBindingKeys]) [self loadBalance];
    if (self.usbBindingKeys &&
        (keys.count != 2 || ![[NSSet setWithArray:self.usbBindingKeys] isEqual:[NSSet setWithArray:keys]])) {
        self.linkedLeft = self.linkedRight = nil;
        self.screenStatus = @"USB 连接已变化。使用原来两个插口重连后，可继续使用小屏。";
        if (self.spectrum) {
            self.skipStaleRestore = YES;
            [self endSpectrum:@"USB 连接已变化，频谱已停止。原插口重连后可重新开启" swapped:NO];
        }
    }
    if (keys.count == 2 && !self.usbBindingKeys && !self.spectrum && !self.sendingLabels && !self.restoringScreen && self.screenStatus.length) {
        self.screenStatus = [self boundUSBScreens] ? @"已识别原来两个 USB 插口，声画对应已恢复。" : @"当前 USB 插口尚未配对，请核对声画对应。";
    }
    self.usbBindingKeys = keys;
}

- (void)scheduleLabels {
    if (!self.automaticallyLabel || self.wired || !self.pairReady || self.quittingAfterRestore || self.quittingDuringStart) return;
    (void)[ScreenLabels pairedScreens];
    self.retryLabel = 1;
    self.labelsDue = NSProcessInfo.processInfo.systemUptime + 0.45;
    self.needsRelabel = YES;
}
- (void)refreshDevices {
    if (self.startingEngine || self.recovering || self.quittingDuringStart || self.quittingAfterRestore) {
        [self updateAutoSyncRoute];
        return;
    }
    BOOL previouslyReady = self.pairReady;
    NSString *previousLeft = self.leftUID, *previousRight = self.rightUID;
    NSUInteger callOutputs = 0;
    NSArray *current = Speakers(self.wired, &callOutputs);
    self.callOutputs = callOutputs;
    if (![self.devices isEqual:current] || (self.wired && !previouslyReady && !self.engine.running &&
        !self.spectrum && !self.startingSpectrum && !self.sendingLabels && !self.restoringScreen)) {
        self.devices = current;
        if (self.wired) {
            [self matchUSBSpeakers:current];
        } else if (!self.automaticallyLabel || (current.count<=2 && !self.window.attachedSheet)) {
            for (NSDictionary *device in current) {
                NSString *uid = device[@"uid"];
                if (!self.leftUID.length && ![uid isEqual:self.rightUID]) self.leftUID = uid;
                else if (!self.rightUID.length && ![uid isEqual:self.leftUID]) self.rightUID = uid;
            }
        }
        [self showAssignments];
    }
    if (self.wired && !self.engine.running && !self.spectrum && !self.startingSpectrum &&
        !self.restoringScreen && !self.sendingLabels && !self.recoveryMessage.length) {
        NSArray<NSString *> *restored = [MIDIPair repairSelectedUSBIfNeeded];
        if (restored.count == 2 && (![self.leftUID isEqual:restored[0]] || ![self.rightUID isEqual:restored[1]])) {
            self.leftUID = restored[0];
            self.rightUID = restored[1];
            self.linkedLeft = self.linkedRight = self.screenStatus = nil;
            self.lastIssue = nil;
            [self saveAssignment];
            [self showAssignments];
        }
    }
    [self refreshUSBConnections];
    if (self.wired && self.pairReady && !self.spectrum && !self.sendingLabels &&
        ((previousLeft && ![previousLeft isEqual:self.leftUID]) ||
         (previousRight && ![previousRight isEqual:self.rightUID])))
        self.needsRelabel = [self boundUSBScreens].count == 2;
    if (previouslyReady && !self.pairReady) {
        StopMIDIPairTest();
        [self invalidateScreenContext];
        if (self.engine.running) [self stopRoute];
    }
    if (self.pairReady && self.connectionIssue) {
        if ([self.lastIssue isEqual:self.connectionIssue]) self.lastIssue = nil;
        self.connectionIssue = nil;
    }
    if (!previouslyReady && self.pairReady && (self.devices.count == 2 || self.linkedLeft.length)) [self scheduleLabels];
    if (!self.engine.running) [self reconcilePublicDevice];
    else [self resumeScreenTasks];
    BOOL spectrumSourceChanged = self.spectrum && (self.spectrumFromCompatibility ? !self.engine.running :
        (self.engine.running || self.spectrumDevice != self.publicDevice));
    if (self.spectrum && (spectrumSourceChanged || !self.pairReady ||
        ![self.spectrumLeftUID isEqual:self.leftUID] || ![self.spectrumRightUID isEqual:self.rightUID])) {
        BOOL swapped = [self.spectrumLeftUID isEqual:self.rightUID] && [self.spectrumRightUID isEqual:self.leftUID];
        [self endSpectrum:@"音频输出已变化，频谱已停止" swapped:swapped];
    }
    self.hasBlackHole = [PairEngine blackHoleAvailable];
    [self updateAutoSyncRoute];
    [self updateStatus];
}

- (void)tick:(NSTimer *)timer {
    if (self.startingEngine || self.recovering || self.quittingDuringStart || self.quittingAfterRestore) {
        [self updateAutoSyncRoute];
        return;
    }
    if (self.engine.running) {
        NSString *issue = [self.engine healthIssue];
        if (issue.length) {
            self.lastIssue = issue;
            if ([issue containsString:@"断开"]) self.connectionIssue = issue;
            [self stopRoute];
        }
    }
    [self refreshDevices];
}

- (AudioDeviceID)directDefault {
    if (self.wired || self.engine.running || self.routeBusy || !self.pairReady || !self.publicDevice) return 0;
    AudioDeviceID current = 0;
    UInt32 bytes = sizeof(current);
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&address,0,NULL,&bytes,&current)) return 0;
    return current == self.publicDevice ? current : 0;
}
- (void)updateAutoSyncRoute {
    if (!self.autoSync) return;
    // Measurement itself cannot make the route busy. It keeps the same
    // default device until playback switches, either UID changes or we quit.
    AudioDeviceID device = [self directDefault];
    if (device && device != self.syncDevice && self.autoSync.enabled) StopMIDIPairTest();
    self.syncDevice = device;
    [self.autoSync updateDevice:device left:self.leftUID right:self.rightUID];
}
- (void)toggleAutoSync:(NSButton *)sender {
    if (self.wired || self.routeBusy) return;
    BOOL enabled = sender.state == NSControlStateValueOn;
    if (enabled) StopMIDIPairTest();
    self.autoSync.enabled = enabled;
    [self updateAutoSyncRoute];
    [self updateStatus];
}
- (void)recalibrate:(id)sender {
    if (self.autoSync.busy || !self.autoSync.enabled) return;
    StopMIDIPairTest();
    [self updateAutoSyncRoute];
    if (self.syncDevice && !self.autoSync.busy) [self.autoSync recalibrate];
    [self updateStatus];
}
- (void)reflectAutoSync {
    BOOL show = !self.wired && (!self.engine.running || self.engine.systemVolumeMode);
    self.controls.syncToggle.hidden = self.controls.syncRetry.hidden = self.controls.syncStatus.hidden = !show;
    self.controls.slider.hidden = self.controls.delayValue.hidden = self.controls.stepper.hidden = self.controls.reset.hidden = show;
    self.controls.delayHeading.stringValue = show ? @"蓝牙双箱同步" : @"左右延时校准";
    if (!show) return;
    self.controls.syncToggle.state = self.autoSync.enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.controls.syncToggle.enabled = !self.routeBusy;
    self.controls.syncRetry.enabled = self.autoSync.enabled && !self.autoSync.busy && self.syncDevice && !self.routeBusy;
    self.controls.delayInfo.stringValue = @"直连时先发北京时间，再用短音和 Mac 内置麦克风校时，不保存录音。";
    self.controls.syncStatus.stringValue = self.autoSync.status ?: @"等待蓝牙双箱直连";
    self.controls.syncStatus.toolTip = self.autoSync.timeStatus.length ?
        [NSString stringWithFormat:@"%@\n%@",self.controls.syncStatus.stringValue,self.autoSync.timeStatus] :
        self.controls.syncStatus.stringValue;
}
- (void)submitDirectLevel:(float)level muted:(BOOL)muted {
    AudioDeviceID device = [self directDefault];
    if (!device || self.directDevice != device || !isfinite(level)) return;
    NSUInteger request = ++self.directRequest;
    self.directPendingUntil = NSProcessInfo.processInfo.systemUptime + 3;
    self.directIssue = nil;
    self.controls.balanceValue.stringValue = [NSString stringWithFormat:@"%.0f%%", level*100];
    self.controls.directMute.enabled = NO;
    [DirectVolume submitLevel:level muted:muted device:device completion:^(NSError *error) {
        if (request != self.directRequest || self.directDevice != device) return;
        self.directPendingUntil = 0;
        self.directIssue = error.localizedDescription;
        [self updateStatus];
    }];
}
- (void)changeDirectVolume:(NSSlider *)sender {
    float level = fmaxf(0,fminf(1,sender.floatValue));
    [self submitDirectLevel:level muted:level == 0];
}
- (void)toggleDirectMute:(id)sender {
    AudioDeviceID device = [self directDefault];
    if (!device || device != self.directDevice || !self.controls.directMute.enabled) return;
    BOOL muted = NO;
    NSNumber *level = [DirectVolume levelForDevice:device muted:&muted];
    if (level && level.floatValue > 0) [self submitDirectLevel:level.floatValue muted:!muted];
}
- (void)updateStatus {
    BOOL running = self.engine.running, ready = self.pairReady;
    self.controls.count.stringValue = [NSString stringWithFormat:self.wired ? @"已检测到 %lu 个 USB 音频输出" : @"已连接 %lu 台音乐模式蓝牙音箱",
                                      (unsigned long)self.devices.count];
    self.controls.settings.hidden = self.wired;
    self.controls.settings.enabled = !self.routeBusy && !self.autoSync.busy && !running &&
        !self.sendingLabels && !self.restoringScreen && !self.startingSpectrum && !self.spectrum;
    BOOL systemVolume = running && self.engine.systemVolumeMode;
    self.controls.usePair.title = self.wired ? @"聚合直出" : @"直连双箱";
    self.controls.usePair.toolTip = self.wired ? @"将 Mac 默认输出切到 MIDI 聚合。直出时不使用 App 的音量联动、平衡与延时。" :
        @"直接使用蓝牙 MIDI 聚合，可调双箱总音量。无需录制系统音频。";

    BOOL canStart = !running && ready && self.hasBlackHole && !self.restoringScreen && !self.sendingLabels;
    self.controls.start.enabled = (running && !systemVolume) || canStart;
    self.controls.start.title = running && !systemVolume ? @"停止兼容播放" : @"启用兼容播放";
    [self.controls.start setAccessibilityLabel:self.controls.start.title];
    self.controls.systemVolume.enabled = systemVolume || canStart;
    self.controls.systemVolume.title = systemVolume ? @"停止系统音量" : @"启用系统音量";
    [self.controls.systemVolume setAccessibilityLabel:self.controls.systemVolume.title];
    self.controls.start.toolTip = self.wired ?
        @"将每侧声道复制到对应音箱的两路输出，可手动延时。Mac 调节信号音量，机身档位独立。" :
        @"将每侧声道复制到对应音箱的两路输出，可手动延时。Mac 仍联动两台机身音量。";
    if (running) {
        self.controls.volumeHint.stringValue = self.wired ?
            @"用 Mac 音量键调节两路 USB 信号，机身音量独立。\n请保持 App 运行，播放器选择「系统默认输出」。" :
            @"用 Mac 音量键调节两台机身。任一音箱静音或归零都会让双箱静音。\n请保持 App 运行，播放器选择「系统默认输出」。";
    } else if (!self.wired) {
        self.controls.volumeHint.stringValue = @"直连时用下方滑块调节双箱，无需录制系统音频。\n使用控制中心调节音量时，需启用系统音量并允许系统音频。";
    } else if (!self.hasBlackHole && !self.recovering) {
        self.controls.volumeHint.stringValue = @"音量联动需要 BlackHole 2ch。聚合直出可独立使用。";
    } else {
        self.controls.volumeHint.stringValue = @"推荐「启用系统音量」，用 Mac 调节两路 USB 信号，机身音量独立。\n「聚合直出」不经过 App 的音量调节。";
    }
    self.controls.systemVolume.toolTip = self.wired ? @"Mac 同步调节左右声道，保留两台音箱的机身档位。" :
        @"请在 Mac 上调节音量。机身旋钮不控制另一台音箱的响度。首次启用时请按提示允许录制系统音频。";
    self.controls.makePair.enabled = ready && !running;
    self.controls.usePair.enabled = ready && !running;
    self.controls.left.picker.enabled = !running && self.devices.count > 0;
    self.controls.right.picker.enabled = !running && self.devices.count > 0;
    self.controls.swap.enabled = ready && !self.sendingLabels && !self.restoringScreen;
    self.controls.mode.enabled = !self.sendingLabels;
    if (self.sendingLabels || self.restoringScreen) {
        self.controls.left.picker.enabled = NO;
        self.controls.right.picker.enabled = NO;
    }
    self.controls.spectrumButton.title = self.spectrum ? @"停止小屏频谱" : @"开启小屏频谱";
    self.controls.spectrumButton.enabled = self.spectrum || (ready && !self.restoringScreen && !self.sendingLabels);
    self.controls.screenLabels.enabled = ready && !self.sendingLabels && !self.restoringScreen && !self.spectrum;
    self.controls.verifyScreens.hidden = !self.wired;
    self.controls.verifyScreens.enabled = self.controls.screenLabels.enabled;
    self.controls.screenResult.stringValue = self.screenStatus ?: (self.wired ? @"首次使用时，通过左声道试听确认两台屏幕的位置。" : @"经各自的蓝牙连接发送屏幕字母。");
    self.controls.screenResult.toolTip = self.controls.screenResult.stringValue;
    self.controls.testLeft.enabled = ready && !self.sendingLabels;
    self.controls.testRight.enabled = self.controls.testLeft.enabled;
    self.controls.testBoth.enabled = self.controls.testLeft.enabled;
    self.controls.slider.enabled = running && !systemVolume;
    self.controls.stepper.enabled = self.controls.slider.enabled;
    [self reflectBalance];
    [self reflectDelay];
    if (!self.hasBlackHole) self.controls.delayInfo.stringValue = @"系统音量和兼容播放都需要安装 BlackHole 2ch。";
    else if (systemVolume) self.controls.delayInfo.stringValue = @"正在使用时钟校正。需要手动延时时，先停止系统音量，再启用兼容播放。";
    else if (running) self.controls.delayInfo.stringValue = @"每只音箱的两路输出已启用。给先响的音箱增加延时，用同步脉冲复听。";
    else self.controls.delayInfo.stringValue = @"需要手动延时或让每只音箱的两路输出都发声时，再启用兼容播放。";
    [self reflectAutoSync];
    if (self.autoSync.busy) {
        self.controls.screenLabels.enabled = NO;
        self.controls.start.enabled = self.controls.systemVolume.enabled = NO;
        self.controls.makePair.enabled = self.controls.usePair.enabled = NO;
        self.controls.left.picker.enabled = self.controls.right.picker.enabled = self.controls.swap.enabled = NO;
        self.controls.testLeft.enabled = self.controls.testRight.enabled = self.controls.testBoth.enabled = NO;
        self.controls.spectrumButton.enabled = NO;
    }
    NSString *message;
    BOOL callMode = !self.wired && self.devices.count < 2 && self.callOutputs > 0;
    if (self.recovering) message = @"正在检查上次的音频输出…";
    else if (self.recoveryMessage.length) message = self.recoveryMessage;
    else if (self.startingEngine) message = self.cancelling ? @"正在取消，系统音频返回后将恢复原输出…" :
        (!self.wired ? @"正在联动两台蓝牙音箱。如系统询问，请允许录制系统音频。"
                     : @"正在准备 USB 播放。若系统询问，请允许读取 BlackHole 音频。");
    else if (self.lastIssue.length) message = self.lastIssue;
    else if (callMode) message = @"音箱处于蓝牙通话模式。将输入改为 Mac 麦克风并关闭占用音箱麦克风的通话。";
    else if (systemVolume) message = self.wired ?
        @"USB 系统音量已开启。键盘和控制中心同时调节左右声道的播放音量。" :
        @"蓝牙机身音量已联动。用 Mac 音量键或控制中心同时调节两只音箱。";
    else if (running) message = self.wired ?
        @"USB 兼容播放已开启。Mac 调节两路信号，机身音量独立。" :
        @"蓝牙兼容播放已开启。Mac 联动两台机身音量，可手动调节延时。";
    else if (!ready && self.wired) message = @"用两条支持数据的 USB 线连接音箱，分别选择对应的 USB 音频输出。";
    else if (self.devices.count < 2) message = @"点「配对音箱」连接两台 MiniToo 的 Audio 设备。";
    else if (!ready) message = @"为左右声道各选择一台已连接的音箱。";
    else if (self.publicDevice) {
        AudioDeviceID current = kAudioObjectUnknown;
        UInt32 bytes = sizeof(current);
        AudioObjectPropertyAddress address = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &bytes, &current);
        if (!self.wired && current == self.publicDevice) {
            message = self.directIssue ?: (self.directDevice ? @"蓝牙双箱已直连。音乐和浏览器请使用系统默认输出。" :
                @"已选择蓝牙聚合，暂时无法读取两台音箱音量。请检查连接。");
        } else message = current == self.publicDevice ? [NSString stringWithFormat:@"Mac 正在使用「%@」聚合直出，音量联动未开启。", self.publicName] :
            [NSString stringWithFormat:@"已创建「%@」，可在音频 MIDI 设置或音乐软件中选择。", self.publicName];
    }
    else message = self.wired ? @"日常播放可直接启用系统音量。需要在音乐软件中单独选择双箱时，可创建 MIDI 聚合。" :
        @"点「直连双箱」即可将双箱设为 Mac 默认输出。";
    if (self.wired && ready && !self.lastIssue.length && [NSUserDefaults.standardUserDefaults boolForKey:@"usb.verifyPositions"]) {
        message = [message stringByAppendingString:@" 两台 USB 音箱的标识已变化，请用左右试听核对摆位。"];
    }
    self.controls.status.stringValue = message;
    self.controls.status.toolTip = message;
    self.controls.status.textColor = (self.lastIssue.length || self.recoveryMessage.length) && !self.recovering
        ? NSColor.systemRedColor : NSColor.labelColor;
    if (self.startingEngine || self.recovering || self.startingSpectrum || self.recoveryMessage.length) {
        self.controls.makePair.enabled = self.controls.usePair.enabled = NO;
        self.controls.left.picker.enabled = self.controls.right.picker.enabled = self.controls.swap.enabled = NO;
        self.controls.mode.enabled = self.controls.screenLabels.enabled = self.controls.verifyScreens.enabled = NO;
        self.controls.testLeft.enabled = self.controls.testRight.enabled = self.controls.testBoth.enabled = NO;
        self.controls.spectrumButton.enabled = self.startingSpectrum && !self.cancellingSpectrum;
        if (self.startingSpectrum) self.controls.spectrumButton.title =
            self.cancellingSpectrum ? @"正在取消…" : @"取消开启频谱";
        self.controls.start.enabled = self.controls.systemVolume.enabled = NO;
        if (self.startingEngine) {
            NSButton *cancel = self.startingSystem ? self.controls.systemVolume : self.controls.start;
            cancel.title = self.cancelling ? @"正在取消…" : @"取消启动";
            cancel.toolTip = @"取消本次启动并保留原输出";
            cancel.enabled = !self.cancelling;
        } else if (self.recoveryMessage.length && !self.recovering) {
            self.controls.systemVolume.title = @"重试恢复输出";
            self.controls.systemVolume.toolTip = @"检查先前输出能否安全恢复，保留手动选择的新输出。";
            self.controls.systemVolume.enabled = YES;
        }
        [self.controls.start setAccessibilityLabel:self.controls.start.title];
        [self.controls.systemVolume setAccessibilityLabel:self.controls.systemVolume.title];
    }
}

- (NSString *)balanceIdentity:(NSString *)uid {
    if (!self.wired) return uid;
    for (NSDictionary *device in self.devices) {
        if ([device[@"uid"] isEqual:uid] && [device[@"name"] caseInsensitiveCompare:@"Divoom Audio"] == NSOrderedSame) {
            NSString *port = [MIDIPair usbPortIdentityForUID:uid];
            return port.length ? [@"port:" stringByAppendingString:port] : nil;
        }
    }
    return [@"uid:" stringByAppendingString:uid];
}
- (void)loadBalance {
    self.balanceKey = nil;
    if (self.pairReady) {
        NSString *left = [self balanceIdentity:self.leftUID], *right = [self balanceIdentity:self.rightUID];
        if (left && right && ![left isEqual:right]) {
            self.balanceReversed = [left compare:right options:NSLiteralSearch] == NSOrderedDescending;
            // Escape the two separators so unrelated pairs cannot share a preference key.
            NSString *(^escaped)(NSString *) = ^NSString *(NSString *value) {
                return [[value stringByReplacingOccurrencesOfString:@"%" withString:@"%25"] stringByReplacingOccurrencesOfString:@"|" withString:@"%7C"];
            };
            self.balanceKey = [NSString stringWithFormat:@"channelBalance.%@.%@|%@", self.wired ? @"usb" : @"bluetooth",
                               escaped(self.balanceReversed ? right : left), escaped(self.balanceReversed ? left : right)];
        }
    }
    double stored = self.balanceKey ? [NSUserDefaults.standardUserDefaults doubleForKey:self.balanceKey] : 0;
    self.engine.channelBalanceDB = balanceStep(self.balanceReversed ? -stored : stored);
    [self reflectBalance];
}
- (void)reflectBalance {
    AudioDeviceID device = [self directDefault];
    BOOL muted = NO;
    BOOL waiting = device && device == self.directDevice &&
        (self.controls.directSlider.cell.isHighlighted || self.directPendingUntil > NSProcessInfo.processInfo.systemUptime);
    NSNumber *level = device && !waiting ? [DirectVolume levelForDevice:device muted:&muted] : nil;
    BOOL direct = waiting || level != nil;
    if (self.directDevice != (direct ? device : 0)) {
        self.directRequest++;
        self.directPendingUntil = 0;
        self.directIssue = nil;
        self.directDevice = direct ? device : 0;
        self.controls.needsLayout = YES;
    }
    self.controls.directSlider.hidden = self.controls.directMute.hidden = !direct;
    self.controls.balanceSlider.hidden = self.controls.balanceReset.hidden = self.controls.balanceStepper.hidden = direct;
    self.controls.balanceHeading.stringValue = direct ? @"双箱总音量" : @"左右响度平衡";
    if (direct) {
        if (!waiting) {
            self.controls.directSlider.floatValue = level.floatValue;
            self.controls.directMute.enabled = level.floatValue > 0;
            self.controls.directMute.title = muted ? @"取消静音" : @"静音";
            self.controls.balanceValue.stringValue = [NSString stringWithFormat:@"%.0f%%", level.floatValue*100];
            self.controls.balanceHint.stringValue = muted || !level.floatValue ?
                @"双箱已静音。按 ⌘0 恢复，音量为零时请向右拖动滑块。" : @"同时调节两台机身。在本窗口按 ⌘↓ 调低、⌘↑ 调高、⌘0 静音。";
        }
        return;
    }
    BOOL ready = self.balanceKey.length > 0 && self.pairReady && self.engine.running;
    self.controls.balanceHint.stringValue = ready ? @"正在生效。向右减弱左箱，向左减弱右箱，每步 0.5 dB。" :
        self.engine.running ? @"请先确认两台音箱的连接与插口。" :
        @"聚合直出和普通试听不使用此校准。启用系统音量或兼容播放后可调。";
    double value = self.engine.channelBalanceDB;
    self.controls.balanceSlider.doubleValue = value;
    self.controls.balanceStepper.doubleValue = value;
    self.controls.balanceSlider.enabled = self.controls.balanceStepper.enabled = ready;
    self.controls.balanceReset.enabled = ready && value != 0;
    self.controls.balanceValue.stringValue = value ? [NSString stringWithFormat:@"%@减 %.1f dB", value > 0 ? @"左" : @"右", fabs(value)] : @"居中 · 0 dB";
    self.controls.balanceSlider.toolTip = self.controls.balanceValue.stringValue;
}
- (void)changeBalance:(NSControl *)sender {
    if (!self.balanceKey.length || !self.pairReady) return;
    double value = balanceStep(sender.doubleValue);
    self.engine.channelBalanceDB = value;
    if (value) [NSUserDefaults.standardUserDefaults setDouble:(self.balanceReversed ? -value : value) forKey:self.balanceKey];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:self.balanceKey];
    [self reflectBalance];
}
- (void)centerBalance:(id)sender {
    self.controls.balanceSlider.doubleValue = 0;
    [self changeBalance:self.controls.balanceSlider];
}

- (void)reflectDelay {
    BOOL systemVolume = self.engine.running && self.engine.systemVolumeMode;
    NSInteger value = systemVolume ? 0 : self.engine.delayMilliseconds;
    self.controls.slider.integerValue = value;
    self.controls.stepper.integerValue = value;
    self.controls.reset.enabled = self.engine.running && value != 0;
    self.controls.delayValue.stringValue = systemVolume ? @"时钟校正" : value ? [NSString stringWithFormat:@"%@箱延迟 %ld ms", value < 0 ? @"左" : @"右",
                                                  (long)labs(value)] : @"0 ms";
}
- (void)changeDelay:(NSControl *)sender {
    self.engine.delayMilliseconds = lround(sender.doubleValue);
    [NSUserDefaults.standardUserDefaults setInteger:self.engine.delayMilliseconds forKey:[self keyForMode:DelayKey]];
    [self reflectDelay];
}
- (void)resetDelay:(id)sender {
    self.controls.slider.integerValue = 0;
    [self changeDelay:self.controls.slider];
}

- (void)swapSpeakers:(id)sender {
    if (!self.pairReady || self.sendingLabels || self.restoringScreen || self.routeBusy || self.autoSync.busy) return;
    BOOL resume = self.engine.running;
    BOOL resumeSystemVolume = resume && self.engine.systemVolumeMode;
    AudioDeviceID existingPair = self.publicDevice;
    StopMIDIPairTest();
    if (resume && ![self stopRoute]) { [self updateStatus]; return; }
    NSString *oldLeft = self.leftUID;
    NSString *oldRight = self.rightUID;
    self.leftUID = oldRight;
    self.rightUID = oldLeft;
    self.lastIssue = nil;
    if (existingPair) {
        NSError *error = nil;
        if (![self ensurePublicPair:&error]) {
            self.leftUID = oldLeft;
            self.rightUID = oldRight;
            self.publicDevice = existingPair;
            if (resume) [self startRoutingUsingSystemVolume:resumeSystemVolume];
            self.lastIssue = error.localizedDescription;
            [self updateStatus];
            return;
        }
    }
    self.controls.slider.integerValue = -self.engine.delayMilliseconds;
    [self changeDelay:self.controls.slider];
    [self saveAssignment];
    [self showAssignments];
    if (resume) [self startRoutingUsingSystemVolume:resumeSystemVolume];
    if (self.spectrum) [self endSpectrum:@"左右已交换，频谱已停止" swapped:YES];
    else if (([self.linkedLeft isEqual:oldLeft] && [self.linkedRight isEqual:oldRight]) ||
             (self.wired && [self boundUSBScreens])) [self labelSpeakers:nil];
    else [self scheduleLabels];
    [self updateAutoSyncRoute];
    [self updateStatus];
}

- (void)pickSpeaker:(NSPopUpButton *)sender {
    NSString *uid = sender.selectedItem.representedObject;
    if (!uid || self.engine.running || self.autoSync.busy) return;
    StopMIDIPairTest();
    BOOL left = sender == self.controls.left.picker;
    NSString *previous = left ? self.leftUID : self.rightUID;
    NSString *other = left ? self.rightUID : self.leftUID;
    if ([uid isEqual:other] && self.pairReady) {
        [self swapSpeakers:sender];
        return;
    }
    [self invalidateScreenContext];
    if (self.spectrum) [self endSpectrum:@"音箱选择已变化，频谱已停止" swapped:NO];
    self.linkedLeft = self.linkedRight = self.screenStatus = nil;
    if (left) {
        self.leftUID = uid;
        if ([uid isEqual:other]) self.rightUID = previous;
    } else {
        self.rightUID = uid;
        if ([uid isEqual:other]) self.leftUID = previous;
    }
    self.lastIssue = nil;
    [self saveAssignment];
    [self showAssignments];
    [self scheduleLabels];
    [self reconcilePublicDevice];
    [self updateAutoSyncRoute];
    [self updateStatus];
}

- (BOOL)routeBusy {
    return self.startingEngine || self.startingSpectrum || self.recovering || self.recoveryMessage.length ||
           self.quittingDuringStart || self.quittingAfterRestore;
}
- (BOOL)stopRoute {
    if (!self.engine.running) return !self.recoveryMessage.length;
    [self.engine stop];
    self.recoveryMessage = self.engine.recoveryIssue;
    return !self.recoveryMessage.length;
}
- (void)completePendingQuit {
    self.quittingDuringStart = NO;
    if ([self applicationShouldTerminate:NSApp] == NSTerminateNow)
        [NSApp replyToApplicationShouldTerminate:YES];
}
- (void)retryRecovery {
    if (self.recovering || self.startingEngine || self.engine.running) return;
    self.recovering = YES;
    self.lastIssue = nil;
    [self updateStatus];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *issue = [PairEngine retryInterruptedRouting];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.recovering = NO;
            self.recoveryMessage = issue;
            if (self.quittingDuringStart) [self completePendingQuit];
            else [self refreshDevices];
        });
    });
}
- (void)startRoutingUsingSystemVolume:(BOOL)systemVolume {
    if (self.routeBusy || self.engine.running || self.autoSync.busy) return;
    [self loadBalance];
    StopMIDIPairTest();
    self.lastIssue = self.connectionIssue = nil;
    // No partially started audio state is visible to the UI or the heartbeat.
    PairEngine *candidate = [PairEngine new];
    [candidate snapshotStartupDefaults];
    candidate.channelBalanceDB = self.engine.channelBalanceDB;
    candidate.delayMilliseconds = self.engine.delayMilliseconds;
    NSString *left = self.leftUID, *right = self.rightUID;
    BOOL wired = self.wired;
    self.startingEngine = candidate;
    self.startingSystem = systemVolume;
    self.cancelling = NO;
    [self updateAutoSyncRoute];
    [self updateStatus];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL ready = !systemVolume || [MIDIPair ensureLeft:left right:right wired:wired error:&error] != 0;
        BOOL started = ready && (systemVolume ?
            [candidate startSystemVolumeWithLeftUID:left rightUID:right error:&error] :
            [candidate startWithLeftUID:left rightUID:right error:&error]);
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL cancel = self.quittingDuringStart || self.cancelling;
            self.startingEngine = nil;
            self.cancelling = NO;
            if (cancel) {
                [candidate stop];
            } else if (started) {
                self.engine = candidate;
                [self saveAssignment];
            } else {
                NSString *reason = error.localizedDescription ?: @"未能连接两台音箱，请检查后重试。";
                NSString *hint = error.localizedRecoverySuggestion;
                if ([reason containsString:@"268451843"])
                    reason = @"等待系统音频超时。允许录制系统音频后，请重新启用。";
                self.lastIssue = hint.length && ![reason containsString:hint] ?
                    [NSString stringWithFormat:@"%@ %@", reason, hint] : reason;
            }
            self.recoveryMessage = candidate.recoveryIssue;
            if (self.quittingDuringStart) [self completePendingQuit];
            else [self refreshDevices];
        });
    });
}
- (void)toggle:(id)sender {
    if (self.autoSync.busy) return;
    BOOL systemVolume = sender == self.controls.systemVolume;
    if (self.startingEngine) {
        if (systemVolume == self.startingSystem && !self.cancelling) {
            self.cancelling = YES;
            [self.startingEngine cancelStartup];
            [self updateStatus];
        }
        return;
    }
    if (self.recoveryMessage.length && systemVolume) { [self retryRecovery]; return; }
    if (self.routeBusy) return;
    if (self.engine.running) {
        if (self.engine.systemVolumeMode != systemVolume) return;
        if (self.spectrum) [self endSpectrum:systemVolume ? @"系统音量已停止，频谱已关闭" : @"兼容播放已停止，频谱已关闭" swapped:NO];
        [self stopRoute];
        self.lastIssue = nil;
    } else if (self.pairReady && self.hasBlackHole && !self.restoringScreen && !self.sendingLabels) {
        if (self.spectrum) [self endSpectrum:@"已切换播放方式，频谱已停止" swapped:NO];
        [self startRoutingUsingSystemVolume:systemVolume];
    }
    [self refreshDevices];
}
- (void)notePublicDevice:(AudioDeviceID)device {
    if (self.publicDevice == device && (!device || self.publicName.length)) return;
    self.publicDevice = device;
    self.publicName = nil;
    if (!device) return;
    CFStringRef name = NULL;
    UInt32 bytes = sizeof(name);
    AudioObjectPropertyAddress address = {kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(device, &address, 0, NULL, &bytes, &name) == noErr && name) {
        self.publicName = CFBridgingRelease(name);
    } else {
        self.publicName = @"Mini Too 双箱立体声";
    }
}
- (void)reconcilePublicDevice {
    AudioDeviceID device = kAudioObjectUnknown;
    if (self.pairReady) {
        device = [MIDIPair existingLeft:self.leftUID right:self.rightUID wired:self.wired];
        if (!device) {
            device = [MIDIPair existingLeft:self.rightUID right:self.leftUID wired:self.wired];
            if (device) {
                // Audio MIDI Setup owns the public speaker configuration across launches.
                BOOL relabel = self.needsRelabel || self.linkedLeft.length || self.writingStatic || self.restoringScreen;
                if (self.wired) relabel = [self boundUSBScreens].count == 2;
                if (!self.spectrum) {
                    [self invalidateScreenContext];
                    self.needsRelabel = relabel;
                }
                NSString *left = self.leftUID;
                self.leftUID = self.rightUID;
                self.rightUID = left;
                self.controls.slider.integerValue = -self.engine.delayMilliseconds;
                [self changeDelay:self.controls.slider];
                [self saveAssignment];
                [self showAssignments];
            }
        }
    }
    [self notePublicDevice:device];
    [self resumeScreenTasks];
}
- (AudioDeviceID)ensurePublicPair:(NSError **)error {
    AudioDeviceID device = [MIDIPair ensureLeft:self.leftUID right:self.rightUID wired:self.wired error:error];
    [self notePublicDevice:device];
    if (device) [self saveAssignment];
    return device;
}
- (void)makePair:(id)sender {
    if (!self.pairReady || self.engine.running || self.routeBusy || self.autoSync.busy) return;
    StopMIDIPairTest();
    NSError *error = nil;
    [self ensurePublicPair:&error];
    self.lastIssue = error.localizedDescription;
    [self updateAutoSyncRoute];
    [self updateStatus];
}
- (void)usePair:(id)sender {
    if (!self.pairReady || self.engine.running || self.routeBusy || self.autoSync.busy) return;
    StopMIDIPairTest();
    NSError *error = nil;
    AudioDeviceID device = [self ensurePublicPair:&error];
    if (device) [MIDIPair selectDevice:device error:&error];
    self.lastIssue = error.localizedDescription;
    [self updateAutoSyncRoute];
    [self updateStatus];
}
- (void)test:(id)sender {
    if (!self.pairReady || self.routeBusy || self.sendingLabels || self.autoSync.busy) return;
    NSError *error = nil;
    if (self.engine.running) {
        [self.engine requestTest:[sender tag] error:&error];
    } else {
        StopMIDIPairTest();
        AudioDeviceID device = [self ensurePublicPair:&error];
        if (device) PlayMIDIPairTest(device, [sender tag], &error);
    }
    self.lastIssue = error.localizedDescription;
    [self updateStatus];
}
- (void)invalidateScreenContext {
    self.screenGeneration++;
    self.cancellingSpectrum = NO;
    self.needsRelabel = !self.pairReady && (self.linkedLeft.length || self.spectrum || self.writingStatic);
    self.linkedLeft = self.linkedRight = self.screenStatus = nil;
}

- (void)resumeScreenTasks {
    if (self.writingStatic || self.restoringScreen || self.startingSpectrum || self.spectrum) return;
    if (self.quittingAfterRestore) {
        self.quittingAfterRestore = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ [NSApp replyToApplicationShouldTerminate:YES]; });
        return;
    }
    if (!self.needsRelabel || self.sendingLabels || !self.pairReady) return;
    if (self.automaticallyLabel && (NSProcessInfo.processInfo.systemUptime < self.labelsDue ||
        self.autoSync.busy || self.window.attachedSheet)) return;
    self.needsRelabel = NO;
    // Automatic MIDI changes must never trigger a USB confirmation tone.
    if (!self.wired) {
        [self labelSpeakers:nil];
    } else {
        NSArray *bound = [self boundUSBScreens];
        if (bound.count == 2) [self writeLeftScreen:bound[0] rightScreen:bound[1] verify:NO];
        else self.screenStatus = @"请重新核对 USB 音箱与屏幕。";
    }
}

- (void)finishLabels:(NSString *)message {
    self.sendingLabels = NO;
    self.screenStatus = message;
    [self updateStatus];
    [self resumeScreenTasks];
}

- (void)rememberLabelledPair {
    self.linkedLeft = self.leftUID;
    self.linkedRight = self.rightUID;
    [NSUserDefaults.standardUserDefaults setObject:@[self.leftUID, self.rightUID] forKey:[self keyForMode:@"labelledPair"]];
}

- (void)writeLeftScreen:(NSString *)leftAddress rightScreen:(NSString *)rightAddress verify:(BOOL)verify {
    NSString *leftUID = self.leftUID, *rightUID = self.rightUID;
    BOOL wired = self.wired;
    NSArray<NSString *> *usbKeys = wired ? [self currentUSBKeys] : nil;
    if (wired && usbKeys.count != 2) {
        [self finishLabels:@"无法唯一识别当前两台 USB 音箱的连接，请检查数据线和设备选择。"];
        return;
    }
    self.sendingLabels = YES;
    self.writingStatic = YES;
    NSUInteger generation = self.screenGeneration;
    self.linkedLeft = self.linkedRight = nil;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:[self keyForMode:@"labelledPair"]];
    // A new position check may replace the old port mapping. The temporary
    // letters must not silently count as confirmation if the user cancels.
    if (verify && wired) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"usb.verifyPositions"];
        if ([self boundUSBScreens].count == 2)
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"usb.confirmedScreenPorts"];
    }
    self.screenStatus = verify ? @"正在发送位置核对用的临时 L / R…" : @"正在发送左右屏幕标记…";
    [self updateStatus];
    [ScreenLabels sendLeft:leftAddress right:rightAddress completion:^(BOOL leftACK, BOOL rightACK, NSString *message) {
        self.writingStatic = NO;
        if (generation != self.screenGeneration || (verify && self.quittingAfterRestore)) {
            [self finishLabels:self.screenStatus];
            return;
        }
        if ((wired && ![usbKeys isEqual:[self currentUSBKeys]]) || wired != self.wired || ![self.leftUID isEqual:leftUID] || ![self.rightUID isEqual:rightUID] || !self.pairReady) {
            [self finishLabels:@"音频连接已变化，请重新核对屏幕。"];
            return;
        }
        NSString *result = [NSString stringWithFormat:@"L %@   R %@",
                            leftACK ? @"已确认" : @"未收到回执", rightACK ? @"已确认" : @"未收到回执"];
        if (!leftACK || !rightACK) {
            if (!wired && self.retryLabel > 0 && !self.quittingAfterRestore) {
                self.retryLabel--;
                self.needsRelabel = YES;
                self.labelsDue = NSProcessInfo.processInfo.systemUptime + 2;
            }
            [self finishLabels:[NSString stringWithFormat:@"%@。%@", result, message.length ? message : @"请确认两台音箱的蓝牙连接后再试。"]];
        } else if (verify) {
            self.screenStatus = [result stringByAppendingString:@"。请核对实际发声的左箱。"];
            [self updateStatus];
            [self confirmLeftScreen:leftAddress other:rightAddress leftUID:leftUID rightUID:rightUID connections:usbKeys];
        } else {
            self.retryLabel = 0;
            [self rememberLabelledPair];
            [self finishLabels:result];
        }
    }];
}

- (void)confirmLeftScreen:(NSString *)first other:(NSString *)second leftUID:(NSString *)leftUID rightUID:(NSString *)rightUID connections:(NSArray *)keys {
    if (!self.pairReady || ![keys isEqual:[self currentUSBKeys]] || ![self.leftUID isEqual:leftUID] || ![self.rightUID isEqual:rightUID]) {
        [self finishLabels:@"音频连接已变化，请重新核对屏幕。"];
        return;
    }
    if (self.engine.running) {
        NSError *error = nil;
        if (![self.engine requestTest:1 error:&error]) {
            [self finishLabels:error.localizedDescription ?: @"试听未开始，请检查音量和静音状态。"];
            return;
        }
    } else {
        NSError *error = nil;
        AudioDeviceID device = [self ensurePublicPair:&error];
        if (!device || !PlayMIDIPairTest(device, 1, &error)) {
            [self finishLabels:error.localizedDescription ?: @"左声道试听未能开始，请检查音箱连接后重试。"];
            return;
        }
    }
    NSAlert *dialog = [NSAlert new];
    dialog.messageText = @"发出测试音的左箱，屏幕显示哪个字母？";
    dialog.informativeText = @"请确认一台显示 L、另一台显示 R，然后选发声那台的字母。App 按这两个 USB 插口记住对应关系。调换两根线或两只音箱后，请重新核对。";
    [dialog addButtonWithTitle:@"显示 L"];
    [dialog addButtonWithTitle:@"显示 R"];
    [dialog addButtonWithTitle:@"再听一次"];
    [dialog addButtonWithTitle:@"暂不绑定"];
    NSUInteger generation = self.screenGeneration;
    [dialog beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (generation != self.screenGeneration) {
            [self finishLabels:self.screenStatus];
            return;
        }
        if (![keys isEqual:[self currentUSBKeys]] || ![self.leftUID isEqual:leftUID] || ![self.rightUID isEqual:rightUID] || !self.pairReady) {
            [self finishLabels:@"音频连接已变化，请重新核对屏幕。"];
            return;
        }
        if (result == NSAlertThirdButtonReturn) {
            [self confirmLeftScreen:first other:second leftUID:leftUID rightUID:rightUID connections:keys];
            return;
        }
        if (result != NSAlertFirstButtonReturn && result != NSAlertSecondButtonReturn) {
            [self finishLabels:@"屏幕仍显示临时标记，声画对应尚待确认。"];
            return;
        }
        BOOL reverse = result == NSAlertSecondButtonReturn;
        NSArray *ports = [self currentUSBPorts];
        if (ports.count != 2 || ![keys isEqual:[self currentUSBKeys]]) {
            [self finishLabels:@"USB 插口已变化，请重新核对屏幕。"];
            return;
        }
        NSDictionary *bindings = @{ports[0]: reverse ? second : first, ports[1]:reverse ? first : second};
        [NSUserDefaults.standardUserDefaults setObject:bindings forKey:@"usb.confirmedScreenPorts"];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"usb.verifyPositions"];
        if (reverse) {
            [self writeLeftScreen:second rightScreen:first verify:NO];
        } else {
            [self rememberLabelledPair];
            [self finishLabels:@"L 已回执   R 已回执。已记住声画对应。"];
        }
    }];
}

- (void)pickTwoScreens:(NSArray<NSDictionary *> *)screens {
    NSAlert *dialog = [NSAlert new];
    dialog.messageText = @"选择要核对的两台屏幕";
    dialog.informativeText = @"接下来两台屏幕会分别显示临时字母，并播放左声道测试音。";
    NSView *list = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 330, 68)];
    NSMutableArray<NSPopUpButton *> *choices = [NSMutableArray array];
    for (NSUInteger index = 0; index < 2; index++) {
        NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 34 * (1 - index), 330, 30) pullsDown:NO];
        for (NSDictionary *screen in screens) {
            NSString *name = [NSString stringWithFormat:@"%@ · %@ · %@", screen[@"name"], screen[@"suffix"], [screen[@"connected"] boolValue] ? @"已连接" : @"未连接"];
            [popup addItemWithTitle:name];
            popup.lastItem.representedObject = screen[@"address"];
        }
        [popup setAccessibilityLabel:index ? @"第二台屏幕" : @"第一台屏幕"];
        [popup selectItemAtIndex:index];
        [choices addObject:popup];
        [list addSubview:popup];
    }
    dialog.accessoryView = list;
    [dialog addButtonWithTitle:@"发送并核对"];
    [dialog addButtonWithTitle:@"取消"];
    self.sendingLabels = YES;
    NSUInteger generation = self.screenGeneration;
    NSArray *keys = [self currentUSBKeys];
    [self updateStatus];
    [dialog beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (generation != self.screenGeneration || ![keys isEqual:[self currentUSBKeys]]) {
            [self finishLabels:generation == self.screenGeneration ? @"USB 连接已变化，请重新核对屏幕。" : self.screenStatus];
            return;
        }
        if (result != NSAlertFirstButtonReturn) {
            [self finishLabels:@"已取消选择屏幕。"];
            return;
        }
        NSString *first = choices[0].selectedItem.representedObject;
        NSString *second = choices[1].selectedItem.representedObject;
        if (!self.pairReady || [first isEqual:second]) {
            [self finishLabels:@"请选择两台不同且可用的屏幕。"];
            return;
        }
        [self writeLeftScreen:first rightScreen:second verify:YES];
    }];
}

- (void)showLabelsVerifying:(BOOL)force {
    if (!self.pairReady || self.sendingLabels || self.spectrum || self.restoringScreen || self.startingSpectrum || self.quittingAfterRestore) return;
    if (!self.wired) {
        NSString *left = [ScreenLabels addressForAudioUID:self.leftUID];
        NSString *right = [ScreenLabels addressForAudioUID:self.rightUID];
        if (!left || !right || [left isEqual:right]) {
            [self finishLabels:@"无法从当前蓝牙播放设备识别两台独立的小屏。"];
            return;
        }
        [self writeLeftScreen:left rightScreen:right verify:NO];
        return;
    }
    NSArray<NSDictionary *> *screens = [[ScreenLabels pairedScreens] sortedArrayUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"connected" ascending:NO],
        [NSSortDescriptor sortDescriptorWithKey:@"address" ascending:YES]
    ]];
    NSArray *addresses = [screens valueForKey:@"address"];
    NSArray *keys = [self currentUSBKeys];
    if (keys.count != 2) {
        [self finishLabels:@"无法唯一识别当前两台 USB 音箱的连接，请检查数据线和设备选择。"];
        return;
    }
    NSArray *bound = [self boundUSBScreens];
    NSString *left = bound.firstObject, *right = bound.lastObject;
    if (!force && left.length && right.length && ![left isEqual:right] && [addresses containsObject:left] && [addresses containsObject:right]) {
        [self writeLeftScreen:left rightScreen:right verify:NO];
    } else if (screens.count == 2) {
        // These test markings become assignments only after the operator identifies the sounding speaker.
        [self writeLeftScreen:screens[0][@"address"] rightScreen:screens[1][@"address"] verify:YES];
    } else if (screens.count > 2) {
        [self pickTwoScreens:screens];
    } else {
        [self finishLabels:@"请在 Mac 蓝牙设置中配对两台 Mini Too，再发送屏幕标记。"];
    }
}
- (void)labelSpeakers:(id)sender { [self showLabelsVerifying:NO]; }
- (void)verifyScreens:(id)sender { [self showLabelsVerifying:YES]; }

- (void)restoreStaticScreens {
    if (self.frameInFlight || !self.restoringScreen) return;
    if (self.spectrumConnections) {
        NSString *currentLeft = [MIDIPair usbConnectionIdentityForUID:self.spectrumLeftUID];
        NSString *currentRight = [MIDIPair usbConnectionIdentityForUID:self.spectrumRightUID];
        if (!currentLeft || !currentRight || ![self.spectrumConnections isEqual:@[currentLeft, currentRight]]) self.skipStaleRestore = YES;
    }
    NSArray *connections = self.spectrumConnections;
    self.spectrumConnections = nil;
    if (self.skipStaleRestore) {
        self.skipStaleRestore = NO;
        self.restoringScreen = NO;
        self.spectrumLeft = self.spectrumRight = self.spectrumLeftUID = self.spectrumRightUID = nil;
        if (self.spectrumGeneration == self.screenGeneration) self.screenStatus = self.endSpectrumMessage;
        [self updateStatus];
        [self resumeScreenTasks];
        return;
    }
    NSString *left = self.spectrumLeft, *right = self.spectrumRight, *reason = self.endSpectrumMessage;
    [ScreenLabels sendLeft:left right:right completion:^(BOOL leftOK, BOOL rightOK, NSString *detail) {
        self.restoringScreen = NO;
        self.spectrumLeft = self.spectrumRight = nil;
        if (self.spectrumGeneration == self.screenGeneration && self.pairReady &&
            [self.spectrumLeftUID isEqual:self.leftUID] && [self.spectrumRightUID isEqual:self.rightUID] &&
            (!connections || [connections isEqual:[self currentUSBKeys]])) {
            self.screenStatus = [NSString stringWithFormat:@"%@。静态 L %@，R %@。", reason,
                                 leftOK ? @"已回执" : @"未回执", rightOK ? @"已回执" : @"未回执"];
            if (leftOK && rightOK) [self rememberLabelledPair];
            else {
                self.linkedLeft = self.linkedRight = nil;
                [NSUserDefaults.standardUserDefaults removeObjectForKey:[self keyForMode:@"labelledPair"]];
                if (detail.length) self.screenStatus = [self.screenStatus stringByAppendingString:detail];
            }
        } else if (self.spectrumGeneration == self.screenGeneration) {
            self.screenStatus = @"音频连接已变化，请重新核对屏幕。";
        }
        self.spectrumLeftUID = self.spectrumRightUID = nil;
        [self updateStatus];
        [self resumeScreenTasks];
    }];
}
- (void)endSpectrum:(NSString *)reason swapped:(BOOL)swapped {
    if (!self.spectrum) return;
    [self.spectrum stop];
    self.spectrum = nil;
    self.sentBandSteps = nil;
    self.restoringScreen = YES;
    self.endSpectrumMessage = reason;
    if (swapped) {
        NSString *left = self.spectrumLeft, *uid = self.spectrumLeftUID;
        self.spectrumLeft = self.spectrumRight;
        self.spectrumRight = left;
        self.spectrumLeftUID = self.spectrumRightUID;
        self.spectrumRightUID = uid;
        if (self.spectrumConnections.count == 2) self.spectrumConnections = @[self.spectrumConnections[1], self.spectrumConnections[0]];
    }
    if (self.spectrumGeneration == self.screenGeneration)
        self.screenStatus = [reason stringByAppendingString:@"，正在恢复字母…"];
    // Wait for the old write's callback before writing the final static frame.
    if (self.frameInFlight) [ScreenLabels cancelSpectrum];
    else [self restoreStaticScreens];
    [self updateStatus];
}
- (void)scheduleFrameFor:(MiniSpectrum *)capture {
    // The transport already waits for both acknowledgments. Analysis runs
    // independently during the transfer and keeps the strongest pending peaks.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self.spectrum == capture) [self sendLatestFrame:capture];
    });
}
- (void)sendLatestFrame:(MiniSpectrum *)capture {
    if (self.spectrum != capture || self.frameInFlight) return;
    if (self.autoSync.busy) { [self scheduleFrameFor:capture]; return; }
    if (self.spectrumConnections && ![self.spectrumConnections isEqual:[self currentUSBKeys]]) {
        self.skipStaleRestore = YES;
        [self endSpectrum:@"USB 连接已变化，频谱已停止。原插口重连后可重新开启" swapped:NO];
        return;
    }
    NSArray<NSArray<NSNumber *> *> *levels = [capture levels];
    if (levels.count != 2 || levels[0].count != 16 || levels[1].count != 16) {
        self.screenStatus = @"频谱已开启，等待播放数据…";
        [self updateStatus];
        [self scheduleFrameFor:capture];
        return;
    }
    uint8_t steps[32];
    for (NSUInteger channel = 0; channel < 2; ++channel) {
        for (NSUInteger band = 0; band < 16; ++band) {
            double v = levels[channel][band].doubleValue;
            steps[channel * 16 + band] = (uint8_t)lround(fmin(1, fmax(0, v)) * 16);
        }
    }
    NSData *snapshot = [NSData dataWithBytes:steps length:sizeof(steps)];
    if ([self.sentBandSteps isEqual:snapshot]) {
        [self scheduleFrameFor:capture];
        return;
    }
    self.frameInFlight = YES;
    [ScreenLabels sendSpectrumLeft:self.spectrumLeft right:self.spectrumRight leftBands:levels[0] rightBands:levels[1]
        completion:^(BOOL leftOK, BOOL rightOK, NSString *detail) {
            self.frameInFlight = NO;
            if (self.spectrum != capture) {
                [self restoreStaticScreens];
                return;
            }
            if (!leftOK || !rightOK) {
                [self endSpectrum:[NSString stringWithFormat:@"频谱传输中断（L %@ / R %@）。%@",
                    leftOK ? @"已回执" : @"未回执", rightOK ? @"已回执" : @"未回执", detail ?: @""] swapped:NO];
                return;
            }
            self.sentBandSteps = snapshot;
            self.screenStatus = @"小屏频谱播放中。L、R 屏幕均已回执。";
            [self updateStatus];
            [self scheduleFrameFor:capture];
        }];
}
- (void)toggleSpectrum:(id)sender {
    if (self.quittingAfterRestore || self.startingEngine || self.recovering || self.autoSync.busy) return;
    if (self.startingSpectrum) {
        if (self.cancellingSpectrum) return;
        self.cancellingSpectrum = YES;
        self.screenGeneration++;
        self.screenStatus = @"已取消开启频谱，等待系统音频返回。";
        [self updateStatus];
        return;
    }
    if (self.spectrum) {
        [self endSpectrum:@"频谱已停止" swapped:NO];
        return;
    }
    if (self.restoringScreen || self.sendingLabels || !self.pairReady) return;
    AudioDeviceID source = self.engine.running ? BlackHoleOutput() : self.publicDevice;
    if (!source) {
        [self finishLabels:self.engine.running ? @"未找到 BlackHole 输入，请重新启动当前播放模式。" :
                          @"先启用系统音量，或创建 MIDI 聚合并将播放器送往该设备。"];
        return;
    }
    NSString *left, *right;
    if (self.wired) {
        NSArray *bound = [self boundUSBScreens];
        left = bound.firstObject;
        right = bound.lastObject;
        NSArray *paired = [[ScreenLabels pairedScreens] valueForKey:@"address"];
        if (!left || !right || [left isEqual:right] || ![paired containsObject:left] || ![paired containsObject:right]) {
            [self finishLabels:@"请先点「核对声画对应…」，确认两台 USB 音箱对应的蓝牙屏幕，再开启频谱。"];
            return;
        }
    } else {
        left = [ScreenLabels addressForAudioUID:self.leftUID];
        right = [ScreenLabels addressForAudioUID:self.rightUID];
        if (!left || !right || [left isEqual:right]) {
            [self finishLabels:@"尚未识别出与当前左右音箱匹配的两台蓝牙屏幕。"];
            return;
        }
    }
    NSArray *connections = self.wired ? [self currentUSBKeys] : nil;
    if (self.wired && connections.count != 2) {
        [self finishLabels:@"USB 连接未稳定，请稍后再开启频谱。"];
        return;
    }
    BOOL running = self.engine.running;
    NSString *leftUID = self.leftUID, *rightUID = self.rightUID;
    NSUInteger generation = self.screenGeneration;
    self.startingSpectrum = YES;
    [self updateAutoSyncRoute];
    self.screenStatus = @"正在开启频谱，请按系统提示允许录制系统音频。";
    [self updateStatus];
    // Core Audio may wait on the first system-audio permission prompt. Only
    // hand the new tap to the UI if its exact route is still current.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        MiniSpectrum *capture = [MiniSpectrum new];
        NSError *error = nil;
        BOOL started = [capture startDevice:source error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.startingSpectrum = NO;
            BOOL same = generation == self.screenGeneration && self.pairReady &&
                [leftUID isEqual:self.leftUID] && [rightUID isEqual:self.rightUID] &&
                (!connections || [connections isEqual:[self currentUSBKeys]]) &&
                running == self.engine.running && source == (running ? BlackHoleOutput() : self.publicDevice);
            if (!same || !started) {
                [capture stop];
                if (self.cancellingSpectrum) self.screenStatus = @"已取消开启频谱。";
                self.cancellingSpectrum = NO;
                if (generation == self.screenGeneration) {
                    self.screenStatus = !same ? @"音频连接已变化，请重新开启频谱。" :
                        error.localizedDescription ?: @"未能采集音频，请检查系统音频录制权限和当前聚合输出。";
                }
                [self updateStatus];
                [self resumeScreenTasks];
                return;
            }
            self.spectrumGeneration = generation;
            self.spectrumConnections = connections;
            self.spectrumFromCompatibility = running;
            self.spectrumDevice = source;
            self.spectrumLeftUID = leftUID;
            self.spectrumRightUID = rightUID;
            self.spectrumLeft = left;
            self.spectrumRight = right;
            self.sentBandSteps = nil;
            self.spectrum = capture;
            self.screenStatus = running ? @"正在读取 BlackHole 的左右声道…" : @"正在读取聚合设备的左右声道…";
            [self updateStatus];
            [self sendLatestFrame:capture];
        });
    });
}

- (void)openMIDI:(id)sender {
    NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.audio.AudioMIDISetup"];
    if (!url) url = [NSURL fileURLWithPath:@"/System/Applications/Utilities/Audio MIDI Setup.app"];
    [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:NSWorkspaceOpenConfiguration.configuration
        completionHandler:^(NSRunningApplication *app, NSError *error) {
            if (error) dispatch_async(dispatch_get_main_queue(), ^{
                self.lastIssue = error.localizedDescription;
                [self updateStatus];
            });
        }];
}
- (void)openBluetooth:(id)sender {
    if (!self.controls.settings.enabled || self.window.attachedSheet) return;
    StopMIDIPairTest();
    [self.window makeKeyAndOrderFront:nil];
    __weak Controller *weak = self;
    self.bluetoothPicker.didPreview = ^{
        if (weak.autoSync && !weak.needsRelabel) [weak scheduleLabels];
    };
    [self.bluetoothPicker presentForWindow:self.window left:self.leftUID right:self.rightUID completion:^(NSString *l,NSString *r) {
        Controller *owner = weak;
        if (!owner || owner.routeBusy || owner.engine.running) return;
        NSUInteger calls = 0;
        NSArray *available = Speakers(NO,&calls), *uids = [available valueForKey:@"uid"];
        if (![uids containsObject:l] || ![uids containsObject:r] || [l isEqual:r]) {
            owner.lastIssue = @"音箱连接已变化，请重新选择。";
            [owner refreshDevices]; return;
        }
        NSError *error = nil;
        AudioDeviceID d = [MIDIPair ensureLeft:l right:r wired:NO error:&error];
        if (d) {
            [owner invalidateScreenContext];
            owner.devices = available;
            owner.leftUID = l; owner.rightUID = r;
            owner.linkedLeft = owner.linkedRight = owner.screenStatus = nil;
            [owner notePublicDevice:d];
            [owner saveAssignment]; [owner showAssignments]; [owner scheduleLabels];
            [MIDIPair selectDevice:d error:&error];
        }
        owner.lastIssue = error.localizedDescription ?: (d ? nil : @"未能建立双箱输出。");
        [owner refreshDevices];
    }];
}
- (void)checkUpdates:(id)sender { CheckPairUpdates(); }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (self.window.attachedSheet && (item.action == @selector(test:) || item.action == @selector(swapSpeakers:))) return NO;
    if (item.action == @selector(openBluetooth:)) return self.controls.settings.enabled && !self.window.attachedSheet;
    if (item.action == @selector(test:)) return !self.autoSync.busy && !self.routeBusy && self.pairReady && !self.sendingLabels;
    if (item.action == @selector(swapSpeakers:)) return !self.autoSync.busy && !self.routeBusy && self.pairReady && !self.sendingLabels && !self.restoringScreen;
    return YES;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Launch Services normally reuses the running process. Guard direct launches too,
        // so a second copy cannot restore the first process's live audio route.
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"minitoo.stereopair.lock"];
        int lockFD = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
        if (lockFD < 0) return EXIT_FAILURE;
        if (flock(lockFD, LOCK_EX | LOCK_NB) < 0) {
            NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
            for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID ?: @""]) {
                if (app.processIdentifier != getpid()) [app activateWithOptions:0];
            }
            close(lockFD);
            return EXIT_SUCCESS;
        }
        NSApplication *application = NSApplication.sharedApplication;
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) Controller *controller = [Controller new];
        application.delegate = controller;
        [application run];
        close(lockFD);
    }
    return EXIT_SUCCESS;
}
