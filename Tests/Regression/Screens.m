// Import the real controller with in-memory preferences and no application,
// windows, Bluetooth, devices, permission requests or playback.
#import <AppKit/AppKit.h>
@interface MockDefaults : NSObject
@end
@implementation MockDefaults {
    NSMutableDictionary *_p;
}
+ (instancetype)standardUserDefaults {
    static MockDefaults *s;
    if (!s) {
        s = [MockDefaults new];
        s->_p = [NSMutableDictionary dictionary];
    }
    return s;
}
- (void)setObject:(id)v forKey:(NSString *)k {
    _p[k] = v;
}
- (void)setDouble:(double)v forKey:(NSString *)k {
    _p[k] = @(v);
}
- (void)setInteger:(NSInteger)v forKey:(NSString *)k {
    _p[k] = @(v);
}
- (void)setBool:(BOOL)v forKey:(NSString *)k {
    _p[k] = @(v);
}
- (void)removeObjectForKey:(NSString *)k {
    [_p removeObjectForKey:k];
}
- (NSString *)stringForKey:(NSString *)k {
    return _p[k];
}
- (NSArray *)arrayForKey:(NSString *)k {
    return _p[k];
}
- (NSDictionary *)dictionaryForKey:(NSString *)k {
    return _p[k];
}
- (BOOL)boolForKey:(NSString *)k {
    return [_p[k] boolValue];
}
- (NSInteger)integerForKey:(NSString *)k {
    return [_p[k] integerValue];
}
- (double)doubleForKey:(NSString *)k {
    return [_p[k] doubleValue];
}
@end
#define NSUserDefaults MockDefaults
static NSUInteger dialogCount, startupCancelCount, recoveries;
static NSModalResponse usbAnswer;
static NSString *simulatedRecoveryFailure;
@interface MockAlert : NSObject
@property(copy) NSString *messageText, *informativeText;
@property(strong) NSView *accessoryView;
@end
@implementation MockAlert
- (void)addButtonWithTitle:(NSString *)title {}
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))reply {
    dialogCount++;
    reply(usbAnswer);
}
@end
#define NSAlert MockAlert
static BOOL pauseStatic;
static void (^pendingStatic)(BOOL, BOOL, NSString *);
#import <CoreAudio/CoreAudio.h>
static AudioDeviceID fakeDefault = 152452;
static OSStatus fakeHAL(AudioObjectID id, const AudioObjectPropertyAddress *addr, UInt32 qs, const void *q,
                        UInt32 *size, void *value) {
    if (addr->mSelector == kAudioHardwarePropertyTranslateUIDToDevice ||
        addr->mSelector == kAudioHardwarePropertyDefaultOutputDevice) {
        *(AudioDeviceID *)value = addr->mSelector == kAudioHardwarePropertyDefaultOutputDevice ? fakeDefault : 152452;
        return noErr;
    }
    return kAudioHardwareUnknownPropertyError;
}
#define AudioObjectGetPropertyData fakeHAL
#define main AppEntry
#import "main.m"
#undef main
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation BluetoothPicker
@end
#pragma clang diagnostic pop
// Fake the detector and measurement lifecycle. No tones, microphone or HAL devices.
static NSUInteger syncStarts, syncUpdates, syncStops, syncRetries;
@implementation AutoSync {
    AudioDeviceID _device;
    NSString *_left, *_right;
    BOOL _measuring;
}
- (instancetype)init {
    if ((self = [super init])) _enabled = YES;
    return self;
}
- (BOOL)busy { return _measuring; }
- (NSString *)status { return _measuring ? @"校时中" : _device ? @"校时完成" : @"等待蓝牙双箱"; }
- (void)updateDevice:(AudioDeviceID)device left:(NSString *)left right:(NSString *)right {
    syncUpdates++;
    if (!self.enabled) device = 0;
    if (device) assert(device == fakeDefault && [left hasSuffix:@":output"] && [right hasSuffix:@":output"] && ![left isEqual:right]);
    if (device == _device && (!device || ([_left isEqual:left] && [_right isEqual:right]))) return;
    _device = device;
    _left = left;
    _right = right;
    _measuring = device != 0;
    if (device) syncStarts++;
}
- (void)recalibrate {
    assert(!_measuring && self.enabled && _device);
    _measuring = YES;
    syncRetries++;
}
- (void)finishMockMeasurement { _measuring = NO; }
- (void)stop { _measuring = NO; syncStops++; }
@end
static float directLevel = .25f;
static BOOL isMuted, deferVolume;
static NSUInteger directReads, directWrites;
static void (^volumeReply)(NSError *);
@implementation DirectVolume
+ (NSNumber *)levelForDevice:(AudioDeviceID)d muted:(BOOL *)muted {
    assert(d == fakeDefault && d == 65123);
    directReads++;
    *muted = isMuted;
    return @(directLevel);
}
+ (BOOL)setLevel:(float)level muted:(BOOL)muted device:(AudioDeviceID)d error:(NSError **)error {
    assert(0 && "UI must submit asynchronously");
    return NO;
}
@end
@implementation DirectVolume (Keys)
+ (void)installVolumeKeySupport {}
+ (void)submitLevel:(float)level muted:(BOOL)muted device:(AudioDeviceID)d completion:(void (^)(NSError *))reply {
    assert(NSThread.isMainThread && d == fakeDefault);
    directWrites++;
    isMuted = muted;
    directLevel = level;
    if (deferVolume) volumeReply = [reply copy];
    else reply(nil);
}
@end
void CheckPairUpdates(void) {}
static int directMode;
BOOL PlayMIDIPairTest(AudioDeviceID d, NSInteger mode, NSError **error) {
    directMode = mode;
    return YES;
}
void StopMIDIPairTest(void) { directMode = 0; }
static BOOL refuseEnsure, refuseSystemAudio;
static NSUInteger publicEnsures;
static NSString *currentLeft;
static NSString *currentRight;
static NSString *connectionGeneration = @"g1";
static NSString *portPrefix = @"hub1";
@implementation MIDIPair
+ (NSString *)usbPortIdentityForUID:(NSString *)uid {
    return uid.length ? [portPrefix stringByAppendingString:uid] : nil;
}
+ (NSString *)usbConnectionIdentityForUID:(NSString *)uid {
    return uid.length ? [connectionGeneration stringByAppendingString:uid] : nil;
}
+ (NSArray *)repairSelectedUSBIfNeeded {
    return nil;
}
+ (NSArray *)preferredUSBRolesForUIDs:(NSArray *)uids { return nil; }
+ (AudioDeviceID)existingLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired {
    return [currentLeft isEqual:left] && [currentRight isEqual:right] ? 65123 : 0;
}
+ (AudioDeviceID)ensureLeft:(NSString *)left
                      right:(NSString *)right
                      wired:(BOOL)wired
                      error:(NSError **)error {
    publicEnsures++;
    if (refuseEnsure)
        return 0;
    currentLeft = left;
    currentRight = right;
    return 65123;
}
+ (BOOL)selectDevice:(AudioDeviceID)device error:(NSError **)error {
    return YES;
}
@end
static NSString *sentLeft, *sentRight;
static BOOL screenACK = YES, holdFrame;
static NSUInteger wireFrames, staticFrames;
static void (^pendingFrame)(BOOL, BOOL, NSString *);
static NSNumber *level;
static BOOL refuseSpectrum, refuseTest;
@implementation MiniSpectrum
- (BOOL)startDevice:(AudioDeviceID)device error:(NSError **)error {
    assert(!NSThread.isMainThread);
    if (refuseSpectrum) {
        if (error) *error = [NSError errorWithDomain:@"SpectrumTest" code:1
            userInfo:@{NSLocalizedDescriptionKey:@"拒绝频谱权限"}];
        return NO;
    }
    return !!device;
}
- (void)stop {
}
- (NSArray *)levels {
    NSMutableArray *bands = [NSMutableArray array];
    for (int i = 0; i < 16; i++)
        [bands addObject:level ?: @0];
    return @[ bands, bands ];
}
@end
@implementation ScreenLabels
+ (void)sendBeijingTimeLeftUID:(NSString *)l rightUID:(NSString *)r current:(BOOL (^)(void))current
                    completion:(void (^)(BOOL,NSString *))done { done(current(),@"模拟对时"); }
+ (NSArray *)pairedScreens {
    return @[
        @{@"address" : @"A", @"name" : @"x", @"suffix" : @"01", @"connected" : @YES},
        @{@"address" : @"B", @"name" : @"x", @"suffix" : @"02", @"connected" : @YES}
    ];
}
+ (NSString *)addressForAudioUID:(NSString *)uid {
    return [uid hasSuffix:@"01:output"] ? @"A" : @"B";
}
+ (void)sendLeft:(NSString *)left right:(NSString *)right completion:(void (^)(BOOL, BOOL, NSString *))reply {
    staticFrames++;
    sentLeft = left;
    sentRight = right;
    if (pauseStatic) {
        pendingStatic = [reply copy];
        return;
    }
    reply(YES, screenACK, @"右箱连接失败");
}
+ (void)sendSpectrumLeft:(NSString *)left
                   right:(NSString *)right
               leftBands:(NSArray *)lb
              rightBands:(NSArray *)rb
              completion:(void (^)(BOOL, BOOL, NSString *))reply {
    wireFrames++;
    if (holdFrame)
        pendingFrame = [reply copy];
    else
        reply(YES, YES, @"");
}
+ (void)cancelSpectrum {
    if (pendingFrame) {
        void (^reply)(BOOL, BOOL, NSString *) = pendingFrame;
        pendingFrame = nil;
        reply(NO, NO, @"已取消");
    }
}
@end
static NSArray *fixtures;
static NSString *issue;
static NSInteger testMode;
@implementation PairEngine {
    BOOL _run, _system;
}
@synthesize delayMilliseconds = _delayMilliseconds;
@synthesize channelBalanceDB = _channelBalanceDB;
+ (NSArray *)outputDevices {
    return fixtures;
}
+ (BOOL)blackHoleAvailable {
    return YES;
}
+ (void)recoverInterruptedRouting {
}
+ (NSString *)retryInterruptedRouting {
    assert(!NSThread.isMainThread);
    recoveries++;
    return simulatedRecoveryFailure;
}
+ (NSString *)directTestIssueForDevice:(UInt32)device mode:(NSInteger)mode { return nil; }
- (NSString *)recoveryIssue { return nil; }
- (void)snapshotStartupDefaults {}
- (void)cancelStartup { startupCancelCount++; }
- (BOOL)requestTest:(NSInteger)mode error:(NSError **)error {
    if (refuseTest) {
        if (error) *error = [NSError errorWithDomain:@"TestMuted" code:1
            userInfo:@{NSLocalizedDescriptionKey:@"静音中"}];
        return NO;
    }
    testMode = mode;
    return YES;
}
- (void)stop {
    _run = NO;
    _system = NO;
}
- (uint64_t)leftSignalFrames {
    return 1;
}
- (uint64_t)rightSignalFrames {
    return 1;
}
- (BOOL)systemVolumeMode {
    return _system;
}
- (BOOL)startSystemVolumeWithLeftUID:(NSString *)l rightUID:(NSString *)r error:(NSError **)err {
    assert(!NSThread.isMainThread);
    if (refuseSystemAudio) {
        if (err)
            *err = [NSError
                errorWithDomain:@"RouteTest"
                           code:1
                       userInfo:@{
                           NSLocalizedDescriptionKey : @"系统音频权限被拒绝。",
                           NSLocalizedRecoverySuggestionErrorKey : @"请在隐私与安全性中允许系统音频录制。"
                       }];
        return NO;
    }
    assert([l isEqual:currentLeft] && [r isEqual:currentRight]);
    _run = YES;
    _system = YES;
    return YES;
}
- (BOOL)isRunning {
    return _run;
}
- (BOOL)startWithLeftUID:(NSString *)l rightUID:(NSString *)r error:(NSError **)err {
    return _run = !!l && !!r && ![l isEqual:r];
}
- (void)playTest:(NSInteger)mode {
    testMode = mode;
}
- (NSString *)healthIssue {
    return issue;
}
@end
@interface ModeStub : NSObject
@end
@implementation ModeStub
- (NSInteger)selectedSegment {
    return 1;
}
@end
static void waitUntilIdle(Controller *c) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4];
    while (c.startingEngine || c.startingSpectrum || c.recovering) {
        assert(deadline.timeIntervalSinceNow > 0);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    }
}
static void completeStatic(BOOL left, BOOL right) {
    assert(pendingStatic);
    void (^callback)(BOOL, BOOL, NSString *) = pendingStatic;
    pendingStatic = nil;
    pauseStatic = NO;
    callback(left, right, @"模拟回执");
}
static void transitions(void) {
    @autoreleasepool {
        Controller *c = [Controller new];
        c.engine = [PairEngine new];
        NSString *a = @"SimulatedMiniToo01:output", *b = @"SimulatedMiniToo02:output";
        NSArray *both = @[
            @{
                @"uid" : a,
                @"name" : @"Divoom MiniToo-Audio",
                @"channels" : @2,
                @"sampleRate" : @44100,
                @"bluetooth" : @YES
            },
            @{
                @"uid" : b,
                @"name" : @"Divoom MiniToo-Audio",
                @"channels" : @2,
                @"sampleRate" : @44100,
                @"bluetooth" : @YES
            }
        ];
        fixtures = both;
        currentLeft = a;
        currentRight = b;
        [c refreshDevices];
        [c labelSpeakers:nil];
        [c swapSpeakers:nil];
        printf("in-App swap: audio L=%s, sent L=%s\n", [ScreenLabels addressForAudioUID:c.leftUID].UTF8String,
               sentLeft.UTF8String);
        assert([c.leftUID isEqual:b] && [sentLeft isEqual:@"B"]);
        simulatedRecoveryFailure = @"暂时无法恢复原始输出";
        [c retryRecovery];
        assert(c.recovering && c.routeBusy);
        waitUntilIdle(c);
        assert(c.routeBusy && [c.recoveryMessage isEqual:simulatedRecoveryFailure]);
        simulatedRecoveryFailure = nil;
        [c toggle:nil];
        waitUntilIdle(c);
        assert(!c.routeBusy && !c.engine.running && !c.recoveryMessage && recoveries == 2);
        PairEngine *idle = c.engine;
        [c toggle:nil];
        assert(c.startingEngine && c.routeBusy && c.engine == idle);
        [c toggle:nil];
        assert(c.cancelling && startupCancelCount == 1);
        waitUntilIdle(c);
        assert(c.engine == idle && !c.engine.running && !c.routeBusy && !c.cancelling);
        puts("PASS failed restore can retry; cancelling a pending engine never publishes it");
        refuseSystemAudio = YES;
        [c toggle:nil];
        waitUntilIdle(c);
        assert(!c.engine.running && [c.lastIssue containsString:@"允许系统音频"]);
        printf("simulated denial displayed: %s\n", c.lastIssue.UTF8String);
        refuseSystemAudio = NO;
        [c toggle:nil];
        waitUntilIdle(c);
        assert(c.engine.running && !c.lastIssue);
        fixtures = @[ both[1] ];
        issue = @"音箱已断开，双箱播放已停止。";
        [c tick:nil];
        assert(!c.engine.running && !c.pairReady);
        fixtures = both;
        issue = nil;
        [c tick:nil];
        assert(c.pairReady && !c.engine.running && !c.lastIssue);
        assert([c.linkedLeft isEqual:b] && [sentLeft isEqual:@"B"] && staticFrames == 3);
        puts("PASS reconnect clears stale warning and re-confirms linked displays");
        [c toggle:nil];
        waitUntilIdle(c);
        assert(c.engine.running && !c.lastIssue);
        refuseSpectrum = YES;
        [c toggleSpectrum:nil];
        waitUntilIdle(c);
        assert(!c.spectrum && !wireFrames && [c.screenStatus containsString:@"拒绝频谱"]);
        refuseSpectrum = NO;
        [c toggleSpectrum:nil];
        assert(c.startingSpectrum);
        [c toggleSpectrum:nil];
        waitUntilIdle(c);
        assert(!c.spectrum && !wireFrames && [c.screenStatus containsString:@"取消"]);
        puts("PASS permission failure and startup cancellation send no spectrum");
        [c toggleSpectrum:nil];
        waitUntilIdle(c);
        assert(c.spectrum);
        pauseStatic = YES;
        [c changeMode:(id)[ModeStub new]];
        assert(!c.spectrum && !c.engine.running && !c.pairReady && c.wired && c.restoringScreen &&
               pendingStatic);
        completeStatic(YES,YES);
        assert(!c.restoringScreen && !c.screenStatus.length && !c.linkedLeft && !c.linkedRight);
        puts("PASS old Bluetooth restore never overwrites the new USB page");
        fixtures = @[
            @{@"uid":@"USB1", @"name":@"Divoom Audio", @"channels":@2, @"sampleRate":@48000, @"usb":@YES},
            @{@"uid":@"USB2", @"name":@"Divoom Audio", @"channels":@2, @"sampleRate":@48000, @"usb":@YES}
        ];
        currentLeft = @"USB1";
        currentRight = @"USB2";
        [c refreshDevices];
        assert(c.wired && c.pairReady);
        [c toggle:nil];
        waitUntilIdle(c);
        assert(c.engine.running);
        refuseTest = YES;
        [c verifyScreens:nil];
        assert(!dialogCount && !testMode && !c.sendingLabels && [c.screenStatus containsString:@"静音"]);
        assert([NSUserDefaults.standardUserDefaults boolForKey:@"usb.verifyPositions"]);
        refuseTest = NO;
        usbAnswer = NSAlertSecondButtonReturn;
        [c verifyScreens:nil];
        assert(dialogCount == 1 && testMode == 1 && !c.sendingLabels);
        assert([sentLeft isEqual:@"B"] && [[c boundUSBScreens].firstObject isEqual:@"B"]);
        assert(![NSUserDefaults.standardUserDefaults boolForKey:@"usb.verifyPositions"]);
        usbAnswer = NSModalResponseCancel;
        [c verifyScreens:nil];
        assert(dialogCount == 2 && ![c boundUSBScreens] && !c.linkedLeft && !c.sendingLabels);
        assert([NSUserDefaults.standardUserDefaults boolForKey:@"usb.verifyPositions"]);
        [c toggleSpectrum:nil];
        assert(!c.spectrum && !c.startingSpectrum && [c.screenStatus containsString:@"核对声画"]);
        puts("PASS muted USB test rejected before confirmation; only a confirmed answer binds the screens");
    }
}

static void midi(void) {
    @autoreleasepool {
        Controller *c = [Controller new];
        c.engine = [PairEngine new];
        NSString *a = @"SimulatedMiniToo01:output", *b = @"SimulatedMiniToo02:output";
        fixtures = @[
            @{
                @"uid" : a,
                @"name" : @"Divoom MiniToo-Audio",
                @"channels" : @2,
                @"sampleRate" : @44100,
                @"bluetooth" : @YES
            },
            @{
                @"uid" : b,
                @"name" : @"Divoom MiniToo-Audio",
                @"channels" : @2,
                @"sampleRate" : @44100,
                @"bluetooth" : @YES
            }
        ];
        currentLeft = a;
        currentRight = b;
        [c refreshDevices];
        [c labelSpeakers:nil];
        assert(c.pairReady && staticFrames == 1 && [sentLeft isEqual:@"A"]);
        printf("before: audio L = %s / display L = %s / displays updated %lu / status %s\n",
               [ScreenLabels addressForAudioUID:c.leftUID].UTF8String, sentLeft.UTF8String, staticFrames,
               c.screenStatus.UTF8String);
        currentLeft = b;
        currentRight = a;
        [c tick:nil];
        assert([c.leftUID isEqual:b] && [sentLeft isEqual:@"B"] && staticFrames == 2);
        assert([c.linkedLeft isEqual:b] && [c.linkedRight isEqual:a]);
        printf("after: audio L = %s / display L = %s / displays updated %lu / status %s\n",
               [ScreenLabels addressForAudioUID:c.leftUID].UTF8String, sentLeft.UTF8String, staticFrames,
               c.screenStatus.UTF8String);
        Controller *next = [Controller new];
        next.engine = [PairEngine new];
        [next loadAssignment];
        [next refreshDevices];
        assert([next.leftUID isEqual:b] && [next.linkedLeft isEqual:b]);
        printf("relaunch: audio L=%s / linked L=%s\n",
               [ScreenLabels addressForAudioUID:next.leftUID].UTF8String,
               [ScreenLabels addressForAudioUID:next.linkedLeft].UTF8String);
        [NSUserDefaults.standardUserDefaults setObject:@[a,b] forKey:@"labelledPair"];
        [next loadAssignment];
        assert(next.linkedLeft == nil && next.needsRelabel);
        [next refreshDevices];
        assert([next.linkedLeft isEqual:b] && [sentLeft isEqual:@"B"] && staticFrames == 3);
        pauseStatic = YES;
        [next labelSpeakers:nil];
        currentLeft = a;
        currentRight = b;
        [next tick:nil];
        assert(next.needsRelabel && !next.linkedLeft && staticFrames == 4);
        completeStatic(YES,YES);
        assert([next.linkedLeft isEqual:a] && [sentLeft isEqual:@"A"] && staticFrames == 5);
        puts("PASS ordered migration, MIDI swap and late receipt correction");
        screenACK = NO;
        [next labelSpeakers:nil];
        assert(!next.linkedLeft && ![NSUserDefaults.standardUserDefaults arrayForKey:@"labelledPair"]);
        assert([next.screenStatus containsString:@"未收到回执"]);
        screenACK = YES;
        pauseStatic = YES;
        [next labelSpeakers:nil];
        assert(next.sendingLabels && next.writingStatic);
        assert([next applicationShouldTerminate:(id)[NSObject new]] == NSTerminateLater);
        completeStatic(YES,YES);
        assert(!next.sendingLabels && !next.writingStatic && !next.quittingAfterRestore);
        puts("PASS failed receipt invalidated and quit deferred until static transfer completes");
    }
}

// The actual controller writes into plain in-memory fields. No NSApplication,
// window, native controls, or system output changes are needed for these checks.
@interface Field : NSObject
@property (copy) NSString *title, *toolTip, *stringValue, *accessibilityLabel, *keyEquivalent;
@property (strong) id textColor;
@property (getter=isEnabled) BOOL enabled;
@property BOOL hidden;
@property NSControlStateValue state;
@property float floatValue;
@property (strong) id cell;
@property NSInteger integerValue;
@end
@implementation Field
@end
@interface PanelFields : NSObject
@property (strong) Field *syncToggle, *syncRetry, *syncStatus, *delayHeading;
@property BOOL needsLayout;
@property (strong) Field *directSlider, *directMute, *balanceHeading;
@property (strong) Field *start, *systemVolume, *makePair, *usePair, *volumeHint, *status, *delayInfo, *slider;
@property (strong) id count, settings, mode, left, right, swap, spectrumButton, screenLabels, verifyScreens, screenResult;
@property (strong) id testLeft, testRight, testBoth, stepper, reset, delayValue;
@property (strong) id balanceSlider, balanceStepper, balanceReset, balanceValue, balanceHint;
@end
@implementation PanelFields
@end

static void checkAutoLabels(void) {
    @autoreleasepool {
        Controller *c=[Controller new];
        c.engine=[PairEngine new];
        c.automaticallyLabel=YES;
        currentLeft=@"SimulatedMiniToo01:output";
        currentRight=@"SimulatedMiniToo02:output";
        NSArray *both=@[
            @{@"uid":currentLeft,@"name":@"MiniToo",@"channels":@2,@"sampleRate":@44100,@"bluetooth":@YES},
            @{@"uid":currentRight,@"name":@"MiniToo",@"channels":@2,@"sampleRate":@44100,@"bluetooth":@YES}
        ];
        NSUInteger initial=staticFrames;
        fixtures=both;
        [c refreshDevices];
        assert(c.pairReady && c.needsRelabel && initial==staticFrames);
        c.labelsDue=0; screenACK=NO;
        [c refreshDevices];
        assert(initial+1==staticFrames && c.needsRelabel && !c.linkedRight);
        c.labelsDue=0;
        [c refreshDevices];
        [c refreshDevices];
        assert(initial+2==staticFrames && !c.needsRelabel && !c.linkedRight);
        screenACK=YES;fixtures=@[both[0]];
        [c refreshDevices];assert(!c.pairReady);
        fixtures=both;
        [c refreshDevices];c.labelsDue=0;
        [c refreshDevices];[c refreshDevices];
        assert(initial+3==staticFrames && [sentLeft isEqual:@"A"] && [sentRight isEqual:@"B"]);
        assert([c.screenStatus containsString:@"L 已确认"] && [c.screenStatus containsString:@"R 已确认"]);
        puts("PASS automatic labels on launch and reconnect, bounded retry, no repeat while idle");
    }
}
static void playbackModes(void) {
    @autoreleasepool {
        Controller *c = [Controller new];
        c.engine = [PairEngine new];
        currentLeft = @"SimulatedMiniToo01:output";
        currentRight = @"SimulatedMiniToo02:output";
        fixtures = @[
            @{@"uid": currentLeft, @"name": @"MiniToo", @"channels": @2, @"sampleRate": @44100, @"bluetooth": @YES},
            @{@"uid": currentRight, @"name": @"MiniToo", @"channels": @2, @"sampleRate": @44100, @"bluetooth": @YES}
        ];
        PanelFields *ui = [PanelFields new];
        ui.start = [Field new];
        ui.systemVolume = [Field new];
        ui.makePair = [Field new];
        ui.usePair = [Field new];
        ui.volumeHint = [Field new];
        ui.status = [Field new];
        ui.delayInfo = [Field new];
        ui.slider = [Field new];
        ui.directSlider = [Field new];
        ui.directMute = [Field new];
        ui.balanceHeading = [Field new];
        ui.syncToggle = [Field new];
        ui.syncRetry = [Field new];
        ui.syncStatus = [Field new];
        ui.delayHeading = [Field new];
        ui.testLeft = [Field new];
        ui.testRight = [Field new];
        ui.testBoth = [Field new];
        ui.settings = [Field new];
        c.controls = (id)ui;
        fakeDefault = 65123;
        [c refreshDevices];
        assert(!c.engine.running && ui.systemVolume.enabled &&
               [ui.volumeHint.stringValue containsString:@"无需录制系统音频"] &&
               [ui.volumeHint.stringValue containsString:@"控制中心"]);
        assert([ui.status.stringValue containsString:@"已直连"] && [ui.usePair.title isEqual:@"直连双箱"]);
        assert([ui.settings isEnabled]);
        assert(!ui.directSlider.hidden && ui.directSlider.floatValue == .25f && !directWrites);
        assert([ui.balanceHeading.stringValue isEqual:@"双箱总音量"]);
        c.autoSync = [AutoSync new];
        [c tick:nil];
        assert(syncStarts == 1 && c.autoSync.busy && c.syncDevice == fakeDefault);
        assert(![ui.settings isEnabled]);
        assert(!ui.syncToggle.hidden && ui.syncToggle.enabled && ui.syncToggle.state == NSControlStateValueOn);
        assert(!ui.syncRetry.enabled && !ui.start.enabled && !ui.systemVolume.enabled && ![ui.testLeft isEnabled]);
        assert([ui.delayInfo.stringValue containsString:@"内置麦克风"] && [ui.syncStatus.stringValue isEqual:@"校时中"]);
        assert(ui.directMute.enabled && !ui.directSlider.hidden && ui.slider.hidden);
        NSUInteger updates = syncUpdates;
        [c updateStatus];
        [c updateStatus];
        assert(syncUpdates == updates);
        NSUInteger before = publicEnsures;
        [c toggle:ui.systemVolume];
        [c test:nil];
        [c tick:nil];
        assert(!c.startingEngine && !c.engine.running && c.autoSync.busy && syncStarts == 1 && publicEnsures == before);
        [c toggleDirectMute:ui.directMute];
        assert(isMuted && directLevel == .25f && [ui.directMute.title isEqual:@"取消静音"]);
        deferVolume = YES;
        ui.directSlider.floatValue = .375f;
        [c changeDirectVolume:(id)ui.directSlider];
        assert(!isMuted && directLevel == .375f && directWrites == 2);
        directLevel = .25f;
        [c tick:nil];
        assert(ui.directSlider.floatValue == .375f);
        directLevel = .375f;
        deferVolume = NO;
        volumeReply(nil);
        volumeReply = nil;
        assert(ui.directMute.enabled && ui.directSlider.floatValue == .375f);
        fakeDefault = 152452;
        NSUInteger reads = directReads;
        [c tick:nil];
        [c changeDirectVolume:(id)ui.directSlider];
        assert(ui.directSlider.hidden && directWrites == 2 && directReads == reads);
        assert(!c.autoSync.busy && !c.syncDevice && !ui.syncRetry.enabled);
        fakeDefault = 65123;
        [c tick:nil];
        assert(c.autoSync.busy && syncStarts == 2);
        [c.autoSync finishMockMeasurement];
        [c tick:nil];
        assert(ui.syncRetry.enabled && [ui.syncStatus.stringValue isEqual:@"校时完成"]);
        [c recalibrate:nil];
        [c recalibrate:nil];
        assert(c.autoSync.busy && syncRetries == 1);
        ui.syncToggle.state = NSControlStateValueOff;
        [c toggleAutoSync:(id)ui.syncToggle];
        [c tick:nil];
        assert(!c.autoSync.busy && !c.autoSync.enabled && !ui.syncRetry.enabled && ui.systemVolume.enabled);
        puts("PASS default Bluetooth MIDI starts once, permits mute, blocks competing tones, cancels on output change, and supports retry");
        puts("PASS direct volume and mute, no heartbeat rollback or write after default-output change");
        assert(!ui.usePair.keyEquivalent.length && !ui.makePair.keyEquivalent.length &&
               !ui.systemVolume.keyEquivalent.length && !ui.start.keyEquivalent.length);
        [c toggle:ui.systemVolume];
        waitUntilIdle(c);
        assert(c.engine.running && c.engine.systemVolumeMode && !ui.start.enabled && !ui.slider.enabled);
        assert(ui.directSlider.hidden && [ui.balanceHeading.stringValue isEqual:@"左右响度平衡"]);
        assert([ui.systemVolume.title isEqual:@"停止系统音量"] && [ui.status.stringValue containsString:@"机身音量已联动"]);
        [c toggle:ui.systemVolume];
        [c toggle:ui.start];
        waitUntilIdle(c);
        assert(c.engine.running && !c.engine.systemVolumeMode && ui.slider.enabled && !ui.systemVolume.enabled);
        assert(ui.syncToggle.hidden && !ui.slider.hidden && c.syncDevice == 0);
        assert([ui.start.title isEqual:@"停止兼容播放"] && [ui.status.stringValue containsString:@"兼容播放"]);
        assert([ui.status.stringValue containsString:@"联动"] && [ui.volumeHint.stringValue containsString:@"Mac 音量键"]);
        assert([ui.delayInfo.stringValue containsString:@"两路输出"]);
        [c toggle:ui.start];
        fakeDefault = 152452;
        currentLeft = @"USB1";
        currentRight = @"USB2";
        fixtures = @[
            @{@"uid": currentLeft, @"name": @"Divoom Audio", @"channels": @2, @"sampleRate": @48000, @"usb": @YES},
            @{@"uid": currentRight, @"name": @"Divoom Audio", @"channels": @2, @"sampleRate": @48000, @"usb": @YES}
        ];
        [c changeMode:(id)[ModeStub new]];
        [c toggle:ui.start];
        waitUntilIdle(c);
        assert(c.wired && c.engine.running && !c.engine.systemVolumeMode && ui.slider.enabled);
        assert(ui.directSlider.hidden && [ui.usePair.title isEqual:@"聚合直出"]);
        assert(ui.syncToggle.hidden && ui.syncRetry.hidden && c.syncDevice == 0);
        assert([ui.status.stringValue containsString:@"USB 兼容"] && [ui.volumeHint.stringValue containsString:@"机身音量独立"]);
        [c toggle:ui.start];
        assert([c applicationShouldTerminate:(id)[NSObject new]] == NSTerminateNow);
        assert(syncStops == 1 && !c.autoSync);
        puts("PASS primary and compatibility actions, direct bypass disclosure and USB-specific controls");
    }
}
int main(int argc, char **argv) {
    if (argc > 1) {
        transitions();
        playbackModes();
        checkAutoLabels();
    } else
        midi();
    return 0;
}
