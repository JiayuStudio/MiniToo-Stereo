#import "PairLatency.h"
#import <math.h>

static const AudioObjectPropertyAddress extraOutput = {
    kAudioSubDevicePropertyExtraLatency, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain
};

static BOOL plRead(AudioObjectID object, UInt32 selector, UInt32 scope, void *out, UInt32 bytes) {
    AudioObjectPropertyAddress a = {selector, scope, kAudioObjectPropertyElementMain};
    UInt32 size = bytes;
    return object && !AudioObjectGetPropertyData(object, &a, 0, NULL, &size, out) && size == bytes;
}

static UInt32 plNumber(AudioObjectID object, UInt32 selector) {
    UInt32 value = 0;
    return plRead(object, selector, kAudioObjectPropertyScopeGlobal, &value, sizeof(value)) ? value : 0;
}

static id plObject(AudioObjectID object, UInt32 selector) {
    CFTypeRef value = NULL;
    if (!plRead(object, selector, kAudioObjectPropertyScopeGlobal, &value, sizeof(value))) return nil;
    return CFBridgingRelease(value);
}

static NSData *plList(AudioObjectID object, UInt32 selector, UInt32 scope) {
    AudioObjectPropertyAddress a = {selector, scope, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(object, &a, 0, NULL, &size) || !size) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    return plRead(object, selector, scope, data.mutableBytes, size) ? data : nil;
}

static UInt32 plChannels(AudioDeviceID device) {
    NSData *data = plList(device, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput);
    const size_t offset = offsetof(AudioBufferList, mBuffers);
    if (data.length < offset) return 0;
    const AudioBufferList *buffers = data.bytes;
    if (buffers->mNumberBuffers > (data.length - offset) / sizeof(AudioBuffer)) return 0;
    UInt32 total = 0;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; i++) total += buffers->mBuffers[i].mNumberChannels;
    return total;
}

static Float64 plRate(AudioDeviceID device) {
    Float64 value = 0;
    return plRead(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal,
                  &value, sizeof(value)) && isfinite(value) ? value : 0;
}

static AudioDeviceID plDefault(void) {
    return plNumber(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice);
}

static BOOL plWritable(AudioObjectID sub) {
    Boolean writable = false;
    return AudioObjectHasProperty(sub, &extraOutput) &&
           !AudioObjectIsPropertySettable(sub, &extraOutput, &writable) && writable;
}

static PairLatency *plFailure(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"MiniToo.PairLatency" code:code
                                       userInfo:@{NSLocalizedDescriptionKey:message}];
    return nil;
}

static BOOL plEqual(Float64 a, Float64 b) {
    return fabs(a - b) < 1e-6;
}

@implementation PairLatency {
    NSString *_aggregateUID;
    AudioObjectID _controls[2]; // L/R by preferred stereo channels, never by owned-object order
    UInt32 _firstChannel;
}

- (instancetype)initSnapshot {
    return [super init];
}

+ (instancetype)currentLeftUID:(NSString *)left rightUID:(NSString *)right error:(NSError **)error {
    @synchronized (PairLatency.class) {
        PairLatency *s = [[self alloc] initSnapshot];
        if (![s readLeft:left right:right error:error]) return nil;
        return s;
    }
}

- (BOOL)readLeft:(NSString *)left right:(NSString *)right error:(NSError **)error {
    if ([self loadRouteLeft:left right:right]) {
        Float64 extra[2] = {0};
        for (int i = 0; i < 2; i++) {
            if (!plRead(_controls[i], extraOutput.mSelector, extraOutput.mScope, &extra[i], sizeof(extra[i])) ||
                !isfinite(extra[i])) {
                plFailure(error, 2, @"无法读取蓝牙聚合的输出附加延迟。");
                return NO;
            }
        }
        _leftExtraFrames = extra[0];
        _rightExtraFrames = extra[1];
        _leftWritable = plWritable(_controls[0]);
        _rightWritable = plWritable(_controls[1]);
        if (_device == plDefault()) return YES;
    }
    plFailure(error, 1, @"请将「MiniToo 双箱立体声 蓝牙」设为默认输出，并检查两只音箱、声道和采样率。");
    return NO;
}

- (BOOL)loadRouteLeft:(NSString *)left right:(NSString *)right {
    _device = plDefault();
    if (!_device || plNumber(_device, kAudioObjectPropertyClass) != kAudioAggregateDeviceClassID ||
        plNumber(_device, kAudioDevicePropertyTransportType) != kAudioDeviceTransportTypeAggregate ||
        !plNumber(_device, kAudioDevicePropertyDeviceIsAlive) || plChannels(_device) != 4 ||
        ![plObject(_device, kAudioObjectPropertyName) isEqual:@"MiniToo 双箱立体声 蓝牙"]) return NO;
    _aggregateUID = [plObject(_device, kAudioDevicePropertyDeviceUID) copy];
    if (![_aggregateUID hasPrefix:@"com.jiayustudio.minitoo.midi.bt."]) return NO;
    _sampleRate = plRate(_device);
    if (_sampleRate < 32000) return NO;

    NSArray *order = plObject(_device, kAudioAggregateDevicePropertyFullSubDeviceList);
    if (![order isKindOfClass:NSArray.class] || order.count != 2 ||
        ![order[0] isKindOfClass:NSString.class] || ![order[1] isKindOfClass:NSString.class] ||
        ![order[0] length] || ![order[1] length] || [order[0] isEqual:order[1]]) return NO;
    NSDictionary *composition = plObject(_device, kAudioAggregateDevicePropertyComposition);
    NSArray *members = composition[@kAudioAggregateDeviceSubDeviceListKey];
    if (members.count != 2 || [composition[@kAudioAggregateDeviceIsPrivateKey] boolValue] ||
        [composition[@kAudioAggregateDeviceIsStackedKey] boolValue] || [composition[@kAudioAggregateDeviceTapListKey] count] ||
        ![plObject(_device, kAudioAggregateDevicePropertyMainSubDevice) isEqual:order[0]] ||
        ![[members valueForKey:@kAudioSubDeviceUIDKey] isEqual:order]) return NO;
    AudioDeviceID active[2] = {0};
    UInt32 stereo[2] = {0};
    if (!plRead(_device, kAudioAggregateDevicePropertyActiveSubDeviceList, kAudioObjectPropertyScopeGlobal,
                active, sizeof(active)) || !active[0] || !active[1] || active[0] == active[1] ||
        !plRead(_device, kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput,
                stereo, sizeof(stereo))) return NO;
    if (!((stereo[0] == 1 && stereo[1] == 3) || (stereo[0] == 3 && stereo[1] == 1))) return NO;
    _firstChannel = stereo[0];
    NSUInteger l = stereo[0] == 1 ? 0 : 1;
    _leftUID = [order[l] copy];
    _rightUID = [order[1-l] copy];
    if ((left || right) && (![_leftUID isEqual:left] || ![_rightUID isEqual:right])) return NO;
    _leftDevice = active[l];
    _rightDevice = active[1-l];
    for (NSUInteger i = 0; i < 2; i++) {
        AudioDeviceID d = active[i];
        UInt32 transport = plNumber(d, kAudioDevicePropertyTransportType);
        NSString *name = [plObject(d, kAudioObjectPropertyName) stringByReplacingOccurrencesOfString:@" " withString:@""];
        if ((transport != kAudioDeviceTransportTypeBluetooth && transport != kAudioDeviceTransportTypeBluetoothLE) ||
            ![name localizedCaseInsensitiveContainsString:@"MiniToo"] || !plNumber(d, kAudioDevicePropertyDeviceIsAlive) ||
            ![plObject(d, kAudioDevicePropertyDeviceUID) isEqual:order[i]] || plChannels(d) != 2 ||
            fabs(plRate(d) - _sampleRate) >= 1 ||
            !plRead(d, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput,
                    i == l ? &_leftLatencyFrames : &_rightLatencyFrames, sizeof(UInt32))) return NO;
    }

    // Physical devices carry the measured properties. Only the aggregate's owned
    // AudioSubDevice objects carry the per-member compensation controls.
    NSData *owned = plList(_device, kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal);
    const AudioObjectID *objects = owned.bytes;
    if (owned.length % sizeof(*objects)) return NO;
    for (NSUInteger i = 0; i < owned.length / sizeof(*objects); i++) {
        AudioObjectID sub = objects[i];
        if (plNumber(sub, kAudioObjectPropertyClass) != kAudioSubDeviceClassID) continue;
        NSString *uid = plObject(sub, kAudioDevicePropertyDeviceUID);
        if (!uid || plNumber(sub, kAudioObjectPropertyOwner) != _device) return NO;
        NSUInteger position = [order indexOfObject:uid];
        UInt32 drift = 0;
        if (position == NSNotFound || !plRead(sub, kAudioSubDevicePropertyDriftCompensation,
                kAudioObjectPropertyScopeGlobal, &drift, sizeof(drift)) || !!drift != (position == 1)) return NO;
        NSUInteger side = position == l ? 0 : 1;
        if (_controls[side]) return NO;
        _controls[side] = sub;
    }
    return _controls[0] && _controls[1] && _controls[0] != _controls[1];
}

- (PairLatency *)matchingRoute {
    PairLatency *s = [PairLatency currentLeftUID:_leftUID rightUID:_rightUID error:NULL];
    if (!s || s.device != _device || ![s->_aggregateUID isEqual:_aggregateUID] ||
        s.leftDevice != _leftDevice || s.rightDevice != _rightDevice || s->_firstChannel != _firstChannel ||
        s->_controls[0] != _controls[0] || s->_controls[1] != _controls[1] ||
        !plEqual(s.sampleRate, _sampleRate)) return nil;
    return s;
}

- (BOOL)writeSide:(NSUInteger)side frames:(Float64)value {
    AudioObjectID sub = _controls[side];
    if (!plWritable(sub) || plNumber(sub, kAudioObjectPropertyOwner) != _device ||
        ![plObject(sub, kAudioDevicePropertyDeviceUID) isEqual:(side ? _rightUID : _leftUID)] ||
        plDefault() != _device) return NO;
    return AudioObjectSetPropertyData(sub, &extraOutput, 0, NULL, sizeof(value), &value) == noErr;
}

- (PairLatency *)confirmLeft:(Float64)left right:(Float64)right {
    for (int attempt = 0; attempt <= 25; attempt++) {
        PairLatency *s = [self matchingRoute];
        if (!s || (plEqual(s.leftExtraFrames, left) && plEqual(s.rightExtraFrames, right))) return s;
        if (attempt < 25) [NSThread sleepForTimeInterval:.01];
    }
    return nil;
}

- (BOOL)rollback:(unsigned)attempted targets:(const Float64 *)target {
    Float64 original[2] = {_leftExtraFrames, _rightExtraFrames};
    for (int i = 1; i >= 0; i--) {
        if (!(attempted & (1u << i))) continue;
        PairLatency *s = [self matchingRoute];
        if (!s) return NO;
        Float64 actual = i ? s.rightExtraFrames : s.leftExtraFrames;
        // Never undo another process's edit, or follow a replacement route.
        if (plEqual(actual, target[i])) [self writeSide:i frames:original[i]];
    }
    return [self confirmLeft:original[0] right:original[1]] != nil;
}

- (PairLatency *)applyLeftFrames:(NSNumber *)left rightFrames:(NSNumber *)right error:(NSError **)error {
    Float64 before[2] = {_leftExtraFrames, _rightExtraFrames};
    Float64 target[2] = {left ? left.doubleValue : before[0], right ? right.doubleValue : before[1]};
    if (!isfinite(target[0]) || !isfinite(target[1])) return plFailure(error, 2, @"延迟帧数无效。");
    @synchronized (PairLatency.class) {
        PairLatency *s = [self matchingRoute];
        if (!s || !plEqual(s.leftExtraFrames, before[0]) || !plEqual(s.rightExtraFrames, before[1]))
            return plFailure(error, 3, @"默认输出、成员或延迟已变化，请重新读取双箱状态。");
        if ((!plEqual(before[0], target[0]) && !s.leftWritable) || (!plEqual(before[1], target[1]) && !s.rightWritable))
            return plFailure(error, 2, @"系统不支持写入所选音箱的附加延迟。");

        unsigned attempted = 0;
        for (NSUInteger i = 0; i < 2; i++) {
            if (plEqual(before[i], target[i])) continue;
            attempted |= 1u << i;
            BOOL accepted = [self writeSide:i frames:target[i]];
            s = accepted ? [self confirmLeft:target[0] right:i ? target[1] : before[1]] : nil;
            if (!s) {
                BOOL restored = [self rollback:attempted targets:target];
                return restored ? plFailure(error, 4, @"附加延迟未生效，已核对并恢复原值。") :
                                  plFailure(error, 5, @"输出或延迟已变化，无法确认原值已恢复，请重新读取两侧延迟。");
            }
        }
        return s;
    }
}
@end
