#import "PairHardwareVolume.h"
#import <AudioToolbox/AudioHardwareService.h>
#import <math.h>

typedef struct {
    Float32 volume;
    UInt32 mute;
} VolumeState;

enum { Master, Left, Right, EndpointCount };
static const Float32 scalarEpsilon = 0.0001f;
static AudioObjectPropertyAddress outputProperty(UInt32 selector, UInt32 element) {
    return (AudioObjectPropertyAddress){selector, kAudioObjectPropertyScopeOutput, element};
}
static AudioObjectPropertyAddress mainVolume(void) {
    return outputProperty(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, 0);
}
static AudioObjectPropertyAddress mainMute(void) { return outputProperty(kAudioDevicePropertyMute, 0); }

static BOOL getProperty(AudioObjectID d, AudioObjectPropertyAddress a, void *value, UInt32 size) {
    UInt32 actual = size;
    return AudioObjectGetPropertyData(d, &a, 0, NULL, &actual, value) == noErr && actual == size;
}
static id getUID(AudioObjectID d) {
    CFStringRef uid = NULL;
    AudioObjectPropertyAddress a = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, 0};
    return getProperty(d, a, &uid, sizeof(uid)) ? CFBridgingRelease(uid) : nil;
}
static UInt32 transport(AudioObjectID d) {
    UInt32 type = 0;
    AudioObjectPropertyAddress a = {kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, 0};
    getProperty(d, a, &type, sizeof(type));
    return type;
}
static BOOL writable(AudioObjectID d, AudioObjectPropertyAddress a) {
    Boolean yes = false;
    return AudioObjectHasProperty(d, &a) && !AudioObjectIsPropertySettable(d, &a, &yes) && yes;
}
static BOOL readState(AudioObjectID d, VolumeState *state) {
    return getProperty(d, mainVolume(), &state->volume, sizeof(state->volume)) && isfinite(state->volume) &&
           state->volume >= 0 && state->volume <= 1 &&
           getProperty(d, mainMute(), &state->mute, sizeof(state->mute)) && state->mute <= 1;
}
static BOOL setProperty(AudioObjectID d, AudioObjectPropertyAddress a, const void *value) {
    return AudioObjectSetPropertyData(d, &a, 0, NULL, 4, value) == noErr;
}
static BOOL equalState(VolumeState a, VolumeState b, Float32 tolerance) {
    // Zero is a hard mute boundary. A nonzero device step must not qualify as zero.
    return a.mute == b.mute && (a.volume == 0) == (b.volume == 0) && fabsf(a.volume - b.volume) <= tolerance;
}
static VolumeState conservativeStart(const VolumeState *s) {
    // A confirmed hardware step can be just below the Mac value. Repeatedly
    // selecting the lowest of the three would move the user's slider on restart.
    Float32 level = MiniTooLevelsAligned(s[Master].volume, s[Left].volume, s[Right].volume)
        ? s[Master].volume : fminf(s[Master].volume, fminf(s[Left].volume, s[Right].volume));
    return (VolumeState){level,
                         (s[Master].mute || s[Left].mute || s[Right].mute) ? 1u : 0u};
}
static BOOL writeState(AudioObjectID id, VolumeState before, VolumeState target) {
    if (target.mute && !before.mute && !setProperty(id, mainMute(), &target.mute))
        return NO;
    if (fabsf(before.volume - target.volume) > scalarEpsilon || (before.volume == 0) != (target.volume == 0)) {
        if (!setProperty(id, mainVolume(), &target.volume))
            return NO;
    }
    if (!target.mute && before.mute && !setProperty(id, mainMute(), &target.mute))
        return NO;
    return YES;
}

@implementation PairHardwareVolume {
    AudioDeviceID _devices[EndpointCount];
    NSString *_uids[EndpointCount];
    dispatch_queue_t _queue;
    _Atomic(bool) _audible;
    _Atomic(bool) _silenced;
    NSMutableArray<NSDictionary *> *_listeners;
    AudioObjectPropertyListenerBlock _listenerBlock;
    BOOL _started, _pending, _checkingFeedback, _waitingForMaster;
    BOOL _unsafeToRestore, _everConfirmed;
    VolumeState _target, _masterBeforeWrite;
    VolumeState _confirmed[EndpointCount];
    NSTimeInterval _repairWindow;
    unsigned _repairs;
    uint64_t _generation;
    NSString *_issue;
}
- (instancetype)initWithMaster:(AudioDeviceID)master left:(AudioDeviceID)left right:(AudioDeviceID)right {
    if ((self = [super init])) {
        _devices[Master] = master;
        _devices[Left] = left;
        _devices[Right] = right;
        _queue = dispatch_queue_create("studio.jiayu.minitoo.hardware-volume", DISPATCH_QUEUE_SERIAL);
        _listeners = [NSMutableArray array];
        atomic_init(&_audible, false);
        atomic_init(&_silenced, false);
    }
    return self;
}
- (const _Atomic(bool) *)audibleFlag {
    return &_audible;
}
- (_Atomic(bool) *)silencedFlag {
    return &_silenced;
}
- (BOOL)audible {
    return atomic_load_explicit(&_audible, memory_order_acquire);
}
- (void)gate:(BOOL)open {
    if (!open && atomic_load_explicit(&_audible, memory_order_relaxed))
        atomic_store_explicit(&_silenced, true, memory_order_release);
    atomic_store_explicit(&_audible, open, memory_order_release);
}
- (NSString *)healthIssue {
    __block NSString *issue = nil;
    dispatch_sync(_queue, ^{
      // The UI heartbeat also covers a dropped property notification.
      if (self->_started && !self->_issue && !self->_pending && !self->_checkingFeedback)
          [self controlsChanged];
      issue = self->_issue;
    });
    return issue;
}
- (BOOL)unsafeToRestore {
    __block BOOL unsafe;
    dispatch_sync(_queue, ^{ unsafe = self->_unsafeToRestore; });
    return unsafe;
}
// A partial transaction cannot be rolled back to a louder setting. First mute
// every reachable original endpoint, independently of any other rejected write.
// Then converge at the lowest level or use zero when a mute was refused.
- (void)secureEndpoints {
    [self gate:NO];
    _unsafeToRestore = YES;
    Float32 ceiling = _everConfirmed ? _confirmed[Master].volume : _target.volume;
    for (int attempt = 0; attempt < 4; attempt++) {
        for (int n = Master; n <= Right; n++) {
            if (![_uids[n] isEqual:getUID(_devices[n])]) continue;
            VolumeState s;
            if (!readState(_devices[n], &s)) continue;
            ceiling = fminf(ceiling, s.volume);
            UInt32 mute = 1;
            if (!s.mute && !setProperty(_devices[n], mainMute(), &mute)) ceiling = 0;
        }
        if (attempt >= 2) ceiling = 0;
        for (int n = Master; n <= Right; n++) {
            VolumeState s;
            // A muted virtual device can retain the requested slider value.
            // Never turn a failed physical ACK into a new low Mac setting.
            if ([_uids[n] isEqual:getUID(_devices[n])] && readState(_devices[n], &s) &&
                (n != Master || !s.mute) && s.volume > ceiling)
                setProperty(_devices[n], mainVolume(), &ceiling);
        }
        VolumeState actual[EndpointCount] = {0};
        BOOL quiet = YES;
        for (int n = Master; n <= Right; n++) {
            if (![_uids[n] isEqual:getUID(_devices[n])] || !readState(_devices[n], &actual[n]) ||
                (!actual[n].mute && actual[n].volume != 0) ||
                (n != Master && actual[n].volume > ceiling + speakerTolerance))
                quiet = NO;
        }
        if (quiet && fabsf(actual[Left].volume - actual[Right].volume) <= speakerTolerance) {
            _unsafeToRestore = NO;
            return;
        }
        if (attempt < 3) [NSThread sleepForTimeInterval:.025];
    }
}
- (void)fail:(NSString *)msg {
    [self gate:NO];
    _generation++;
    _pending = _checkingFeedback = _waitingForMaster = NO;
    _issue = msg;
    if (_started) {
        [self secureEndpoints];
        _issue = [msg stringByAppendingString:_unsafeToRestore ? @" 未能确认两箱安全，请检查连接后重试。"
                                                              : @" 两箱已静音，请重新启用联动。"];
    }
}
- (BOOL)readStates:(VolumeState *)s {
    for (int n = 0; n < EndpointCount; n++) {
        if (![_uids[n] isEqual:getUID(_devices[n])] || !readState(_devices[n], &s[n])) {
            [self fail:@"双箱音量设备已断开或无法读回。请重新连接后启动系统音量。"];
            return NO;
        }
    }
    return YES;
}
- (BOOL)syncSpeakers:(const VolumeState *)states target:(VolumeState)target {
    // Preserve continuous playback for a normal nonzero adjustment. A rejected
    // or unconfirmed write still closes the gate before a retry is scheduled.
    if (target.mute || target.volume == 0) [self gate:NO];
    _checkingFeedback = _waitingForMaster = NO;
    _target = target;
    _pending = YES;
    _issue = nil;
    _generation++;
    BOOL aligned = MiniTooLevelsAligned(target.volume, states[Left].volume, states[Right].volume);
    for (int n = Left; n <= Right; n++) {
        VolumeState request = target;
        // Do not wake an already aligned receiver for mute-only writes or the
        // other speaker's late report. Real Mac volume moves reach both sides.
        BOOL unchanged = _everConfirmed && fabsf(_confirmed[Master].volume - target.volume) <= scalarEpsilon;
        if ((!_everConfirmed && aligned) ||
            (unchanged && (aligned || (equalState(states[n], _confirmed[n], scalarEpsilon) &&
                                       equalState(states[n], target, speakerTolerance)))))
            request.volume = states[n].volume;
        if (![_uids[n] isEqual:getUID(_devices[n])] || !writeState(_devices[n], states[n], request)) {
            [self fail:n == Left ? @"左箱没有接受系统音量，已暂停双声道输出。"
                                 : @"右箱没有接受系统音量，已暂停双声道输出。"];
            return NO;
        }
    }
    return YES;
}
- (BOOL)confirmed:(const VolumeState *)s {
    return equalState(s[Master], _target, scalarEpsilon) && s[Left].mute == _target.mute &&
           s[Right].mute == _target.mute && MiniTooLevelsAligned(_target.volume, s[Left].volume, s[Right].volume);
}
- (void)finishSync:(const VolumeState *)states {
    _everConfirmed = YES;
    memcpy(_confirmed, states, sizeof(_confirmed));
    _pending = _checkingFeedback = _waitingForMaster = NO;
    _issue = nil;
    [self gate:_started && !_target.mute && _target.volume > 0];
}
- (BOOL)waitingForMaster:(VolumeState)state {
    if (!_waitingForMaster)
        return NO;
    if (equalState(state, _target, scalarEpsilon)) {
        _waitingForMaster = NO;
        return NO;
    }
    // HAL may deliver the acknowledgments for our volume and mute writes independently.
    return (fabsf(state.volume - _masterBeforeWrite.volume) <= scalarEpsilon ||
            fabsf(state.volume - _target.volume) <= scalarEpsilon) &&
           (state.mute == _masterBeforeWrite.mute || state.mute == _target.mute);
}
- (void)checkGeneration:(uint64_t)generation attempt:(unsigned)attempt {
    if (!_started || !_pending || generation != _generation)
        return;
    VolumeState s[EndpointCount];
    if (![self readStates:s])
        return;
    if (![self waitingForMaster:s[Master]] && !equalState(s[Master], _target, scalarEpsilon)) {
        [self controlsChanged];
        return;
    }
    if ([self confirmed:s]) {
        [self finishSync:s];
        return;
    }
    if (!MiniTooLevelsAligned(_target.volume, s[Left].volume, s[Right].volume) ||
        s[Left].mute != _target.mute || s[Right].mute != _target.mute)
        [self gate:NO];
    // A dropped write need not tear down music. Retry a lagging receiver
    // twice, from fresh values, without ever lifting a mute or a zero here.
    if ((attempt == 4 || attempt == 11) && equalState(s[Master], _target, scalarEpsilon)) {
        for (int n = Left; n <= Right; n++) {
            if (equalState(s[n], _target, speakerTolerance) || (s[n].mute && !_target.mute) ||
                (s[n].volume == 0 && _target.volume > 0)) continue;
            if (![_uids[n] isEqual:getUID(_devices[n])] || !writeState(_devices[n], s[n], _target)) {
                [self fail:@"音箱未接受 Mac 音量，已暂停双声道输出。"];
                return;
            }
        }
    }
    if (attempt >= 20) {
        [self fail:@"音箱实际音量或静音状态未与 Mac 对齐，双声道已暂停。请重新调整系统音量。"];
        return;
    }
    __weak PairHardwareVolume *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), _queue, ^{
      [weakSelf checkGeneration:generation attempt:attempt + 1];
    });
}
// HAL reports a speaker's absolute value, without identifying whether it came
// from the knob, a rounded ACK, or an older AVRCP write. Only Mac can request
// a new nonzero level. Device feedback may assert silence, never release it.
- (void)reconcileFeedback:(uint64_t)generation {
    if (!_started || !_checkingFeedback || _generation != generation) return;
    _checkingFeedback = NO;
    VolumeState s[EndpointCount];
    if (![self readStates:s]) return;
    if (!equalState(s[Master], _target, scalarEpsilon)) {
        [self controlsChanged];
        return;
    }
    if ([self confirmed:s]) {
        [self finishSync:s];
        return;
    }
    VolumeState next = s[Master];
    next.mute |= s[Left].mute | s[Right].mute;
    if (!s[Left].volume || !s[Right].volume) next.volume = 0;
    BOOL silenceRequest = !equalState(next, s[Master], scalarEpsilon);
    if (silenceRequest) {
        [self gate:NO];
        if (!writeState(_devices[Master], s[Master], next)) {
            [self fail:@"未能同步机身静音，双箱已暂停。"];
            return;
        }
    } else {
        // Bound repeated attempts for receivers that cannot hold a level.
        // A single stale report must not change either Mac or the good side.
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (!_repairs || now - _repairWindow >= 2.0) {
            _repairWindow = now;
            _repairs = 0;
        }
        if (++_repairs > 4) {
            [self fail:@"音箱连续拒绝保持 Mac 音量，已停止重复写入。"];
            return;
        }
    }
    if (![self syncSpeakers:s target:next]) return;
    _masterBeforeWrite = s[Master];
    _waitingForMaster = silenceRequest;
    [self checkGeneration:_generation attempt:0];
}
- (void)controlsChanged {
    if (!_started || _issue) return;
    VolumeState s[EndpointCount];
    if (![self readStates:s]) return;
    if (_pending && [self waitingForMaster:s[Master]]) return;
    if (!equalState(s[Master], _target, scalarEpsilon)) {
        _repairs = 0;
        if ([self syncSpeakers:s target:s[Master]])
            [self checkGeneration:_generation attempt:0];
        return;
    }
    if ([self confirmed:s]) {
        if (_pending || _checkingFeedback) [self finishSync:s];
        return;
    }
    if (_pending) return; // checkGeneration handles outstanding writes
    BOOL silence = (s[Left].mute || s[Right].mute) && !_target.mute;
    silence |= (!s[Left].volume || !s[Right].volume) && _target.volume > 0;
    if (silence) [self gate:NO];
    if (_checkingFeedback && !silence) return;
    _checkingFeedback = YES;
    uint64_t generation = ++_generation;
    if (silence || !_target.volume || _target.mute) {
        [self reconcileFeedback:generation];
        return;
    }
    // L/R notifications and volume scalar notifications can arrive separately.
    // Re-read both once, invalidating the work if a newer Mac action intervenes.
    __weak PairHardwareVolume *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), _queue, ^{
        [weakSelf reconcileFeedback:generation];
    });
}
- (BOOL)listen {
    __weak PairHardwareVolume *weakSelf = self;
    _listenerBlock = ^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
      (void)count;
      (void)addresses;
      [weakSelf controlsChanged];
    };
    for (int n = Master; n <= Right; n++) {
        // 'vmvc' can be synthesized from the physical channel controls. Monitor their notifications too.
        AudioObjectPropertyAddress possible[] = {mainMute(), mainVolume(),
                                                 outputProperty(kAudioDevicePropertyVolumeScalar, 0),
                                                 outputProperty(kAudioDevicePropertyVolumeScalar, 1),
                                                 outputProperty(kAudioDevicePropertyVolumeScalar, 2)};
        BOOL muteListener = NO, volumeListener = NO;
        for (unsigned k = 0; k < sizeof(possible) / sizeof(*possible); k++) {
            AudioObjectPropertyAddress a = possible[k];
            if (!AudioObjectHasProperty(_devices[n], &a))
                continue;
            if (AudioObjectAddPropertyListenerBlock(_devices[n], &a, _queue, _listenerBlock) != noErr)
                continue;
            [_listeners
                addObject:@{@"id" : @(_devices[n]), @"selector" : @(a.mSelector), @"element" : @(a.mElement)}];
            if (k == 0)
                muteListener = YES;
            else
                volumeListener = YES;
        }
        if (!muteListener || !volumeListener)
            return NO;
    }
    return YES;
}
- (void)teardown {
    [self gate:NO];
    _generation++;
    _pending = _checkingFeedback = _waitingForMaster = NO;
    _started = NO;
    for (NSDictionary *entry in _listeners) {
        AudioObjectPropertyAddress a =
            outputProperty([entry[@"selector"] unsignedIntValue], [entry[@"element"] unsignedIntValue]);
        AudioObjectRemovePropertyListenerBlock([entry[@"id"] unsignedIntValue], &a, _queue, _listenerBlock);
    }
    [_listeners removeAllObjects];
    _listenerBlock = nil;
}
- (BOOL)startOnQueue {
    [self teardown];
    _issue = nil;
    _everConfirmed = _unsafeToRestore = NO;
    _repairs = 0;
    if (!_devices[Master] || !_devices[Left] || !_devices[Right] || _devices[Left] == _devices[Right]) {
        [self fail:@"请选择两台不同的蓝牙音箱。"];
        return NO;
    }
    for (int n = Master; n <= Right; n++) {
        _uids[n] = getUID(_devices[n]);
        UInt32 type = transport(_devices[n]);
        BOOL eligible = n == Master ? [_uids[n] isEqual:@"BlackHole2ch_UID"]
                                    : (type == kAudioDeviceTransportTypeBluetooth ||
                                       type == kAudioDeviceTransportTypeBluetoothLE);
        if (!eligible || !_uids[n] || !writable(_devices[n], mainVolume()) ||
            !writable(_devices[n], mainMute())) {
            [self fail:@"此路由需要 BlackHole 2ch 和两台支持可读写音量与静音的蓝牙音箱。"];
            return NO;
        }
    }
    if (![self listen]) {
        [self fail:@"系统音量监听不可用。"];
        return NO;
    }
    VolumeState s[EndpointCount];
    if (![self readStates:s])
        return NO;
    _started = YES;
    VolumeState safe = conservativeStart(s);
    // In direct playback the virtual fader was idle. Carry across an already
    // matching pair without raising either speaker or lifting mute/zero.
    if (self.continuingDirectPair && !safe.mute && safe.volume > 0 &&
        fabsf(s[Left].volume - s[Right].volume) <= speakerTolerance &&
        !MiniTooLevelsAligned(s[Master].volume, s[Left].volume, s[Right].volume))
        safe.volume = fminf(s[Left].volume, s[Right].volume);
    _target = safe;
    if (!writeState(_devices[Master], s[Master], safe) || ![self syncSpeakers:s target:safe]) {
        if (!_issue)
            [self fail:@"无法安全同步 Mac 的初始音量。"];
        return NO;
    }
    // During startup no PCM is allowed through while Bluetooth controls settle.
    for (unsigned attempt = 0; attempt <= 25; attempt++) {
        if (![self readStates:s])
            return NO;
        if ([self confirmed:s]) {
            [self finishSync:s];
            return YES;
        }
        if (attempt < 25)
            [NSThread sleepForTimeInterval:.035];
    }
    [self fail:@"蓝牙音箱未确认初始音量或静音状态，双声道已暂停。"];
    return NO;
}
- (BOOL)start:(NSError **)error {
    __block NSString *failure = nil;
    dispatch_sync(_queue, ^{
      if (![self startOnQueue]) {
          failure = self->_issue ?: @"双箱音量同步失败。";
          [self teardown];
      }
    });
    if (failure && error)
        *error = [NSError errorWithDomain:@"MiniToo.PairHardwareVolume"
                                     code:1
                                 userInfo:@{NSLocalizedDescriptionKey : failure}];
    return failure == nil;
}
- (void)dealloc {
    [self teardown];
}
- (void)stop {
    [self gate:NO];
    dispatch_sync(_queue, ^{
      if (self->_started && !self->_issue) {
          VolumeState s[EndpointCount];
          if ([self readStates:s] && ![self confirmed:s])
              [self fail:@"停止时主音量与两箱尚未对齐。"];
      }
      [self teardown];
    });
}
@end
