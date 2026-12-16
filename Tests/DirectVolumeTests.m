// Offline transaction tests. Compile this file alone against Foundation.
#ifdef NDEBUG
#error Direct volume checks require assertions
#endif
#import <AudioToolbox/AudioHardwareService.h>
#import <assert.h>
#import <math.h>
#import "../Sources/DirectVolume.h"
#import "../Sources/MIDIPair.h"

enum { DPair=7, DLeft=8, DRight=9, DOther=10 };
static NSString *const pairUID = @"com.jiayustudio.minitoo.midi.bt.current";
static NSString *const identities[] = {@"L", @"R"};
static struct {
    AudioDeviceID selected, rejectVolume, rejectMute, ignoreVolume, readOnly;
    BOOL badUID, badName, oneMember, otherProfile, reversed, badMap, dead, denied;
    BOOL rerouteOnWrite, replaceOnWrite, replaced, stale, earlyUnmute;
    float volume[2], pending[2];
    UInt32 mute[2], delayed[2], delay;
    int writes, volumeWrites[2], wrongTarget;
} fake;

static void resetPair(void) {
    memset(&fake, 0, sizeof(fake));
    fake.selected = DPair;
    fake.volume[0] = .109375f;
    fake.volume[1] = .45f;
}
@interface TestPair : NSObject
+ (AudioDeviceID)existingLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired;
@end
@implementation TestPair
+ (AudioDeviceID)existingLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired {
    assert(!wired);
    return !fake.badMap && [left isEqual:identities[fake.reversed]] &&
        [right isEqual:identities[!fake.reversed]] ? DPair : 0;
}
@end
static OSStatus testGet(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qs,
                        const void *q, UInt32 *size, void *out) {
    assert(d == kAudioObjectSystemObject || d == DPair || d == DLeft || d == DRight);
    UInt32 n = d - DLeft, v = 0;
    id ref = nil;
    switch (a->mSelector) {
        case kAudioHardwarePropertyDefaultOutputDevice:
            assert(d == kAudioObjectSystemObject);
            v = fake.selected;
            break;
        case kAudioDevicePropertyTransportType:
            v = d == DPair ? kAudioDeviceTransportTypeAggregate :
                (fake.otherProfile && d == DRight ? kAudioDeviceTransportTypeUSB : kAudioDeviceTransportTypeBluetooth);
            break;
        case kAudioObjectPropertyName:
            ref = fake.badName ? @"Other" : @"MiniToo 双箱立体声 蓝牙";
            break;
        case kAudioDevicePropertyDeviceUID:
            ref = d == DPair ? (fake.badUID ? @"com.jiayustudio.minitoo.midi.usb.current" : pairUID)
                             : (fake.replaced && d == DRight ? @"other" : identities[n]);
            break;
        case kAudioDevicePropertyDeviceIsAlive: v = !(fake.dead && d == DLeft); break;
        case kAudioAggregateDevicePropertyFullSubDeviceList: ref = @[@"L", @"R"]; break;
        case kAudioAggregateDevicePropertyActiveSubDeviceList: {
            UInt32 ids[] = {DLeft, fake.stale ? DLeft : DRight};
            assert(*size == sizeof(ids));
            *size = fake.oneMember ? sizeof(UInt32) : sizeof(ids);
            memcpy(out, ids, *size);
            return noErr;
        }
        case kAudioHardwareServiceDeviceProperty_VirtualMainVolume:
            assert(n < 2 && a->mScope == kAudioObjectPropertyScopeOutput);
            if (fake.denied) return -1;
            if (fake.delayed[n] && !--fake.delayed[n]) fake.volume[n] = fake.pending[n];
            *(Float32 *)out = fake.volume[n];
            return noErr;
        case kAudioDevicePropertyMute:
            assert(n < 2 && a->mScope == kAudioObjectPropertyScopeOutput);
            v = fake.mute[n];
            break;
        default: assert(0 && "unexpected read");
    }
    if (ref) {
        assert(*size == sizeof(CFTypeRef));
        *(CFTypeRef *)out = CFBridgingRetain(ref);
    } else {
        assert(*size == sizeof(v));
        *(UInt32 *)out = v;
    }
    return noErr;
}
static OSStatus testPut(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qs,
                        const void *q, UInt32 size, const void *value) {
    if ((d != DLeft && d != DRight) || fake.selected != DPair || fake.replaced) fake.wrongTarget++;
    assert(!fake.wrongTarget && a->mScope == kAudioObjectPropertyScopeOutput && size == 4);
    UInt32 n = d - DLeft;
    fake.writes++;
    if (fake.rerouteOnWrite) fake.selected = DOther;
    if (fake.replaceOnWrite) fake.replaced = YES;
    if (a->mSelector == kAudioDevicePropertyMute) {
        if (fake.rejectMute == d) return -1;
        if (!*(const UInt32 *)value && (fake.delayed[0] || fake.delayed[1])) fake.earlyUnmute = YES;
        fake.mute[n] = *(const UInt32 *)value;
        return noErr;
    }
    assert(a->mSelector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume);
    fake.volumeWrites[n]++;
    if (fake.rejectVolume == d) return -1;
    if (fake.ignoreVolume == d) return noErr;
    float next = roundf(*(const Float32 *)value * 127) / 127.f;
    fake.delayed[n] = fake.delay;
    if (fake.delay) fake.pending[n] = next;
    else fake.volume[n] = next;
    return noErr;
}
#define AudioObjectGetPropertyData testGet
#define AudioObjectSetPropertyData testPut
#define AudioObjectHasProperty(d, a) ((a)->mScope == kAudioObjectPropertyScopeOutput)
#define AudioObjectIsPropertySettable(d, a, yes) ((*(yes) = (d) != fake.readOnly), noErr)
#define MIDIPair TestPair
#import "../Sources/DirectVolume.m"

static BOOL set(float value, BOOL muted) {
    NSError *error = nil;
    BOOL ok = [DirectVolume setLevel:value muted:muted device:DPair error:&error];
    assert(ok == (error == nil));
    return ok;
}
static void guards(void) {
    for (int i=0; i<11; i++) {
        resetPair();
        if (i == 0) fake.selected = DOther;
        if (i == 1) fake.badUID = YES;
        if (i == 2) fake.badName = YES;
        if (i == 3) fake.oneMember = YES;
        if (i == 4) fake.otherProfile = YES;
        if (i == 5) fake.badMap = YES;
        if (i == 6) fake.dead = YES;
        if (i == 7) fake.stale = YES;
        if (i == 8) fake.replaced = YES;
        if (i == 9) fake.denied = YES;
        if (i == 10) fake.readOnly = DRight;
        BOOL muted;
        assert(![DirectVolume levelForDevice:DPair muted:&muted]);
        assert(!set(.4, NO) && !fake.writes);
    }
    resetPair();
    assert(!set(NAN,NO) && !set(-.5,NO) && !set(1.2,NO) && !fake.writes);
    fake.rerouteOnWrite = YES;
    assert(!set(.5,NO) && fake.writes == 1 && !fake.wrongTarget);
    resetPair();
    fake.replaceOnWrite = YES;
    assert(!set(.5,NO) && fake.writes == 1 && !fake.wrongTarget);
    puts("PASS direct: non-owner, stale, incomplete, USB, non-default, invalid inputs and mid-write route changes.");
}
static void normalVolume(void) {
    resetPair();
    fake.reversed = YES;
    BOOL muted = YES;
    NSNumber *initial = [DirectVolume levelForDevice:DPair muted:&muted];
    assert(initial.floatValue == .109375f && !muted && !fake.writes);
    assert(set(.9375f,NO) && fake.volumeWrites[0] == 1 && fake.volumeWrites[1] == 1);
    assert(MiniTooLevelsAligned(.9375f, fake.volume[0], fake.volume[1]));
    assert(set(.9375f, YES) && fake.mute[0] && fake.mute[1]);
    fake.delay = 3;
    assert(set(.45f, NO) && !fake.mute[0] && !fake.mute[1] && !fake.earlyUnmute);
    assert(MiniTooLevelsAligned(.45f, fake.volume[0], fake.volume[1]));
    assert(set(0, NO) && fake.mute[0] && fake.mute[1]);
    NSNumber *quiet = [DirectVolume levelForDevice:DPair muted:&muted];
    assert(quiet && muted);
    fake.delay = 0;
    for (int i=1;i<=18;i++) assert(set(i/20.f,NO));
    assert(MiniTooLevelsAligned(.9f, fake.volume[0], fake.volume[1]));
    int writes = fake.writes;
    [NSThread sleepForTimeInterval:.1];
    assert(writes == fake.writes && !fake.mute[0] && !fake.mute[1]);
    puts("PASS direct: both physical faders, reversed stereo, delayed readback before unmute, zero and rapid drag.");
}
static void refusal(void) {
    for (int side = DLeft; side <= DRight; side++) {
        resetPair();
        fake.rejectVolume = side;
        assert(!set(.95, NO) && fake.mute[0] && fake.mute[1]);
        resetPair();
        fake.rejectMute = side;
        assert(!set(.45, YES) && !fake.volume[0] && !fake.volume[1]);
        resetPair();
        fake.rejectMute = side;
        assert(set(0, NO) && !fake.volume[0] && !fake.volume[1]);
    }
    resetPair();
    fake.ignoreVolume = DRight;
    assert(!set(.95, NO) && fake.mute[0] && fake.mute[1]);
    resetPair();
    fake.rejectMute = fake.rejectVolume = DRight;
    assert(!set(.95, NO) && fake.mute[0] && !fake.volume[0] && fake.volume[1] == .45f);
    puts("PASS direct: failed/ignored gain or mute, independent safety attempts, no stale success.");
}
int main(void) {
    @autoreleasepool { guards(); normalVolume(); refusal(); }
    return 0;
}
