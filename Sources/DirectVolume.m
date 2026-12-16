#import "DirectVolume.h"
#import "MIDIPair.h"
#import "PairHardwareVolume.h"
#import <AudioToolbox/AudioHardwareService.h>

// A public aggregate has no writable master fader. Pin a transaction to two
// physical device IDs AND their UIDs. No routing, tap or virtual device writes.
@interface MiniTooDirectRoute : NSObject {
@public
    AudioDeviceID aggregate, speakers[2];
    NSString *uid;
    NSArray<NSString *> *members;
}
@end
@implementation MiniTooDirectRoute
@end

typedef struct { Float32 volume; UInt32 mute; } DirectState;
enum { DirectMain = kAudioHardwareServiceDeviceProperty_VirtualMainVolume };

static AudioObjectPropertyAddress address(UInt32 selector) {
    UInt32 scope = selector == DirectMain || selector == kAudioDevicePropertyMute
        ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal;
    return (AudioObjectPropertyAddress){selector, scope, kAudioObjectPropertyElementMain};
}
static BOOL readProperty(AudioDeviceID dev, UInt32 selector, void *result, UInt32 bytes) {
    AudioObjectPropertyAddress a = address(selector);
    UInt32 size = bytes;
    return dev && AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, result) == noErr && size == bytes;
}
static UInt32 number(AudioDeviceID dev, UInt32 selector) {
    UInt32 value = 0;
    return readProperty(dev, selector, &value, sizeof(value)) ? value : 0;
}
static id object(AudioDeviceID dev, UInt32 selector) {
    CFTypeRef value = NULL;
    return readProperty(dev, selector, &value, sizeof(value)) ? CFBridgingRelease(value) : nil;
}
static BOOL selected(AudioDeviceID dev) {
    return dev && dev == number(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice);
}
static BOOL stillCurrent(MiniTooDirectRoute *r) {
    AudioDeviceID ids[2] = {0, 0};
    if (!selected(r->aggregate) || ![object(r->aggregate, kAudioDevicePropertyDeviceUID) isEqual:r->uid] ||
        !number(r->aggregate, kAudioDevicePropertyDeviceIsAlive) ||
        !readProperty(r->aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList, ids, sizeof(ids)))
        return NO;
    for (int i = 0; i < 2; ++i) {
        if (ids[i] != r->speakers[i] || !number(ids[i], kAudioDevicePropertyDeviceIsAlive) ||
            ![object(ids[i], kAudioDevicePropertyDeviceUID) isEqual:r->members[i]]) return NO;
        UInt32 t = number(ids[i], kAudioDevicePropertyTransportType);
        if (t != kAudioDeviceTransportTypeBluetooth && t != kAudioDeviceTransportTypeBluetoothLE) return NO;
    }
    return selected(r->aggregate);
}
static BOOL writable(AudioDeviceID dev, UInt32 selector) {
    AudioObjectPropertyAddress a = address(selector);
    Boolean yes = false;
    return AudioObjectHasProperty(dev, &a) && !AudioObjectIsPropertySettable(dev, &a, &yes) && yes;
}
static MiniTooDirectRoute *routeFor(AudioDeviceID dev) {
    if (!selected(dev) || number(dev, kAudioDevicePropertyTransportType) != kAudioDeviceTransportTypeAggregate)
        return nil;
    NSString *uid = object(dev, kAudioDevicePropertyDeviceUID);
    if (![uid hasPrefix:@"com.jiayustudio.minitoo.midi.bt."] ||
        ![object(dev, kAudioObjectPropertyName) isEqual:@"MiniToo 双箱立体声 蓝牙"]) return nil;
    NSArray *members = object(dev, kAudioAggregateDevicePropertyFullSubDeviceList);
    if (![members isKindOfClass:NSArray.class] || members.count != 2 ||
        ![members[0] isKindOfClass:NSString.class] || ![members[1] isKindOfClass:NSString.class] ||
        [members[0] isEqual:members[1]]) return nil;
    MiniTooDirectRoute *r = [MiniTooDirectRoute new];
    r->aggregate = dev;
    r->uid = uid;
    r->members = [members copy];
    if (!readProperty(dev, kAudioAggregateDevicePropertyActiveSubDeviceList, r->speakers, sizeof(r->speakers)) ||
        !r->speakers[0] || !r->speakers[1] || r->speakers[0] == r->speakers[1] || !stillCurrent(r)) return nil;
    // A user can legitimately swap 1/3 to 3/1 in Audio MIDI Setup. Validate
    // the existing route in either orientation, without creating or repairing it.
    if ([MIDIPair existingLeft:members[0] right:members[1] wired:NO] != dev &&
        [MIDIPair existingLeft:members[1] right:members[0] wired:NO] != dev) return nil;
    for (int i = 0; i < 2; ++i)
        if (!writable(r->speakers[i], DirectMain) || !writable(r->speakers[i], kAudioDevicePropertyMute)) return nil;
    return r;
}
static BOOL readPair(MiniTooDirectRoute *r, DirectState s[2]) {
    if (!stillCurrent(r)) return NO;
    for (int i = 0; i < 2; ++i) {
        if (!readProperty(r->speakers[i], DirectMain, &s[i].volume, sizeof(Float32)) ||
            !isfinite(s[i].volume) || s[i].volume < 0 || s[i].volume > 1 ||
            !readProperty(r->speakers[i], kAudioDevicePropertyMute, &s[i].mute, sizeof(UInt32)) ||
            s[i].mute > 1) return NO;
    }
    return YES;
}
static BOOL writeSpeaker(MiniTooDirectRoute *r, int side, UInt32 selector, const void *value) {
    if (!stillCurrent(r)) return NO;
    AudioObjectPropertyAddress a = address(selector);
    return AudioObjectSetPropertyData(r->speakers[side], &a, 0, NULL, sizeof(UInt32), value) == noErr;
}
static BOOL silent(DirectState s) { return s.mute || s.volume == 0; }
typedef enum { BothQuiet, BothMuted, AtLevel } Confirmation;

// Called on the key/slider worker. Synchronous devices take the fast path;
// delayed AVRCP updates are polled without any deferred retries or writes.
static BOOL confirm(MiniTooDirectRoute *r, Confirmation goal, DirectState target) {
    for (int attempt = 0; attempt <= 18; ++attempt) {
        DirectState s[2];
        if (!readPair(r, s)) return NO;
        if (goal == BothQuiet && silent(s[0]) && silent(s[1])) return YES;
        if (goal == BothMuted && s[0].mute && s[1].mute) return YES;
        if (goal == AtLevel && s[0].mute == target.mute && s[1].mute == target.mute &&
            MiniTooLevelsAligned(target.volume, s[0].volume, s[1].volume)) return YES;
        if (attempt < 18) [NSThread sleepForTimeInterval:.025];
    }
    return NO;
}
static BOOL silencePair(MiniTooDirectRoute *r) {
    // Try each side independently. A rejected mute must not skip its peer,
    // and a refused volume write must not prevent a working mute.
    UInt32 mute = 1;
    Float32 zero = 0;
    for (int i = 0; i < 2; ++i) writeSpeaker(r, i, kAudioDevicePropertyMute, &mute);
    for (int i = 0; i < 2; ++i) writeSpeaker(r, i, DirectMain, &zero);
    return confirm(r, BothQuiet, (DirectState){0});
}
static BOOL applyPair(MiniTooDirectRoute *r, DirectState before[2], DirectState target) {
    if (target.volume == 0) return silencePair(r);
    // Never release an existing mute onto an unconfirmed level. Nonzero
    // adjustments during normal playback leave both speakers running.
    UInt32 hold = target.mute || silent(before[0]) || silent(before[1]);
    if (hold) {
        for (int i = 0; i < 2; ++i)
            if (!before[i].mute && !writeSpeaker(r, i, kAudioDevicePropertyMute, &hold)) return NO;
        if (!confirm(r, BothMuted, target)) return NO;
    }
    for (int i = 0; i < 2; ++i)
        if (!writeSpeaker(r, i, DirectMain, &target.volume)) return NO;
    if (!confirm(r, AtLevel, (DirectState){target.volume, hold})) return NO;
    if (hold && !target.mute) {
        for (int i = 0; i < 2; ++i)
            if (!writeSpeaker(r, i, kAudioDevicePropertyMute, &target.mute)) return NO;
        return confirm(r, AtLevel, target);
    }
    return YES;
}
static BOOL directError(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"MiniToo.DirectVolume" code:1
                                       userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
@implementation DirectVolume
+ (NSNumber *)levelForDevice:(AudioDeviceID)device muted:(BOOL *)muted {
    MiniTooDirectRoute *r = routeFor(device);
    DirectState s[2];
    if (!r || !readPair(r, s)) return nil;
    if (muted) *muted = silent(s[0]) || silent(s[1]);
    return @(fminf(s[0].volume, s[1].volume));
}
+ (BOOL)setLevel:(float)level muted:(BOOL)muted device:(AudioDeviceID)device error:(NSError **)error {
    if (!isfinite(level) || level < 0 || level > 1) return directError(error, @"音量值无效。");
    @synchronized (self) {
        MiniTooDirectRoute *r = routeFor(device);
        DirectState before[2];
        if (!r || !readPair(r, before)) return directError(error, @"请检查当前蓝牙双箱聚合与两只音箱的连接。");
        if (applyPair(r, before, (DirectState){level, muted ? 1u : 0u})) return YES;
        if (!stillCurrent(r)) return directError(error, @"音频输出已变化，已停止调节。");
        BOOL quiet = level > 0 && silencePair(r);
        return directError(error, quiet ? @"双箱音量未同步，两箱已静音。"
                                        : @"无法确认两箱静音，请检查机身音量。");
    }
}
@end
