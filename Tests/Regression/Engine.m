// Exercises the shipping engine with an isolated, in-memory HAL and settings journal.
#ifdef NDEBUG
#error This regression suite requires assertions.
#endif
#import <AudioToolbox/AudioHardwareService.h>
#import <AVFoundation/AVFoundation.h>
#import "PairEngine.h"
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import "PairHardwareVolume.h"
#import <math.h>
#import <string.h>
#import <unistd.h>
#define AUDIO kAudioHardwarePropertyDefaultOutputDevice
#define ALERT kAudioHardwarePropertyDefaultSystemOutputDevice
enum { BH = 12, L = 13, R = 14, PUBLIC = 15, INTERNAL = 16, PRIVATE = 17, VOL = 18, T = 19 };
static NSArray *uids;
static NSDictionary *record;
static UInt32 media = PUBLIC, alerts = L;
static BOOL rejectPublic, missingLeft, missingRight, stalePublic, noPublic, denyReg;
static UInt32 muted[20];
static Float32 volume[20];
static BOOL reversed, incompletePublic, unsafeHardware, rejectHardware, followMedia;
static BOOL switchOnRegister, alertsOnRegister;
static PairEngine *cancelOnRegister;
static _Atomic(bool) hardwareGate, silenced;
static Float64 rate = 44100;
static AudioDeviceIOProc fp;
static void *obj;
static NSString *tapUid;
static UInt32 lastAssigned;
static BOOL bluetooth = NO;
static BOOL mixedTransport, callProfile, denyTap, denyAlert;
static int tapStarts, hardwareStarts;
static BOOL alive(int d) {
    return !((d == L && missingLeft) || (d == R && missingRight) ||
             (d == PUBLIC && (noPublic || stalePublic)));
}
static int countCh(int d, UInt32 scope) {
    if (callProfile && d == R) return 1;
    if (scope == kAudioObjectPropertyScopeInput)
        return d == BH || d == PRIVATE ? 2 : 0;
    if (d == PUBLIC)
        return noPublic ? 0 : 2 * (!missingLeft + !missingRight);
    if (d == PRIVATE)
        return bluetooth ? 4 : 6;
    return 2;
}
static OSStatus readBytes(UInt32 *n, void *v, void *src, UInt32 bytes) {
    if (v && *n < bytes)
        return -1;
    if (v)
        memcpy(v, src, bytes);
    *n = bytes;
    return noErr;
}
static OSStatus get(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qsz, const void *q,
                    UInt32 *n, void *v) {
    UInt32 u = 0;
    double db = rate;
    float f = 0;
    id ref = nil;
    switch (a->mSelector) {
    case kAudioHardwarePropertyTranslateUIDToDevice: {
        NSString *name = (__bridge NSString *)*(CFStringRef *)q;
        NSUInteger index = [uids indexOfObject:name];
        if (index == NSNotFound || index < BH || index > PRIVATE)
            return -1;
        u = (UInt32)index;
        if (!alive(u) && u != PUBLIC)
            u = 0;
        break;
    }
    case AUDIO:
        u = media;
        break;
    case ALERT:
        u = alerts;
        break;
    case kAudioDevicePropertyDeviceIsAlive:
        u = alive(d);
        break;
    case kAudioDevicePropertyTransportType:
        u = d == INTERNAL ? kAudioDeviceTransportTypeBuiltIn
                          : (bluetooth && (!mixedTransport || d != R) ?
                             kAudioDeviceTransportTypeBluetooth : kAudioDeviceTransportTypeUSB);
        break;
    case kAudioDevicePropertyNominalSampleRate:
        db = d == BH ? rate : 44100;
        return readBytes(n, v, &db, 8);
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        UInt32 labels[] = {reversed ? 3 : 1, reversed ? 1 : 3};
        return readBytes(n, v, labels, sizeof(labels));
    }
    case kAudioDevicePropertyMute:
        u = muted[d];
        break;
    case kAudioHardwareServiceDeviceProperty_VirtualMainVolume:
    case kAudioDevicePropertyVolumeScalar:
        f = volume[d];
        return readBytes(n, v, &f, 4);
    case kAudioDevicePropertyVolumeDecibels:
        f = -38.4;
        return readBytes(n, v, &f, 4);
    case kAudioDevicePropertyDeviceUID:
        ref = uids[d];
        break;
    case kAudioAggregateDevicePropertyTapList:
        ref = @[ tapUid ];
        break;
    case kAudioAggregateDevicePropertyMainSubDevice:
        ref = uids[L];
        break;
    case kAudioAggregateDevicePropertyFullSubDeviceList:
        ref = (bluetooth || d == PUBLIC) ? @[ uids[L], uids[R] ] : @[ uids[BH], uids[L], uids[R] ];
        break;
    case kAudioHardwarePropertyDevices: {
        UInt32 ds[] = {PUBLIC, INTERNAL};
        return readBytes(n, v, ds, sizeof(ds));
    }
    case kAudioAggregateDevicePropertyActiveSubDeviceList: {
        UInt32 ds[] = {BH, L, R};
        int offset = d == PUBLIC || bluetooth;
        int count = 3 - offset - (d == PUBLIC && (missingRight || incompletePublic));
        return readBytes(n, v, ds + offset, count * sizeof(UInt32));
    }
    case kAudioDevicePropertyStreamConfiguration: {
        int c = countCh(d, a->mScope);
        AudioBufferList list = {1, {{c, 0, NULL}}};
        return readBytes(n, v, &list, sizeof(list));
    }
    case kAudioDevicePropertyStreams: {
        UInt32 streams[] = {110, 111, 112};
        int count = countCh(d, a->mScope) / 2;
        return readBytes(n, v, streams, count * 4);
    }
    case kAudioStreamPropertyStartingChannel:
        u = 1 + 2 * (d - 110);
        break;
    case kAudioTapPropertyFormat:
    case kAudioStreamPropertyVirtualFormat: {
        AudioStreamBasicDescription fmt = {.mSampleRate = 44100,
                                           .mFormatID = kAudioFormatLinearPCM,
                                           .mFormatFlags = kAudioFormatFlagIsFloat,
                                           .mChannelsPerFrame = 2,
                                           .mBitsPerChannel = 32,
                                           .mBytesPerFrame = 8};
        return readBytes(n, v, &fmt, sizeof(fmt));
    }
    default:
        return -2;
    }
    if (ref) {
        CFTypeRef c = CFBridgingRetain(ref);
        return readBytes(n, v, &c, sizeof(c));
    }
    return readBytes(n, v, &u, 4);
}
static OSStatus put(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 n,
                    const void *v) {
    if (a->mSelector == kAudioDevicePropertyNominalSampleRate) {
        rate = *(Float64 *)v;
        return noErr;
    }
    UInt32 dst = *(UInt32 *)v;
    if (a->mSelector == AUDIO) {
        lastAssigned = dst;
        if ((rejectPublic || stalePublic) && dst == PUBLIC)
            return -123;
        if (followMedia && alerts == media) alerts = dst;
        media = dst;
    } else if (a->mSelector == ALERT) {
        if (denyAlert && dst == BH) return -97;
        alerts = dst;
    } else
        return -1;
    return noErr;
}
static OSStatus reg(AudioDeviceIOProc proc, void *context, AudioDeviceIOProcID *io) {
    [cancelOnRegister cancelStartup];
    if (switchOnRegister) media = INTERNAL;
    if (alertsOnRegister) alerts = INTERNAL;
    if (denyReg)
        return -771;
    fp = proc;
    obj = context;
    *io = proc;
    return noErr;
}
@interface FakeTap : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) BOOL privateTap;
@property(nonatomic) NSInteger muteBehavior;
@property(nonatomic, strong) NSUUID *UUID;
@end
@implementation FakeTap
- (instancetype)initExcludingProcesses:(NSArray *)processes andDeviceUID:(NSString *)uid withStream:(int)stream {
    assert([uid isEqual:uids[BH]] && stream == 0 && !processes.count);
    if ((self = [super init])) _UUID = [NSUUID UUID];
    return self;
}
@end
#define CATapDescription FakeTap
static OSStatus newTap(FakeTap *source, AudioObjectID *id) {
    if (denyTap) return -96;
    assert(source.privateTap && source.muteBehavior == CATapUnmuted);
    tapStarts++;
    tapUid = source.UUID.UUIDString;
    *id = T;
    return noErr;
}
enum { N = 512 };
static float input[2 * N], output[3][2 * N];
static OSStatus tick(void) {
    AudioBufferList in = {1, {{2, sizeof(input), input}}};
    struct {
        UInt32 count;
        AudioBuffer bufs[3];
    } out = {bluetooth ? 2 : 3};
    for (int j = 0; j < out.count; j++)
        out.bufs[j] = (AudioBuffer){2, sizeof(output[j]), output[j]};
    AudioTimeStamp now = {0};
    return fp(PRIVATE, &now, &in, &now, (AudioBufferList *)&out, &now, obj);
}
#define NSTemporaryDirectory() [NSString stringWithUTF8String:getenv("MINITOO_AUDIT_DIR")]
#define CFPreferencesAppSynchronize(x) true
#define CFPreferencesCopyAppValue(a, b) CFBridgingRetain(record)
#define CFPreferencesSetAppValue(a, b, c) (record = (__bridge NSDictionary *)(b))
#define AudioObjectHasProperty(d, a) ((a)->mElement == 0)
#define AudioObjectGetPropertyData get
#define AudioObjectGetPropertyDataSize(d, a, n, q, s) get(d, a, n, q, s, NULL)
#define AudioObjectSetPropertyData put
#define AudioHardwareCreateAggregateDevice(desc, agg) ((*(agg) = PRIVATE), noErr)
#define AudioHardwareDestroyAggregateDevice(d) ((void)0)
#define AudioHardwareCreateProcessTap newTap
#define AudioHardwareDestroyProcessTap(id) ((void)0)
#define AudioObjectAddPropertyListenerBlock(d, a, q, b) noErr
#define AudioObjectRemovePropertyListenerBlock(d, a, q, b) ((void)0)
#define AudioDeviceCreateIOProcID(agg, proc, state, io) reg(proc, state, io)
#define AudioDeviceStart(d, io) tick()
#define AudioDeviceStop(d, io) ((void)0)
#define AudioDeviceDestroyIOProcID(d, io) ((void)0)
#import "PairEngine.m"
// The direct test entry uses an in-memory fake player. No AVAudioPlayer is created.
static unsigned plays;
static BOOL muteDuringPrepare;
@interface FakeDirectPlayer : NSObject
@property(nonatomic, copy) NSString *currentDevice;
@property(nonatomic) BOOL playing;
@end
@implementation FakeDirectPlayer
- (instancetype)initWithData:(NSData *)wave fileTypeHint:(NSString *)hint error:(NSError **)error {
    if ((self = [super init])) assert(wave.length > 44);
    return self;
}
- (BOOL)prepareToPlay {
    if (muteDuringPrepare) muted[R] = 1;
    return YES;
}
- (BOOL)play { plays++; self.playing = YES; return YES; }
- (void)stop { self.playing = NO; }
@end
#define AVAudioPlayer FakeDirectPlayer
#define AVFileTypeWAVE @"mock-wave"
#import "MIDITestTone.m"
#undef AVAudioPlayer
#undef AVFileTypeWAVE
@implementation PairHardwareVolume
- (instancetype)initWithMaster:(AudioDeviceID)m left:(AudioDeviceID)l right:(AudioDeviceID)r {
    assert(m == BH && l == L && r == R);
    return [super init];
}
- (BOOL)start:(NSError **)e {
    hardwareStarts++;
    if (rejectHardware) {
        volume[R] = .95;
        return fail(e, @"mock readback failed");
    }
    return YES;
}
- (BOOL)unsafeToRestore { return unsafeHardware; }
- (_Atomic(bool) *)silencedFlag { return &silenced; }
- (BOOL)audible {
    return atomic_load(&hardwareGate);
}
- (const _Atomic(bool) *)audibleFlag {
    return &hardwareGate;
}
- (nullable NSString *)healthIssue {
    return nil;
}
- (void)stop {
}
@end
static float peak(int j) {
    float top = 0;
    for (int k = 0; k < 2 * N; k++)
        top = fmaxf(fabsf(output[j][k]), top);
    return top;
}
static void reset() {
    record = nil;
    media = PUBLIC;
    alerts = L;
    rate = 44100;
    lastAssigned = 0;
    memset(muted, 0, sizeof(muted));
    for (int i = 0; i < 20; i++) volume[i] = .4;
    cancelOnRegister = nil;
    switchOnRegister = alertsOnRegister = NO;
    reversed = incompletePublic = unsafeHardware = rejectHardware = followMedia = NO;
    atomic_store(&hardwareGate, true);
    atomic_store(&silenced, false);
    bluetooth = NO;
    tapStarts = hardwareStarts = 0;
    callProfile = mixedTransport = denyTap = denyAlert = NO;
    rejectPublic = missingLeft = missingRight = stalePublic = noPublic = denyReg = NO;
    memset(input, 0, sizeof(input));
    memset(output, 0, sizeof(output));
}
static PairEngine *start(BOOL system) {
    PairEngine *e = [PairEngine new];
    NSError *err = nil;
    BOOL ok = system ? [e startSystemVolumeWithLeftUID:uids[L] rightUID:uids[R] error:&err]
                     : [e startWithLeftUID:uids[L] rightUID:uids[R] error:&err];
    if (!ok) {
        printf("Error %s\n", err.localizedDescription.UTF8String);
        exit(1);
    }
    return e;
}
static void checkTone(BOOL system, BOOL bt) {
    reset();
    bluetooth = bt;
    muted[BH] = 1;
    PairEngine *e = start(system);
    assert(tapStarts == bt && hardwareStarts == bt && media == BH);
    assert(alerts == (bt || system ? BH : L));
    int left = bt ? 0 : 1, right = left + 1;
    NSError *error = nil;
    assert(![e requestTest:3 error:&error] && error);
    [e playTest:3];
    tick();
    assert(!peak(left) && !peak(right));
    muted[BH] = 0;
    if (!bt) assert(refreshTestLevel(BH, [e valueForKey:@"testLevel"]));
    for (int i = 0; i < 120; i++) {
        tick();
        assert(!peak(left) && !peak(right));
    }
    volume[BH] = 0;
    assert(![e requestTest:3 error:NULL]);
    tick();
    assert(!peak(left) && !peak(right));
    volume[BH] = .4;
    muted[L] = 1;
    assert(![e requestTest:1 error:NULL]);
    muted[L] = 0;
    volume[R] = 0;
    assert(![e requestTest:3 error:NULL]);
    volume[R] = .4;
    tick();
    assert([e requestTest:3 error:NULL]);
    tick();
    assert(peak(left) > 0 && peak(left) == peak(right));
    if (!bt) {
        assert(fabsf(peak(left) - .063f * powf(10.f, -38.4f / 20.f)) < .000001f);
        muted[BH] = 1;
        assert(refreshTestLevel(BH, [e valueForKey:@"testLevel"]));
        // Even if the mute and unmute both happen before another IOProc call,
        // neither the sequence nor any delayed history should come back.
        muted[BH] = 0;
        assert(refreshTestLevel(BH, [e valueForKey:@"testLevel"]));
    } else {
        // Hardware has already unmuted before the next callback. A separate
        // sticky event must still retire all remaining pulses.
        atomic_store(&silenced, true);
        assert(atomic_load(&hardwareGate));
    }
    for (int i = 0; i < 120; i++) {
        tick();
        assert(!peak(left) && !peak(right));
    }
    [e stop];
    assert(media == PUBLIC && alerts == L && !record && !e.recoveryIssue);
    printf("PASS %s %s: preflight, mute, zero, calibrated tone and no resumed pulses.\n",
           bt ? "BT" : "USB", system ? "system volume" : "compatibility");
}

static void checkDirect(void) {
    reset();
    for (int mode = 0; mode < 2; mode++) {
        bluetooth = mode;
        plays = 0;
        NSError *error = nil;
        muteDuringPrepare = YES;
        assert(!PlayMIDIPairTest(PUBLIC, 3, &error) && error && !plays && !activeTone && !toneMonitor);
        muteDuringPrepare = NO;
        muted[R] = 0;
        assert(PlayMIDIPairTest(PUBLIC, 3, NULL) && plays == 1 && activeTone.playing && toneMonitor.valid);
        assert(![PairEngine directTestIssueForDevice:PUBLIC mode:3]);
        muted[R] = 1;
        [toneMonitor fire];
        assert(!activeTone && !toneMonitor && plays == 1);
        error = nil;
        assert(!PlayMIDIPairTest(PUBLIC, 3, &error) && error && plays == 1);
        assert([PairEngine directTestIssueForDevice:PUBLIC mode:3]);
        assert(![PairEngine directTestIssueForDevice:PUBLIC mode:1]);
        reversed = YES;
        assert([PairEngine directTestIssueForDevice:PUBLIC mode:1]);
        assert(![PairEngine directTestIssueForDevice:PUBLIC mode:2]);
        reversed = NO;
        muted[R] = 0;
        volume[L] = 0;
        assert(!PlayMIDIPairTest(PUBLIC, 1, NULL) && plays == 1);
        assert([PairEngine directTestIssueForDevice:PUBLIC mode:1]);
        volume[L] = .4;
        missingRight = YES;
        assert([PairEngine directTestIssueForDevice:PUBLIC mode:1]);
        missingRight = NO;
    }
    puts("PASS direct USB / BT: mapped endpoints, mute, zero, interrupted preparation and in-flight cancellation.");
}
static void checkRecovery(void) {
    for (int mode = 0; mode < 6; ++mode) {
        reset();
        PairEngine *e = start(YES);
        missingRight = YES;
        if (mode == 1) stalePublic = YES;
        if (mode == 2) noPublic = YES;
        if (mode == 3) media = INTERNAL;
        if (mode == 4) muted[INTERNAL] = 1;
        if (mode == 5) volume[INTERNAL] = 0;
        assert(e.healthIssue);
        [e stop];
        if (mode < 3) {
            assert(media == BH && record && e.recoveryIssue && [PairEngine retryInterruptedRouting]);
            missingRight = stalePublic = noPublic = NO;
            assert(![PairEngine retryInterruptedRouting] && media == PUBLIC && !record);
        } else {
            assert(media == INTERNAL && !record && !e.recoveryIssue);
        }
    }
    reset();
    PairEngine *e = start(NO);
    rejectPublic = YES;
    [e stop];
    assert(e.recoveryIssue && media == BH && record && [PairEngine retryInterruptedRouting]);
    rejectPublic = NO;
    assert(![PairEngine retryInterruptedRouting] && media == PUBLIC && !record);
    reset();
    e = start(NO);
    rejectPublic = YES;
    muted[INTERNAL] = 1;
    [e stop];
    assert(!e.recoveryIssue && media == INTERNAL && !record);
    reset();
    e = start(YES);
    muted[BH] = 1;
    [e stop];
    assert(e.recoveryIssue && media == BH && alerts == BH && record);
    media = INTERNAL;
    alerts = INTERNAL;
    assert(![PairEngine retryInterruptedRouting] && media == INTERNAL && alerts == INTERNAL && !record);
    reset();
    alerts = PUBLIC;
    followMedia = YES;
    e = start(YES);
    assert(media == BH && alerts == BH);
    [e stop];
    assert(!e.recoveryIssue && media == PUBLIC && alerts == PUBLIC && !record);
    reset();
    e = start(YES);
    incompletePublic = YES;
    [e stop];
    assert(e.recoveryIssue && media == BH && record);
    incompletePublic = NO;
    assert(![PairEngine retryInterruptedRouting] && media == PUBLIC && !record);
    puts("PASS recovery: partial/offline pair, refused write, quiet fallback, alerts, manual selection and retry.");
}
static void checkCancellation(void) {
    for (int mode = 0; mode < 7; ++mode) {
        reset();
        PairEngine *e = [PairEngine new];
        [e snapshotStartupDefaults];
        if (mode == 0) [e cancelStartup];
        if (mode == 5) media = INTERNAL;
        if (mode == 6) alerts = INTERNAL;
        if (mode == 1) cancelOnRegister = e;
        if (mode == 2) switchOnRegister = YES;
        if (mode == 3) denyReg = YES;
        if (mode == 4) alertsOnRegister = YES;
        NSError *error = nil;
        assert(![e startSystemVolumeWithLeftUID:uids[L] rightUID:uids[R] error:&error]);
        assert(error && !e.running && !record && !lastAssigned);
        assert(media == ((mode == 2 || mode == 5) ? INTERNAL : PUBLIC));
        assert(alerts == ((mode == 4 || mode == 6) ? INTERNAL : L));
    }
    puts("PASS startup: cancellation, permission denial and user route changes while preparing.");
}
static void checkUnsafeHardware(void) {
    for (int failStart = 0; failStart < 2; ++failStart) {
        reset();
        bluetooth = YES;
        rate = 48000;
        PairEngine *e = [PairEngine new];
        unsafeHardware = rejectHardware = failStart;
        NSError *error = nil;
        BOOL started = [e startSystemVolumeWithLeftUID:uids[L] rightUID:uids[R] error:&error];
        assert(started != failStart);
        if (started) {
            unsafeHardware = YES;
            volume[L] = .85;
            [e stop];
        }
        assert(!e.running && e.recoveryIssue && media == BH && alerts == BH && rate == 48000 && record);
        assert([PairEngine retryInterruptedRouting] && media == BH && alerts == BH);
        if (failStart) {
            muted[L] = muted[R] = 1;
        } else {
            volume[L] = volume[R] = volume[BH];
        }
        assert(![PairEngine retryInterruptedRouting] && media == PUBLIC && alerts == L && !record);
    }
    puts("PASS failed BT start / stop: no unsafe bypass, restore rate and retry after safe readback.");
}
static void checkBluetoothModes(void) {
    // A nonzero synthetic input exercises the real callback. Neither button
    // should apply the BlackHole software gain to already pre-fader samples.
    for (int sign = -1; sign <= 1; sign += 2) {
        reset();
        bluetooth = YES;
        followMedia = YES;
        rate = 48000;
        alerts = sign < 0 ? L : R;
        volume[BH] = .9375f;
        volume[L] = volume[R] = .109375f;
        PairEngine *e = [PairEngine new];
        e.delayMilliseconds = sign * 10;
        for (int system = 0; system < 2; ++system) {
            for (int i = 0; i < N; ++i) {
                input[2*i] = .125f;
                input[2*i+1] = -.0625f;
            }
            [e snapshotStartupDefaults];
            NSError *error = nil;
            BOOL started = system ? [e startSystemVolumeWithLeftUID:uids[L] rightUID:uids[R] error:&error]
                                  : [e startWithLeftUID:uids[L] rightUID:uids[R] error:&error];
            assert(started && !error && e.systemVolumeMode == system);
            assert(tapStarts == system + 1 && hardwareStarts == system + 1);
            assert(media == BH && alerts == BH && rate == 44100 && !e.healthIssue);
            assert(!peak(0) && !peak(1)); // First callback happened before startup committed.
            RenderState *s = obj;
            assert(s->hardwareAudible == &hardwareGate && !s->testGain && s->inputCount == 1);
            assert(s->outputCount == 2 && s->leftFirstChannel == 0 && s->rightFirstChannel == 2);
            assert(([record[@"hardwarePair"] isEqual:@[uids[L], uids[R]]]));
            assert([record[@"alerts"] isEqual:uids[sign < 0 ? L : R]]);
            // The separate hardware-control suite tests the real volume writes.
            // Here we model its acknowledgement and verify PCM gain and routing.
            volume[L] = volume[R] = volume[BH];
            for (int block = 0; block < 2; ++block) {
                tick();
                for (int i = 0; i < N; ++i) {
                    BOOL delayed = !system && block == 0 && i < 441;
                    float l = delayed && sign < 0 ? 0 : .125f;
                    float r = delayed && sign > 0 ? 0 : -.0625f;
                    assert(output[0][2*i] == l && output[0][2*i+1] == (system ? 0 : l));
                    assert(output[1][2*i] == r && output[1][2*i+1] == (system ? 0 : r));
                }
            }
            atomic_store(&hardwareGate, false);
            tick();
            assert(!peak(0) && !peak(1));
            memset(input, 0, sizeof(input));
            atomic_store(&hardwareGate, true);
            tick();
            assert(!peak(0) && !peak(1)); // No stale delayed PCM after unmuting.
            [e stop];
            assert(!record && !e.recoveryIssue && rate == 48000 && media == PUBLIC);
            assert(alerts == (sign < 0 ? L : R));
        }
    }
    puts("PASS BT mode switch: hardware tap, unity PCM, single vs dual lanes, +/-441 frames, mute and alert restore.");
}
static void checkBluetoothAlerts(void) {
    for (int system = 0; system < 2; ++system) {
        for (int j = 0; j < 4; j++) {
            reset();
            const UInt32 cases[] = {L, R, PUBLIC, INTERNAL};
            bluetooth = YES;
            followMedia = YES;
            alerts = cases[j];
            // Keep the prior media default distinct from the pair on the
            // public-alert case, proving membership, not UID equality, routes it.
            if (alerts == PUBLIC) media = INTERNAL;
            UInt32 original = media;
            PairEngine *e = start(system);
            assert(!e.healthIssue && media == BH && alerts == (j == 3 ? INTERNAL : BH));
            [e stop];
            assert(!e.recoveryIssue && !record && media == original && alerts == cases[j]);
        }
        reset();
        bluetooth = YES;
        PairEngine *e = start(system);
        alerts = R;
        assert(e.healthIssue && alerts == R); // Preserve a new manual direct route.
        [e stop];
        assert(!e.recoveryIssue && !record && media == PUBLIC && alerts == R);
    }
    puts("PASS BT alerts: L, R, public pair and independent outputs, implicit OS follow and manual changes.");
}
static void checkBluetoothFailures(void) {
    for (int system = 0; system < 2; ++system) {
        for (int path = 0; path < 4; path++) {
            reset();
            bluetooth = YES;
            rate = 48000;
            mixedTransport = path == 0;
            callProfile = path == 1;
            denyTap = path == 2;
            denyAlert = path == 3;
            PairEngine *e = [PairEngine new];
            NSError *error = nil;
            BOOL started = system ? [e startSystemVolumeWithLeftUID:uids[L] rightUID:uids[R] error:&error]
                                  : [e startWithLeftUID:uids[L] rightUID:uids[R] error:&error];
            assert(!started && error && !e.running && !record && !hardwareStarts);
            assert(!e.recoveryIssue && media == PUBLIC && alerts == L && rate == 48000);
        }
    }
    reset();
    bluetooth = YES;
    media = alerts = INTERNAL;
    volume[INTERNAL] = .95;
    PairEngine *e = start(NO);
    [e stop];
    assert(!e.recoveryIssue && media == PUBLIC && alerts == PUBLIC && !record && volume[INTERNAL] == .95f);
    reset();
    bluetooth = YES;
    media = alerts = INTERNAL;
    reversed = YES;
    volume[INTERNAL] = .95;
    e = start(NO);
    [e stop];
    assert(e.recoveryIssue && media == BH && alerts == BH && record && volume[INTERNAL] == .95f);
    muted[INTERNAL] = 1;
    assert(![PairEngine retryInterruptedRouting] && media == INTERNAL && alerts == INTERNAL && !record);
    reset();
    bluetooth = YES;
    e = start(NO);
    volume[L] = .393f;
    volume[R] = .407f;
    [e stop];
    assert(e.recoveryIssue && record && media == BH && alerts == BH);
    volume[L] = volume[R] = volume[BH];
    assert(![PairEngine retryInterruptedRouting] && !record && media == PUBLIC && alerts == L);
    puts("PASS BT failures: no fallback loopback, no loud default, no unverified stereo recovery.");
}
static void routing(void) {
    @autoreleasepool {
        uids = @[
            @"", @"", @"", @"", @"", @"", @"", @"", @"", @"", @"", @"", @"BlackHole2ch_UID", @"L", @"R",
            @"com.jiayustudio.minitoo.midi.bt.public", @"BuiltIn", @"private"
        ];
        checkTone(NO, NO);
        checkTone(YES, NO);
        checkDirect();
        checkRecovery();
        checkCancellation();
        if (@available(macOS 14.2,*)) {
            checkTone(YES, YES);
            checkTone(NO, YES);
            checkBluetoothModes();
            checkBluetoothAlerts();
            checkBluetoothFailures();
            checkUnsafeHardware();
        }
        for (int sys = 0; sys < 2; sys++)
            for (int b = -2; b <= 2; b += 2) {
                reset();
                PairEngine *e = start(sys);
                e.channelBalanceDB = b;
                for (int i = 0; i < 2 * N; i++)
                    input[i] = .125f;
                tick();
                tick();
                assert(fabs(20 * log10(peak(1) / peak(2)) + b) < .0001);
                [e stop];
            }
        puts("PASS software balance: compensation -2, 0 and +2 dB.");
    }
}

typedef struct {
    UInt32 n;
    AudioBuffer b[3];
} Buffers;
static void unmute(void) {
    enum { F = 480, RATE = 48000 };
    for (int mode = 0; mode < 3; mode++) {
        RenderState s = {0};
        s.rate = RATE;
        s.inputCount = 1;
        s.inputs[0].channels = 2;
        s.inputChannel[1] = 1;
        s.outputCount = 3;
        s.outputs[0] = (Stream){2, 0, Silent};
        s.outputs[1] = (Stream){2, 2, Left};
        s.outputs[2] = (Stream){2, 4, Right};
        s.leftFirstChannel = 2;
        s.rightFirstChannel = 4;
        _Atomic(bool) audible = false;
        _Atomic(float) gain = 0.0;
        s.systemVolumeMode = (mode != 0);
        s.hardwareAudible = mode == 2 ? &audible : NULL;
        s.testGain = mode != 2 ? &gain : NULL;
        float src[F][2] = {0}, results[3][F][2], ringL[F] = {0}, ringR[F] = {0}, pulse[3600];
        s.capacity = F;
        s.ringL = ringL;
        s.ringR = ringR;
        s.beatFrames = 21600;
        s.pulseFrames = 3600;
        s.pulse = pulse;
        for (UInt32 f = 0; f < s.pulseFrames; f++) {
            double t = (double)f / RATE;
            double env = fmin(1, fmin(t * 180, (s.pulseFrames - f - 1) * 80 / s.rate));
            s.pulse[f] = (float)(.063 * env * sin(2 * M_PI * 660 * t));
        }
        Buffers in = {1, {{2, sizeof(src), src}}}, out = {3,
                                                          {{2, sizeof(results[0]), results[0]},
                                                           {2, sizeof(results[1]), results[1]},
                                                           {2, sizeof(results[2]), results[2]}}};
        initializeBalance(&s, 0);
        atomic_store(&s.requestedTest, 1);
        float peaks[2] = {0};
        for (int i = 0; i < 140; i++) {
            int idx = i >= 30;
            if (i == 30) {
                atomic_store(&gain, .5f);
                atomic_store(&audible, true);
            }
            render(0, NULL, (AudioBufferList *)&in, NULL, (AudioBufferList *)&out, NULL, &s);
            assert(!atomic_load(&s.invalidBuffers));
            for (int f = 0; f < F; f++)
                peaks[idx] = fmaxf(peaks[idx], fabsf(results[1][f][0]));
        }
        assert(!peaks[0] && !peaks[1]);
        printf("%s: zero program, one test request at t=0. muted first 300ms: peak %.4f; following unmute "
               "300-1400ms: peak %.4f\n",
               mode == 0 ? "compat" : (mode == 1 ? "USB system volume" : "BT system volume"), peaks[0],
               peaks[1]);
    }
}

static void splitAndGain(void) {
    @autoreleasepool {
        reset();
        bluetooth = YES;
        _Atomic(bool) gate = true;
        RenderState s = {.hardwareAudible = &gate, .systemVolumeMode = YES};
        assert(configureRender(&s, PRIVATE, BH, L, R));
        float left[N] = {0}, right[N] = {0};
        s.capacity = N;
        s.ringL = left;
        s.ringR = right;
        fp = render;
        obj = &s;
        for (int b = -2; b <= 2; b += 2) {
            initializeBalance(&s, b);
            for (int i = 0; i < 2 * N; i++)
                input[i] = 0.125f;
            tick();
            assert(!atomic_load(&s.invalidBuffers));
            double diff = 20 * log10(peak(0) / peak(1));
            assert(fabs(diff + b) < .0001);
            printf("BT signal, hardware gate open, compensation=%+d dB PCM L=%.6f R=%.6f delta=%+.3f dB\n", b,
                   peak(0), peak(1), diff);
        }
        initializeBalance(&s, 0);
        for (int i = 0; i < N; i++) {
            input[2 * i] = .125f;
            input[2 * i + 1] = -.0625f;
        }
        tick();
        for (int i = 0; i < N; i++) {
            assert(output[0][2 * i] == .125f && output[1][2 * i] == -.0625f);
            assert(!output[0][2 * i + 1] && !output[1][2 * i + 1]);
        }
        printf("BT output 1,2,3,4 = %.4f, %.4f, %.4f, %.4f\n", output[0][0], output[0][1], output[1][0],
               output[1][1]);
        atomic_store(&gate, false);
        tick();
        assert(peak(0) == 0 && peak(1) == 0);
        printf("BT gate closed under nonzero input, peak L/R=%.3f/%.3f\n", peak(0), peak(1));
    }
}
int main(void) {
    assert(getenv("MINITOO_AUDIT_DIR"));
    routing();
    splitAndGain();
    unmute();
    return 0;
}
