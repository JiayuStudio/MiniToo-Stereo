// Compile this file alone with Foundation. Every HAL read and write is simulated.
#ifdef NDEBUG
#error PairLatencyTests requires assertions
#endif
#import "../Sources/PairLatency.h"
#import <assert.h>
#import <math.h>

enum { Agg = 30, First, Second, SubFirst, SubSecond, Replacement, Stream };
static NSString *const identities[] = {@"A", @"B"};
static struct {
    AudioObjectID selected, readOnly, reject, ignore;
    BOOL privatePair, usb, wrongName, dead, mismatched, wrongOwner, staleControl;
    BOOL reversed, badStereo, wrongOrder, wrongRate, missingDrift, invalidExtra;
    BOOL switchDefault, replaceOnWrite, changeExternal;
    Float64 extra[2], pending[2];
    unsigned deferred[2], delay, count;
    AudioObjectID writes[12];
} hal;

static void reset(void) {
    memset(&hal, 0, sizeof(hal));
    hal.selected = Agg;
    hal.extra[0] = 12.5;
    hal.extra[1] = -2;
}
static OSStatus fakeSize(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qs,
                         const void *q, UInt32 *size) {
    if (a->mSelector == kAudioObjectPropertyOwnedObjects) {
        assert(d == Agg);
        *size = sizeof(AudioObjectID) * 3;
    } else {
        assert(a->mSelector == kAudioDevicePropertyStreamConfiguration);
        *size = sizeof(AudioBufferList);
    }
    return noErr;
}

static OSStatus fakeGet(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qs,
                        const void *q, UInt32 *size, void *out) {
    id ref = nil;
    UInt32 value = 0;
    BOOL output = a->mScope == kAudioObjectPropertyScopeOutput;
    NSUInteger n = d == First || d == SubFirst ? 0 : 1;
    switch (a->mSelector) {
        case kAudioHardwarePropertyDefaultOutputDevice:
            assert(d == kAudioObjectSystemObject); value = hal.selected; break;
        case kAudioObjectPropertyClass:
            value = d == Agg ? kAudioAggregateDeviceClassID : d == Stream ? kAudioStreamClassID : kAudioSubDeviceClassID;
            break;
        case kAudioDevicePropertyTransportType:
            value = d == Agg ? kAudioDeviceTransportTypeAggregate :
                    hal.usb && d == First ? kAudioDeviceTransportTypeUSB : kAudioDeviceTransportTypeBluetooth;
            break;
        case kAudioDevicePropertyDeviceIsAlive: value = !(hal.dead && d == Second); break;
        case kAudioDevicePropertyStreamConfiguration: {
            assert(output && *size == sizeof(AudioBufferList));
            AudioBufferList *list = out;
            list->mNumberBuffers = 1;
            list->mBuffers[0].mNumberChannels = d == Agg ? 4 : 2;
            return noErr;
        }
        case kAudioObjectPropertyName:
            ref = d == Agg ? @"MiniToo 双箱立体声 蓝牙" : (hal.wrongName ? @"Other" : @"STEPX Mini Too Audio");
            break;
        case kAudioDevicePropertyDeviceUID:
            ref = d == Agg ? @"com.jiayustudio.minitoo.midi.bt.current" :
                  hal.mismatched && d == Second ? @"other" : identities[n];
            break;
        case kAudioDevicePropertyNominalSampleRate:
            assert(!output && *size == sizeof(Float64));
            *(Float64 *)out = hal.wrongRate && d == Second ? 48000 : 44100;
            return noErr;
        case kAudioAggregateDevicePropertyFullSubDeviceList: ref = @[@"A", @"B"]; break;
        case kAudioAggregateDevicePropertyComposition:
            ref = @{@kAudioAggregateDeviceIsPrivateKey:@(hal.privatePair), @kAudioAggregateDeviceSubDeviceListKey:
                    @[@{@kAudioSubDeviceUIDKey:@"A"}, @{@kAudioSubDeviceUIDKey:@"B"}]};
            break;
        case kAudioAggregateDevicePropertyMainSubDevice: ref = @"A"; break;
        case kAudioAggregateDevicePropertyActiveSubDeviceList: {
            AudioDeviceID ids[] = {hal.wrongOrder ? Second : First, hal.wrongOrder ? First : Second};
            assert(!output && *size == sizeof(ids));
            memcpy(out, ids, sizeof(ids));
            return noErr;
        }
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            UInt32 channels[] = {hal.reversed ? 3 : 1, hal.badStereo ? 2 : (hal.reversed ? 1 : 3)};
            assert(output && *size == sizeof(channels));
            memcpy(out, channels, sizeof(channels));
            return noErr;
        }
        case kAudioDevicePropertyLatency:
            assert(output && (d == First || d == Second)); value = 16000 + (UInt32)n; break;
        case kAudioObjectPropertyOwnedObjects: {
            AudioObjectID objects[] = {Stream, hal.staleControl ? Replacement : SubSecond, SubFirst};
            assert(!output && *size == sizeof(objects));
            memcpy(out, objects, sizeof(objects));
            return noErr;
        }
        case kAudioObjectPropertyOwner: value = hal.wrongOwner ? 0 : Agg; break;
        case kAudioSubDevicePropertyDriftCompensation: value = n && !hal.missingDrift; break;
        case kAudioSubDevicePropertyExtraLatency:
            assert(output && *size == sizeof(Float64) && d >= SubFirst && d <= Replacement);
            if (hal.deferred[n] && --hal.deferred[n] == 0) hal.extra[n] = hal.pending[n];
            *(Float64 *)out = hal.invalidExtra ? NAN : hal.extra[n];
            return noErr;
        default: assert(0 && "unexpected HAL selector");
    }
    if (ref) {
        assert(*size == sizeof(CFTypeRef));
        *(CFTypeRef *)out = CFBridgingRetain(ref);
    } else {
        assert(*size == sizeof(UInt32));
        *(UInt32 *)out = value;
    }
    return noErr;
}

static OSStatus fakePut(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qs,
                        const void *q, UInt32 size, const void *value) {
    assert(hal.selected == Agg && !hal.staleControl && (d == SubFirst || d == SubSecond));
    assert(a->mSelector == kAudioSubDevicePropertyExtraLatency &&
           a->mScope == kAudioObjectPropertyScopeOutput && a->mElement == kAudioObjectPropertyElementMain);
    assert(size == sizeof(Float64) && hal.count < 12 && isfinite(*(const Float64 *)value));
    hal.writes[hal.count++] = d;
    if (d == hal.reject) return -1;
    if (d == hal.ignore) return noErr;
    NSUInteger n = d - SubFirst;
    hal.pending[n] = *(const Float64 *)value;
    hal.deferred[n] = hal.delay;
    if (!hal.delay) hal.extra[n] = hal.pending[n];
    if (hal.switchDefault) hal.selected = 0;
    if (hal.replaceOnWrite) hal.staleControl = YES;
    if (hal.changeExternal) hal.extra[n] = 777;
    return noErr;
}

#define AudioObjectGetPropertyDataSize fakeSize
#define AudioObjectGetPropertyData fakeGet
#define AudioObjectSetPropertyData fakePut
#define AudioObjectHasProperty(d,a) ((a)->mScope == kAudioObjectPropertyScopeOutput)
#define AudioObjectIsPropertySettable(d,a,yes) ((*(yes) = (d) != hal.readOnly),noErr)
#import "../Sources/PairLatency.m"

static PairLatency *snapshot(void) {
    return [PairLatency currentLeftUID:nil rightUID:nil error:NULL];
}

static void guardTests(void) {
    for (unsigned i = 0; i < 12; i++) {
        reset();
        if (i == 0) hal.selected = 0;
        if (i == 1) hal.usb = YES;
        if (i == 2) hal.dead = YES;
        if (i == 3) hal.privatePair = YES;
        if (i == 4) hal.wrongName = YES;
        if (i == 5) hal.mismatched = YES;
        if (i == 6) hal.wrongOrder = YES;
        if (i == 7) hal.wrongOwner = YES;
        if (i == 8) hal.badStereo = YES;
        if (i == 9) hal.wrongRate = YES;
        if (i == 10) hal.missingDrift = YES;
        if (i == 11) hal.invalidExtra = YES;
        assert(!snapshot() && !hal.count);
    }
    reset();
    PairLatency *s = snapshot();
    assert(s && ![PairLatency currentLeftUID:@"B" rightUID:@"A" error:NULL]);
    assert(![s applyLeftFrames:@(NAN) rightFrames:nil error:NULL]);
    assert(![s applyLeftFrames:nil rightFrames:@(INFINITY) error:NULL]);
    hal.extra[0] = 0;
    assert(![s applyLeftFrames:nil rightFrames:@1 error:NULL]);
    reset();
    hal.staleControl = YES;
    assert(![s applyLeftFrames:@0 rightFrames:@1 error:NULL] && !hal.count);
    reset();
    hal.reversed = YES;
    assert(![s applyLeftFrames:@0 rightFrames:@1 error:NULL] && !hal.count);
}

static void positiveTests(void) {
    reset();
    hal.delay = 2;
    PairLatency *s = snapshot();
    assert(s && s.leftDevice == First && s.rightDevice == Second && s.sampleRate == 44100);
    assert(s.leftExtraFrames == 12.5 && s.rightExtraFrames == -2 && s.leftWritable && s.rightWritable);
    assert(s.leftLatencyFrames == 16000 && s.rightLatencyFrames == 16001);
    assert([s applyLeftFrames:nil rightFrames:nil error:NULL] && !hal.count);
    PairLatency *t = [s applyLeftFrames:@441.5 rightFrames:@(-20) error:NULL];
    assert(t && t.leftExtraFrames == 441.5 && t.rightExtraFrames == -20 && hal.count == 2);
    assert(![s applyLeftFrames:@0 rightFrames:@0 error:NULL] && hal.count == 2);
    PairLatency *u = [t applyLeftFrames:@(s.leftExtraFrames) rightFrames:@(s.rightExtraFrames) error:NULL];
    assert(u && u.leftExtraFrames == 12.5 && u.rightExtraFrames == -2 && hal.count == 4);
    reset();
    hal.reversed = YES;
    hal.readOnly = SubFirst;
    s = [PairLatency currentLeftUID:@"B" rightUID:@"A" error:NULL];
    assert(s && s.leftDevice == Second && s.leftLatencyFrames == 16001 && s.leftWritable && !s.rightWritable);
    assert(![s applyLeftFrames:@10 rightFrames:@11 error:NULL] && !hal.count);
    t = [s applyLeftFrames:@9 rightFrames:nil error:NULL];
    assert(t && t.leftExtraFrames == 9 && t.rightExtraFrames == 12.5 && hal.count == 1 && hal.writes[0] == SubSecond);
}

static void rollbackTests(void) {
    for (unsigned i = 0; i < 5; i++) {
        reset();
        PairLatency *s = snapshot();
        if (i == 0) hal.reject = SubSecond;
        if (i == 1) hal.ignore = SubSecond;
        if (i == 2) hal.replaceOnWrite = YES;
        if (i == 3) hal.switchDefault = YES;
        if (i == 4) hal.changeExternal = YES;
        NSError *error = nil;
        assert(![s applyLeftFrames:@400 rightFrames:@80 error:&error]);
        if (i < 2) {
            assert(error.code == 4 && hal.count == 3 && hal.writes[2] == SubFirst);
            assert(hal.extra[0] == 12.5 && hal.extra[1] == -2);
        } else {
            assert(error.code == 5 && hal.count == 1 && hal.extra[1] == -2);
            if (i == 4) assert(hal.extra[0] == 777);
        }
    }
}

int main(void) {
    @autoreleasepool {
        guardTests();
        positiveTests();
        rollbackTests();
        puts("PASS PairLatency: default, UID/order, physical and owned IDs, 3/1, Float64 OUT, delayed readback, rollback, external changes.");
    }
    return 0;
}
