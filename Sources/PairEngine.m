#import "PairEngine.h"
#import "PairHardwareVolume.h"
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#import <AudioToolbox/AudioHardwareService.h>
#import <stdatomic.h>
#import <math.h>
#import <mach/mach_time.h>

#define GLOBAL kAudioObjectPropertyScopeGlobal
#define INPUT kAudioObjectPropertyScopeInput
#define OUTPUT kAudioObjectPropertyScopeOutput
#define SYSTEM kAudioObjectSystemObject
enum { MaxStreams = 128 };
static NSString *const recoveryKey = @"MiniToo.RouteRecovery.1";

static OSStatus readValue(AudioObjectID obj, UInt32 selector, UInt32 scope, void *value, UInt32 bytes) {
    AudioObjectPropertyAddress addr = {selector, scope, kAudioObjectPropertyElementMain};
    return AudioObjectGetPropertyData(obj, &addr, 0, NULL, &bytes, value);
}
static NSData *arrayValue(AudioObjectID obj, UInt32 selector, UInt32 scope) {
    AudioObjectPropertyAddress addr = {selector, scope, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(obj, &addr, 0, NULL, &size) || !size) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(obj, &addr, 0, NULL, &size, data.mutableBytes)) return nil;
    data.length = size;
    return data;
}
static id objectValue(AudioObjectID obj, UInt32 selector) {
    CFTypeRef value = NULL;
    if (readValue(obj, selector, GLOBAL, &value, sizeof(value))) return nil;
    return CFBridgingRelease(value);
}
static UInt32 uintValue(AudioObjectID obj, UInt32 selector) {
    UInt32 value = 0;
    readValue(obj, selector, GLOBAL, &value, sizeof(value));
    return value;
}
static Float64 nominalRate(AudioDeviceID id) {
    Float64 value = 0;
    readValue(id, kAudioDevicePropertyNominalSampleRate, GLOBAL, &value, sizeof(value));
    return value;
}
static BOOL closeRate(Float64 first, Float64 second) {
    return first > 0 && second > 0 && fabs(first - second) < 1.0;
}
static BOOL setAndWaitRate(AudioDeviceID device, Float64 rate) {
    AudioObjectPropertyAddress a = {kAudioDevicePropertyNominalSampleRate, GLOBAL, 0};
    if (AudioObjectSetPropertyData(device, &a, 0, NULL, sizeof(rate), &rate)) return NO;
    for (int i = 0; i < 75; i++) {
        if (closeRate(nominalRate(device), rate)) return YES;
        [NSThread sleepForTimeInterval:.025];
    }
    return closeRate(nominalRate(device), rate);
}
static UInt32 channelCount(AudioDeviceID device, UInt32 scope) {
    NSData *data = arrayValue(device, kAudioDevicePropertyStreamConfiguration, scope);
    if (data.length < offsetof(AudioBufferList, mBuffers)) return 0;
    const AudioBufferList *list = data.bytes;
    if (list->mNumberBuffers > (data.length - offsetof(AudioBufferList,mBuffers)) / sizeof(AudioBuffer)) return 0;
    UInt32 total = 0;
    for (UInt32 n = 0; n < list->mNumberBuffers; n++) total += list->mBuffers[n].mNumberChannels;
    return total;
}
static NSString *uidOf(AudioDeviceID dev) {
    return dev ? objectValue(dev, kAudioDevicePropertyDeviceUID) : nil;
}
static AudioDeviceID resolve(NSString *uid) {
    if (!uid.length) return 0;
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyTranslateUIDToDevice, GLOBAL, 0};
    CFStringRef qualifier = (__bridge CFStringRef)uid;
    UInt32 size = sizeof(AudioDeviceID);
    AudioDeviceID id = 0;
    AudioObjectGetPropertyData(SYSTEM, &addr, sizeof(qualifier), &qualifier, &size, &id);
    return id;
}
static AudioDeviceID blackHole(void) {
    AudioDeviceID dev = resolve(@"BlackHole2ch_UID");
    if (dev && channelCount(dev, INPUT) == 2 && channelCount(dev, OUTPUT) == 2) return dev;
    return 0;
}
static AudioDeviceID defaultFor(UInt32 selector) { return uintValue(SYSTEM, selector); }
static OSStatus setDefault(UInt32 selector, AudioDeviceID device) {
    AudioObjectPropertyAddress a = {selector, GLOBAL, 0};
    return AudioObjectSetPropertyData(SYSTEM, &a, 0, NULL, sizeof(device), &device);
}
static BOOL waitDefault(UInt32 selector, AudioDeviceID expected) {
    for (int i = 0; i < 20; i++) {
        if (defaultFor(selector) == expected) return YES;
        [NSThread sleepForTimeInterval:.015];
    }
    return defaultFor(selector) == expected;
}

typedef enum { Silent, Left, Right } Role;
typedef struct {
    UInt32 channels;
    UInt32 first; // Zero-based logical channel number, as reported by the HAL stream.
    Role role;
} Stream;
typedef struct {
    UInt32 inputCount, outputCount;
    Stream inputs[MaxStreams], outputs[MaxStreams];
    UInt32 inputBuffer[2], inputChannel[2];
    BOOL systemVolumeMode;
    UInt32 leftFirstChannel, rightFirstChannel;
    _Atomic(float) *testGain;
    _Atomic(bool) *mutedSinceRender;
    const _Atomic(bool) *hardwareAudible;
    Float64 rate;
    UInt32 capacity, head, historyFrames, pulseFrames, beatFrames, playPosition;
    float *ringL, *ringR, *pulse;
    int testMode, previousDelay;
    // Signed linear attenuation: positive trims left, negative trims right.
    _Atomic(float) wantedBalance;
    float currentBalance, targetBalance, balanceStep;
    UInt32 balanceFramesLeft, balanceRampFrames;
    _Atomic(int) wantedDelay, requestedTest;
    _Atomic(bool) invalidBuffers, preparing;
    const _Atomic(bool) *cancelled;
    _Atomic(uint64_t) lastRender, leftSignalFrames, rightSignalFrames;
} RenderState;

static float balanceCut(double db) {
    return copysignf(1.0f - powf(10.0f, (float)(-fabs(db) / 20.0)), (float)db);
}
static void settleBalance(RenderState *s, float cut) {
    s->currentBalance = s->targetBalance = cut;
    s->balanceFramesLeft = 0;
}
static void initializeBalance(RenderState *s, double db) {
    float cut = balanceCut(db);
    atomic_store_explicit(&s->wantedBalance, cut, memory_order_relaxed);
    s->balanceRampFrames = (UInt32)fmax(1.0, round(s->rate * .010));
    settleBalance(s, cut);
}

// IOProc buffer indices follow the order of kAudioDevicePropertyStreams. Verify their
// starting channels and formats before interpreting any buffer as interleaved float PCM.
static BOOL layout(AudioDeviceID dev, UInt32 scope, Stream streams[], UInt32 *count,
                   UInt32 expectedTotal, Float64 rate) {
    NSData *data = arrayValue(dev, kAudioDevicePropertyStreams, scope);
    UInt32 n = (UInt32)(data.length / sizeof(AudioStreamID));
    if (n == 0 || n > MaxStreams || expectedTotal == 0) return NO;
    const AudioStreamID *ids = data.bytes;
    UInt32 total = 0;
    for (UInt32 i = 0; i < n; i++) {
        AudioStreamBasicDescription format = {0};
        UInt32 start = uintValue(ids[i], kAudioStreamPropertyStartingChannel);
        if (readValue(ids[i], kAudioStreamPropertyVirtualFormat, GLOBAL, &format, sizeof(format))) return NO;
        UInt32 channels = format.mChannelsPerFrame;
        if (!channels || channels > 128 || start != total + 1 ||
            format.mFormatID != kAudioFormatLinearPCM || !(format.mFormatFlags & kAudioFormatFlagIsFloat) ||
            (format.mFormatFlags & kAudioFormatFlagIsBigEndian) ||
            ((format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) && channels > 1) ||
            format.mBitsPerChannel != 32 || format.mBytesPerFrame != channels * sizeof(float) ||
            fabs(rate - format.mSampleRate) > 1) return NO;
        streams[i] = (Stream){channels, total, Silent};
        total += channels;
    }
    *count = n;
    return total == expectedTotal;
}

static bool sameShape(const AudioBufferList *list, UInt32 count, const Stream *streams, UInt32 frames) {
    if (!list || list->mNumberBuffers != count) return false;
    for (UInt32 i = 0; i < count; i++) {
        const AudioBuffer *b = &list->mBuffers[i];
        if (b->mNumberChannels != streams[i].channels ||
            b->mDataByteSize != (uint64_t)frames * streams[i].channels * sizeof(float)) return false;
    }
    return true;
}

static OSStatus render(AudioDeviceID dev, const AudioTimeStamp *now, const AudioBufferList *input,
                       const AudioTimeStamp *it, AudioBufferList *output,
                       const AudioTimeStamp *ot, void *ctx) {
    (void)dev; (void)it; (void)ot; (void)now;
    RenderState *s = ctx;
    if (!output) return noErr;
    for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
        AudioBuffer *b = &output->mBuffers[i];
        if (b->mData) memset(b->mData, 0, b->mDataByteSize);
    }
    if (!output->mNumberBuffers || !s->outputs[0].channels) return noErr;
    UInt32 frames = output->mBuffers[0].mDataByteSize / (sizeof(float) * s->outputs[0].channels);
    if (!frames) return noErr;
    if (!sameShape(input, s->inputCount, s->inputs, frames) ||
        !sameShape(output, s->outputCount, s->outputs, frames)) {
        atomic_store(&s->invalidBuffers, true);
        return noErr;
    }
    const AudioBuffer *inL = &input->mBuffers[s->inputBuffer[0]];
    const AudioBuffer *inR = &input->mBuffers[s->inputBuffer[1]];
    if ((!inL->mData || !inR->mData) && !s->hardwareAudible) return noErr;
    for (UInt32 i = 0; i < s->outputCount; i++) {
        if (s->outputs[i].role != Silent && !output->mBuffers[i].mData) return noErr;
    }
    atomic_store(&s->lastRender, mach_absolute_time());
    int request = atomic_exchange(&s->requestedTest, 0);
    float balance = atomic_load_explicit(&s->wantedBalance, memory_order_relaxed);
    // The loopback driver already scales program audio. Its locally synthesized
    // pulses need that same gain. Cancel even a brief mute between two callbacks.
    float testGain = s->testGain ? atomic_load_explicit(s->testGain, memory_order_acquire) : 1.0f;
    bool muted = s->mutedSinceRender && atomic_exchange(s->mutedSinceRender, false);
    if (atomic_load(&s->preparing) || (s->cancelled && atomic_load(s->cancelled)) ||
        muted || !(testGain > 0) ||
        (s->hardwareAudible && !atomic_load_explicit(s->hardwareAudible, memory_order_acquire))) {
        // Retire stale samples as well as pending tones. This avoids a delayed
        // burst after unmute without clearing up to 250 ms of history in realtime.
        s->historyFrames = 0;
        s->testMode = 0;
        settleBalance(s, balance);
        return noErr; // Both outputs were cleared above, including any test queued while muted.
    }
    if (balance != s->targetBalance) {
        s->targetBalance = balance;
        s->balanceFramesLeft = s->balanceRampFrames;
        s->balanceStep = (balance - s->currentBalance) / s->balanceRampFrames;
    }
    if (request) { s->testMode = request; s->playPosition = 0; }
    int delay = atomic_load(&s->wantedDelay);
    UInt32 signalL = 0, signalR = 0;
    for (UInt32 f = 0; f < frames; f++) {
        float l = inL->mData ? ((const float *)inL->mData)[f * inL->mNumberChannels + s->inputChannel[0]] : 0;
        float r = inR->mData ? ((const float *)inR->mData)[f * inR->mNumberChannels + s->inputChannel[1]] : 0;
        signalL += fabsf(l) > .00001f;
        signalR += fabsf(r) > .00001f;
        if (s->testMode) {
            UInt32 phase = s->playPosition % s->beatFrames;
            float tone = phase < s->pulseFrames ? s->pulse[phase] * testGain : 0;
            l = s->testMode & 1 ? tone : 0;
            r = s->testMode & 2 ? tone : 0;
            if (++s->playPosition >= 3 * s->beatFrames) s->testMode = 0;
        }
        s->ringL[s->head] = l;
        s->ringR[s->head] = r;
        int shifts[2] = {s->previousDelay, delay};
        float lval[2], rval[2];
        for (int d = 0; d < 2; d++) {
            UInt32 offset = (UInt32)abs(shifts[d]);
            UInt32 back = (s->head + s->capacity - offset) % s->capacity;
            lval[d] = shifts[d] < 0 ? (offset <= s->historyFrames ? s->ringL[back] : 0) : l;
            rval[d] = shifts[d] > 0 ? (offset <= s->historyFrames ? s->ringR[back] : 0) : r;
        }
        float mix = (float)(f+1) / frames;
        l = lval[0] + (lval[1] - lval[0]) * mix;
        r = rval[0] + (rval[1] - rval[0]) * mix;
        s->head = (s->head + 1) % s->capacity;
        if (s->historyFrames < s->capacity) s->historyFrames++;
        if (s->balanceFramesLeft) {
            s->balanceFramesLeft--;
            s->currentBalance = s->balanceFramesLeft ? s->currentBalance + s->balanceStep : s->targetBalance;
        }
        if (s->currentBalance > 0) l *= 1.0f - s->currentBalance;
        if (s->currentBalance < 0) r *= 1.0f + s->currentBalance;
        for (UInt32 i = 0; i < s->outputCount; i++) {
            Stream spec = s->outputs[i];
            if (spec.role == Silent) continue; // Never feed the BlackHole loopback.
            float *dest = (float *)output->mBuffers[i].mData + f * spec.channels;
            float sample = spec.role == Left ? l : r;
            if (s->systemVolumeMode) {
                UInt32 first = spec.role == Left ? s->leftFirstChannel : s->rightFirstChannel;
                if (spec.first == first) dest[0] = sample;
            } else {
                for (UInt32 ch = 0; ch < spec.channels; ch++) dest[ch] = sample;
            }
        }
    }
    atomic_fetch_add_explicit(&s->leftSignalFrames, signalL, memory_order_relaxed);
    atomic_fetch_add_explicit(&s->rightSignalFrames, signalR, memory_order_relaxed);
    s->previousDelay = delay;
    return noErr;
}

static BOOL configureRender(RenderState *s, AudioDeviceID agg, AudioDeviceID bh, AudioDeviceID l, AudioDeviceID r) {
    s->rate = nominalRate(agg);
    if (s->rate < 16000 || s->rate > 192000) return NO;
    // Both Bluetooth layouts consume one pre-fader stereo tap. The USB
    // aggregate instead places BlackHole first in both channel lists.
    UInt32 bhIn = s->hardwareAudible ? 2 : channelCount(bh, INPUT);
    UInt32 bhOut = s->hardwareAudible ? 0 : channelCount(bh, OUTPUT);
    UInt32 left = channelCount(l, OUTPUT), right = channelCount(r, OUTPUT);
    if (bhIn != 2 || (!s->hardwareAudible && bhOut != 2) || !left || !right) return NO;
    if (!layout(agg, INPUT, s->inputs, &s->inputCount, bhIn + channelCount(l, INPUT) + channelCount(r, INPUT), s->rate) ||
        !layout(agg, OUTPUT, s->outputs, &s->outputCount, bhOut + left + right, s->rate)) return NO;
    for (UInt32 ch = 0; ch < 2; ch++) {
        for (UInt32 i = 0; i < s->inputCount; i++) {
            Stream st = s->inputs[i];
            if (ch >= st.first && ch < st.first + st.channels) {
                s->inputBuffer[ch] = i;
                s->inputChannel[ch] = ch - st.first;
            }
        }
    }
    s->leftFirstChannel = bhOut;
    s->rightFirstChannel = bhOut + left;
    for (UInt32 i = 0; i < s->outputCount; i++) {
        Stream *st = &s->outputs[i];
        UInt32 end = st->first + st->channels;
        if (end <= bhOut) st->role = Silent;
        else if (st->first >= bhOut && end <= bhOut + left) st->role = Left;
        else if (st->first >= bhOut + left) st->role = Right;
        else return NO;
    }
    return YES;
}

static NSString *explain(NSString *str, OSStatus status) {
    return [NSString stringWithFormat:@"%@（Core Audio %d）", str, (int)status];
}
static BOOL fail(NSError **error, NSString *detail) {
    if (error) *error = [NSError errorWithDomain:@"MiniToo.Pair" code:1 userInfo:@{NSLocalizedDescriptionKey:detail}];
    return NO;
}

#import <sys/file.h>
#import <fcntl.h>
#import <unistd.h>

static CFStringRef const preferencesDomain = CFSTR("com.jiayustudio.minitoo.pairroute");
static int acquireLease(void) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"com.jiayustudio.minitoo.pairroute.lock"];
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return -1;
    if (flock(fd, LOCK_EX | LOCK_NB) == 0) return fd;
    close(fd);
    return -1;
}
static NSDictionary *journal(void) {
    CFPreferencesAppSynchronize(preferencesDomain);
    id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)recoveryKey, preferencesDomain));
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
static BOOL setJournal(NSDictionary *value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)recoveryKey, (__bridge CFDictionaryRef)value, preferencesDomain);
    return CFPreferencesAppSynchronize(preferencesDomain);
}
static BOOL activeComposition(AudioDeviceID aggregate, NSArray *expected);

typedef struct {
    BOOL muted, hasMute, hasVolume;
    Float32 volume;
} OutputLevel;

static BOOL silentOutput(OutputLevel level) {
    return level.muted || (level.hasVolume && level.volume == 0);
}

// Some USB endpoints expose neither a software mute nor a gain control. Never
// infer that such an endpoint is quiet. Bluetooth requires both controls.
static BOOL readOutputLevel(AudioDeviceID dev, OutputLevel *level) {
    *level = (OutputLevel){0};
    AudioObjectPropertyAddress mute = {kAudioDevicePropertyMute, OUTPUT, 0};
    AudioObjectPropertyAddress volume = {kAudioHardwareServiceDeviceProperty_VirtualMainVolume, OUTPUT, 0};
    if (AudioObjectHasProperty(dev, &mute)) {
        UInt32 m = 0;
        if (readValue(dev, mute.mSelector, OUTPUT, &m, sizeof(m)) || m > 1) return NO;
        level->muted = m != 0;
        level->hasMute = YES;
    }
    if (!AudioObjectHasProperty(dev, &volume)) volume.mSelector = kAudioDevicePropertyVolumeScalar;
    if (AudioObjectHasProperty(dev, &volume)) {
        if (readValue(dev, volume.mSelector, OUTPUT, &level->volume, sizeof(level->volume)) ||
            !isfinite(level->volume) || level->volume < 0 || level->volume > 1) return NO;
        level->hasVolume = YES;
    }
    return YES;
}
static BOOL quietDevice(AudioDeviceID dev) {
    OutputLevel level;
    return dev && readOutputLevel(dev, &level) && silentOutput(level);
}
static BOOL selectable(AudioDeviceID dev) {
    return dev && uintValue(dev, kAudioDevicePropertyDeviceIsAlive) && channelCount(dev, OUTPUT) > 0;
}
static BOOL usableTestEndpoint(AudioDeviceID dev) {
    OutputLevel level;
    if (!selectable(dev) || !readOutputLevel(dev, &level) || silentOutput(level)) return NO;
    UInt32 kind = uintValue(dev, kAudioDevicePropertyTransportType);
    if (kind == kAudioDeviceTransportTypeBluetooth || kind == kAudioDeviceTransportTypeBluetoothLE)
        return level.hasMute && level.hasVolume;
    // USB devices may only publish channel controls. Check the first lane,
    // which is used in both the public mapping and the system-volume route.
    for (NSNumber *key in @[@(kAudioDevicePropertyMute), @(kAudioDevicePropertyVolumeScalar)]) {
        AudioObjectPropertyAddress a = {key.unsignedIntValue, OUTPUT, 1};
        if (!AudioObjectHasProperty(dev, &a)) continue;
        union { UInt32 mute; Float32 gain; } v = {0};
        UInt32 size = sizeof(v);
        if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, &v) || size != sizeof(v)) return NO;
        if (a.mSelector == kAudioDevicePropertyMute ? v.mute != 0 : (!isfinite(v.gain) || v.gain <= 0)) return NO;
    }
    return YES;
}
static BOOL publicPair(NSString *uid) {
    return [uid hasPrefix:@"com.jiayustudio.minitoo.midi."];
}
static NSArray *validMembers(AudioDeviceID dev, NSArray *expected) {
    NSArray *members = objectValue(dev, kAudioAggregateDevicePropertyFullSubDeviceList);
    if (![members isKindOfClass:NSArray.class] || members.count != 2 || [members[0] isEqual:members[1]] ||
        (expected && ![members isEqual:expected]) || !activeComposition(dev, members)) return nil;
    UInt32 channels = 0;
    for (NSString *uid in members) {
        AudioDeviceID member = resolve(uid);
        UInt32 count = member ? channelCount(member, OUTPUT) : 0;
        if (count < 2 || !selectable(member) || ![uidOf(member) isEqual:uid]) return nil;
        channels += count;
    }
    return channelCount(dev, OUTPUT) == channels ? members : nil;
}
static BOOL destinationReady(AudioDeviceID dev, NSString *uid, NSArray *members, BOOL requireQuiet) {
    if (!selectable(dev) || ![uidOf(dev) isEqual:uid]) return NO;
    if (!publicPair(uid)) return !requireQuiet || quietDevice(dev);
    NSArray *active = validMembers(dev, members);
    if (!active) return NO;
    return !requireQuiet || (quietDevice(resolve(active[0])) && quietDevice(resolve(active[1])));
}
static AudioDeviceID quietFallback(void) {
    NSData *list = arrayValue(SYSTEM, kAudioHardwarePropertyDevices, GLOBAL);
    const AudioDeviceID *ids = list.bytes;
    for (NSUInteger i = 0; i < list.length / sizeof(*ids); i++) {
        if (uintValue(ids[i], kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn &&
            selectable(ids[i]) && quietDevice(ids[i])) return ids[i];
    }
    return 0;
}
// A user-selected default changed during a session must survive a stop or crash.
// Retry only while we still own the default, including after a refused write.
static BOOL restoreSelector(UInt32 selector, NSString *previousUID, NSString *ownedUID,
                            NSArray *members, BOOL requireQuiet) {
    if (!previousUID.length || [previousUID isEqual:ownedUID]) return YES;
    for (int attempt = 0; attempt < 2; ++attempt) {
        NSString *current = uidOf(defaultFor(selector));
        if (!current) return NO;
        if (![current isEqual:ownedUID]) return YES;
        AudioDeviceID dev = attempt ? quietFallback() : resolve(previousUID);
        NSString *uid = attempt ? uidOf(dev) : previousUID;
        if (!dev || !destinationReady(dev, uid, attempt ? nil : members, requireQuiet || attempt)) continue;
        current = uidOf(defaultFor(selector));
        if (!current) return NO;
        if (![current isEqual:ownedUID]) return YES;
        if (!setDefault(selector, dev) && waitDefault(selector, dev)) return YES;
    }
    NSString *current = uidOf(defaultFor(selector));
    return current && ![current isEqual:ownedUID];
}
static BOOL restoreSourceRate(NSDictionary *record) {
    NSNumber *before = record[@"sourceRateBefore"], *set = record[@"sourceRateSet"];
    if (!before || !set) return YES;
    AudioDeviceID source = resolve(record[@"virtual"]);
    if (!source) return NO;
    Float64 current = nominalRate(source);
    if (current <= 0) return NO;
    // A later change by the user owns the current format and survives cleanup.
    if (!closeRate(current, set.doubleValue)) return YES;
    return closeRate(current, before.doubleValue) || setAndWaitRate(source, before.doubleValue);
}
// A crash can interrupt a physical-volume transaction between the two writes.
// Do not restore an audible default until both endpoints match the master again.
static BOOL requireQuietDestination(NSDictionary *record, BOOL unsafeHardware) {
    OutputLevel master;
    AudioDeviceID source = resolve(record[@"virtual"]);
    if (unsafeHardware || !source || !readOutputLevel(source, &master) || !master.hasMute ||
        !master.hasVolume || silentOutput(master)) return YES;
    NSArray *pair = record[@"hardwarePair"];
    if (!pair) return NO;
    if (![pair isKindOfClass:NSArray.class] || pair.count != 2) return YES;
    Float32 gains[2];
    for (int i = 0; i < 2; i++) {
        OutputLevel level;
        NSString *uid = pair[i];
        AudioDeviceID dev = resolve(uid);
        if (!selectable(dev) || ![uidOf(dev) isEqual:uid] || !readOutputLevel(dev, &level) ||
            !level.hasMute || !level.hasVolume || silentOutput(level)) return YES;
        gains[i] = level.volume;
    }
    return !MiniTooLevelsAligned(master.volume, gains[0], gains[1]);
}
// A different output (for example Mac speakers) has its own independent
// control. Never write to that control or automatically switch to a louder
// setting when returning from Bluetooth playback.
static BOOL protectIndependentOutput(NSDictionary *record, NSString *uid, NSArray *members) {
    NSArray *pair = record[@"hardwarePair"];
    if (![pair isKindOfClass:NSArray.class] || pair.count != 2 || !uid.length ||
        [uid isEqual:record[@"virtual"]] || [pair containsObject:uid]) return NO;
    if (publicPair(uid) && pair.count == 2 && members.count == 2 &&
        [members containsObject:pair[0]] && [members containsObject:pair[1]]) return NO;
    OutputLevel master, destination;
    AudioDeviceID dev = resolve(uid);
    if (!dev || !readOutputLevel(dev, &destination) || !destination.hasVolume ||
        !readOutputLevel(resolve(record[@"virtual"]), &master) || !master.hasVolume) return YES;
    return !silentOutput(destination) && destination.volume > master.volume;
}
// If returning to the original speakers would jump to their higher setting,
// prefer the existing public route to the exact same L/R hardware. Do not
// create a device or leave a dead virtual output selected on ordinary quit.
static NSString *pairedFallback(NSArray *pair, BOOL quiet, NSArray **verifiedMembers) {
    if (![pair isKindOfClass:NSArray.class] || pair.count != 2) return nil;
    NSData *devices = arrayValue(SYSTEM, kAudioHardwarePropertyDevices, GLOBAL);
    const AudioDeviceID *ids = devices.bytes;
    for (NSUInteger i = 0; i < devices.length / sizeof(*ids); ++i) {
        AudioDeviceID d = ids[i];
        NSString *uid = uidOf(d);
        if (![uid hasPrefix:@"com.jiayustudio.minitoo.midi.bt."]) continue;
        NSArray *members = validMembers(d, nil);
        if (!members || ![members containsObject:pair[0]] || ![members containsObject:pair[1]]) continue;
        UInt32 stereo[2] = {0};
        if (readValue(d, kAudioDevicePropertyPreferredChannelsForStereo, OUTPUT, stereo, sizeof(stereo))) continue;
        UInt32 rightStart = 1 + channelCount(resolve(members[0]), OUTPUT);
        BOOL forward = [members[0] isEqual:pair[0]];
        if (stereo[0] != (forward ? 1 : rightStart) || stereo[1] != (forward ? rightStart : 1)) continue;
        if (destinationReady(d, uid, members, quiet)) {
            *verifiedMembers = members;
            return uid;
        }
    }
    return nil;
}
static NSString *restoreRouting(BOOL unsafeHardware) {
    NSDictionary *record = journal();
    if (!record) return nil;
    NSString *bh = record[@"virtual"];
    if (![bh isEqual:@"BlackHole2ch_UID"]) return @"播放恢复记录不完整，请检查系统声音设置。";
    BOOL quiet = requireQuietDestination(record, unsafeHardware);
    BOOL protectMedia = protectIndependentOutput(record, record[@"output"], record[@"outputMembers"]);
    BOOL protectAlerts = protectIndependentOutput(record, record[@"alerts"], record[@"alertMembers"]);
    if ((protectMedia || protectAlerts) && !unsafeHardware) {
        NSArray *members = nil;
        NSString *fallback = pairedFallback(record[@"hardwarePair"], quiet, &members);
        if (fallback) {
            NSMutableDictionary *safe = [record mutableCopy];
            if (protectMedia) { safe[@"output"] = fallback; safe[@"outputMembers"] = members; }
            if (protectAlerts) { safe[@"alerts"] = fallback; safe[@"alertMembers"] = members; }
            record = safe;
            protectMedia = protectAlerts = NO;
        }
    }
    BOOL quietMedia = quiet || protectMedia;
    BOOL quietAlerts = quiet || protectAlerts;
    // If both currently point to BlackHole, macOS may move alerts implicitly
    // with the media default. Restore a separate Bluetooth alert target first,
    // before an implicit move could look like an intentional user selection.
    BOOL separateAlerts = record[@"hardwarePair"] && [record[@"alerts"] length] &&
                          ![record[@"alerts"] isEqual:record[@"output"]];
    BOOL systemOK = !separateAlerts ||
        restoreSelector(kAudioHardwarePropertyDefaultSystemOutputDevice, record[@"alerts"], bh,
                        record[@"alertMembers"], quietAlerts);
    BOOL mainOK = systemOK ?
        restoreSelector(kAudioHardwarePropertyDefaultOutputDevice, record[@"output"], bh,
                        record[@"outputMembers"], quietMedia) :
        ![uidOf(defaultFor(kAudioHardwarePropertyDefaultOutputDevice)) isEqual:bh];
    if (!separateAlerts)
        systemOK = restoreSelector(kAudioHardwarePropertyDefaultSystemOutputDevice, record[@"alerts"], bh,
                                   record[@"alertMembers"], quietAlerts);
    BOOL rateOK = restoreSourceRate(record);
    if (!mainOK || !systemOK) {
        NSString *which = !mainOK && !systemOK ? @"媒体与提示音" : (!mainOK ? @"媒体" : @"提示音");
        return [NSString stringWithFormat:@"%@输出未能安全恢复。请连接原设备或在系统声音设置中选好输出，再重试。", which];
    }
    if (!rateOK) return @"BlackHole 原采样率未能恢复，请检查设备后重试。";
    if (!setJournal(nil)) return @"系统输出已恢复，未能清除恢复记录，请重试。";
    return nil;
}
static BOOL bluetoothTransport(AudioDeviceID device) {
    UInt32 kind = uintValue(device, kAudioDevicePropertyTransportType);
    return kind == kAudioDeviceTransportTypeBluetooth || kind == kAudioDeviceTransportTypeBluetoothLE;
}
static BOOL musicStereoOutput(AudioDeviceID device) {
    return channelCount(device, OUTPUT) == 2 && channelCount(device, INPUT) == 0 && nominalRate(device) >= 32000;
}

static BOOL routeAlertsWithPair(NSString *alerts, NSString *original, NSString *left, NSString *right, NSArray *members) {
    if (!alerts.length) return NO;
    if ([alerts isEqual:original] || [alerts isEqual:left] || [alerts isEqual:right]) return YES;
    return [alerts hasPrefix:@"com.jiayustudio.minitoo.midi."] && members.count == 2 &&
           [members containsObject:left] && [members containsObject:right];
}

// Switching the system effects output to a single speaker or the public pair
// bypasses the private stereo render path. Never reclaim a manual switch.
static BOOL alertsBypassBluetoothPair(AudioDeviceID source, NSArray *pair) {
    AudioDeviceID dev = defaultFor(kAudioHardwarePropertyDefaultSystemOutputDevice);
    if (!dev || dev == source) return NO;
    NSString *uid = uidOf(dev);
    NSArray *members = publicPair(uid) ? objectValue(dev, kAudioAggregateDevicePropertyFullSubDeviceList) : nil;
    return routeAlertsWithPair(uid, nil, pair[0], pair[1], members);
}

static BOOL activeComposition(AudioDeviceID aggregate, NSArray *expected) {
    if (![objectValue(aggregate, kAudioAggregateDevicePropertyFullSubDeviceList) isEqual:expected]) return NO;
    NSData *active = arrayValue(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList, GLOBAL);
    if (active.length != expected.count * sizeof(AudioObjectID)) return NO;
    const AudioObjectID *ids = active.bytes;
    for (NSUInteger i = 0; i < expected.count; i++) {
        if (![uidOf(ids[i]) isEqual:expected[i]]) return NO;
    }
    return YES;
}

// HAL may still deliver a queued notification after removal. A notification owns its
// small gain snapshot and never captures the engine or its realtime render buffers.
@interface PairTestLevel : NSObject {
@public
    _Atomic(float) gain;
    _Atomic(bool) mutedSinceRender;
}
@end
@implementation PairTestLevel
@end

static const AudioObjectPropertyAddress outputChanges = {
    kAudioObjectPropertySelectorWildcard, OUTPUT, kAudioObjectPropertyElementMain
};

static BOOL refreshTestLevel(AudioDeviceID hole, PairTestLevel *level) {
    UInt32 muted = 0;
    Float32 scalar = 0, db = 0;
    BOOL valid = !readValue(hole, kAudioDevicePropertyMute, OUTPUT, &muted, sizeof(muted)) &&
                 !readValue(hole, kAudioDevicePropertyVolumeScalar, OUTPUT, &scalar, sizeof(scalar)) &&
                 !readValue(hole, kAudioDevicePropertyVolumeDecibels, OUTPUT, &db, sizeof(db)) &&
                 isfinite(scalar) && isfinite(db);
    float gain = valid && !muted && scalar > 0 ? powf(10, fminf(db, 0) / 20) : 0;
    if (!(gain > 0)) atomic_store(&level->mutedSinceRender, true);
    atomic_store_explicit(&level->gain, gain, memory_order_release);
    return valid;
}

@implementation PairEngine {
    AudioDeviceID _aggregate, _left, _right, _hole;
    AudioObjectID _tap;
    NSString *_tapUID;
    PairHardwareVolume *_hardwareVolume;
    AudioDeviceIOProcID _io;
    BOOL _running, _started;
    _Atomic(bool) _cancelled;
    NSString *_startupOutput, *_startupAlerts;
    BOOL _hasSnapshot;
    NSInteger _delayMilliseconds;
    double _channelBalanceDB;
    NSArray *_order;
    int _lease;
    RenderState *_state;
    PairTestLevel *_testLevel;
    AudioObjectPropertyListenerBlock _testLevelListener;
    dispatch_queue_t _testLevelQueue;
    mach_timebase_info_data_t _timebase;
}

+ (NSArray<NSDictionary *> *)outputDevices {
    NSData *data = arrayValue(SYSTEM, kAudioHardwarePropertyDevices, GLOBAL);
    const AudioDeviceID *ids = data.bytes;
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < data.length / sizeof(*ids); i++) {
        AudioDeviceID dev = ids[i];
        if (!uintValue(dev, kAudioDevicePropertyDeviceIsAlive)) continue;
        UInt32 kind = uintValue(dev, kAudioDevicePropertyTransportType);
        if (kind == kAudioDeviceTransportTypeAggregate) continue;
        NSString *uid = uidOf(dev), *name = objectValue(dev, kAudioObjectPropertyName);
        UInt32 channels = channelCount(dev, OUTPUT);
        if (!channels || !uid || !name || [uid isEqual:@"BlackHole2ch_UID"]) continue;
        BOOL bt = kind == kAudioDeviceTransportTypeBluetooth || kind == kAudioDeviceTransportTypeBluetoothLE;
        [out addObject:@{@"name":name, @"uid":uid, @"channels":@(channels), @"sampleRate":@(nominalRate(dev)), @"bluetooth":@(bt), @"usb":@(kind == kAudioDeviceTransportTypeUSB)}];
    }
    return out;
}
+ (BOOL)blackHoleAvailable { return blackHole() != 0; }
+ (void)recoverInterruptedRouting { (void)[self retryInterruptedRouting]; }
+ (NSString *)retryInterruptedRouting {
    int lease = acquireLease();
    if (lease < 0) return @"另一个双箱实例正在使用音频，请停止后重试。";
    NSString *issue = restoreRouting(NO);
    close(lease);
    return issue;
}
+ (NSString *)directTestIssueForDevice:(UInt32)device mode:(NSInteger)mode {
    if (mode < 1 || mode > 3 || !selectable(device) || !publicPair(uidOf(device)))
        return @"公共双箱设备不可用，请重新检查连接。";
    NSArray *members = validMembers(device, nil);
    UInt32 stereo[2] = {0};
    if (!members || readValue(device, kAudioDevicePropertyPreferredChannelsForStereo, OUTPUT, stereo, sizeof(stereo)))
        return @"聚合设备不完整，请重新检查两只音箱。";
    UInt32 boundary = 1 + channelCount(resolve(members[0]), OUTPUT);
    if (!((stereo[0] == 1 && stereo[1] == boundary) || (stereo[1] == 1 && stereo[0] == boundary)))
        return @"聚合设备声道对应错误，请重新配置左右声道。";
    for (int i = 0; i < 2; i++) {
        AudioDeviceID member = resolve(members[stereo[i] == 1 ? 0 : 1]);
        if ((mode & (1 << i)) && !usableTestEndpoint(member))
            return @"试听目标已静音、音量为零或状态不可用。";
    }
    return nil;
}
- (void)snapshotStartupDefaults {
    _startupOutput = uidOf(defaultFor(kAudioHardwarePropertyDefaultOutputDevice));
    _startupAlerts = uidOf(defaultFor(kAudioHardwarePropertyDefaultSystemOutputDevice));
    _hasSnapshot = YES;
}
- (void)cancelStartup { atomic_store(&_cancelled, true); }
- (instancetype)init {
    if ((self = [super init])) { _lease = -1; atomic_init(&_cancelled, false); mach_timebase_info(&_timebase); }
    return self;
}
- (BOOL)isRunning { return _running; }
- (BOOL)systemVolumeMode { return _running && _state->systemVolumeMode; }
- (uint64_t)leftSignalFrames { return _state ? atomic_load(&_state->leftSignalFrames) : 0; }
- (uint64_t)rightSignalFrames { return _state ? atomic_load(&_state->rightSignalFrames) : 0; }
- (double)channelBalanceDB { return _channelBalanceDB; }
- (void)setChannelBalanceDB:(double)value {
    if (isnan(value)) return;
    _channelBalanceDB = fmax(-12, fmin(12, value));
    if (_state) atomic_store_explicit(&_state->wantedBalance, balanceCut(_channelBalanceDB), memory_order_relaxed);
}
- (NSInteger)delayMilliseconds { return _delayMilliseconds; }
- (void)setDelayMilliseconds:(NSInteger)value {
    _delayMilliseconds = MIN(250, MAX(-250, value));
    if (_state && !_state->systemVolumeMode) atomic_store(&_state->wantedDelay, (int)llround(_delayMilliseconds * _state->rate / 1000.0));
}
- (BOOL)startWithLeftUID:(NSString *)leftUID rightUID:(NSString *)rightUID error:(NSError **)error {
    return [self startWithLeftUID:leftUID rightUID:rightUID systemVolume:NO error:error];
}
- (BOOL)startSystemVolumeWithLeftUID:(NSString *)leftUID rightUID:(NSString *)rightUID error:(NSError **)error {
    return [self startWithLeftUID:leftUID rightUID:rightUID systemVolume:YES error:error];
}
- (BOOL)startWithLeftUID:(NSString *)leftUID rightUID:(NSString *)rightUID systemVolume:(BOOL)systemVolume error:(NSError **)error {
    if (_running || _lease >= 0) return fail(error, @"请先停止当前播放，再更换音箱。");
    if (atomic_load(&_cancelled)) return fail(error, @"已取消启动。");
    if (!leftUID.length || !rightUID.length || [leftUID isEqual:rightUID]) return fail(error, @"请选择两台不同的音频输出设备。");
    _left = resolve(leftUID); _right = resolve(rightUID); _hole = blackHole();
    if (!_hole) return fail(error, @"系统未找到 BlackHole 2ch。");
    if (!_left || !_right || _left == _hole || _right == _hole ||
        !channelCount(_left, OUTPUT) || !channelCount(_right, OUTPUT)) return fail(error, @"所选音箱已离线，请刷新设备。");
    _lease = acquireLease();
    if (_lease < 0) return fail(error, @"另一个双箱立体声实例正在使用系统音频。");
    _recoveryIssue = restoreRouting(NO);
    if (_recoveryIssue) {
        close(_lease);
        _lease = -1;
        return fail(error, _recoveryIssue);
    }
    // Capture the user's defaults before any device preparation or permission prompt.
    AudioDeviceID originalDevice = defaultFor(kAudioHardwarePropertyDefaultOutputDevice);
    NSString *original = uidOf(originalDevice);
    AudioDeviceID alertsDevice = defaultFor(kAudioHardwarePropertyDefaultSystemOutputDevice);
    NSString *alerts = uidOf(alertsDevice);
    if (_hasSnapshot && (![_startupOutput isEqual:original] ||
                         ((_startupAlerts || alerts) && ![_startupAlerts isEqual:alerts]))) {
        [self stop];
        return fail(error, @"准备期间系统输出已更换，已取消启动。");
    }
    _hasSnapshot = NO;
    if (!original || atomic_load(&_cancelled)) {
        [self stop];
        return fail(error, original ? @"已取消启动。" : @"无法读取当前系统输出。");
    }
    NSArray *outputMembers = publicPair(original) ?
        objectValue(originalDevice, kAudioAggregateDevicePropertyFullSubDeviceList) : nil;
    NSArray *alertMembers = publicPair(alerts) ?
        objectValue(alertsDevice, kAudioAggregateDevicePropertyFullSubDeviceList) : nil;
    NSString *bhUID = uidOf(_hole);
    if (!bhUID) { [self stop]; return fail(error, @"BlackHole 2ch 已断开。"); }
    // The playback button chooses only lane mapping and delay. For Bluetooth,
    // keep gain in one place: both endpoints follow the Mac, fed by a pre-fader
    // tap. A profile change must never silently select post-fader loopback.
    BOOL leftBluetooth = bluetoothTransport(_left), rightBluetooth = bluetoothTransport(_right);
    BOOL physicalVolume = leftBluetooth && rightBluetooth;
    if (leftBluetooth != rightBluetooth ||
        (physicalVolume && (!musicStereoOutput(_left) || !musicStereoOutput(_right)))) {
        [self stop];
        return fail(error, @"请将两台蓝牙音箱都切换至立体声音乐模式。");
    }
    if (physicalVolume && alertsDevice && !alerts.length) {
        [self stop]; return fail(error, @"无法读取系统提示音输出，请检查声音设置。");
    }
    NSMutableDictionary *recovery = [@{@"virtual":bhUID} mutableCopy];
    if (physicalVolume) {
        Float64 clockRate = nominalRate(_left), rightRate = nominalRate(_right), sourceRate = nominalRate(_hole);
        if (!closeRate(clockRate, rightRate) || sourceRate <= 0) {
            [self stop]; return fail(error, @"两只蓝牙音箱的音乐采样率不同，或无法读取 BlackHole 的采样率。");
        }
        // A tap names its source stream rate, even when its aggregate calls us on
        // the physical clock. Match them before creating the tap to preserve pitch.
        if (!closeRate(sourceRate, clockRate)) {
            recovery[@"sourceRateBefore"] = @(sourceRate);
            recovery[@"sourceRateSet"] = @(clockRate);
            if (!setJournal(recovery) || !setAndWaitRate(_hole, clockRate)) {
                [self stop]; return fail(error, @"BlackHole 无法切换到与两只蓝牙音箱相同的采样率。");
            }
        }
    }
    _order = physicalVolume ? @[leftUID, rightUID] : @[bhUID, leftUID, rightUID];
    NSMutableArray *subdevices = [NSMutableArray array];
    for (NSString *uid in _order) {
        [subdevices addObject:@{@kAudioSubDeviceUIDKey:uid, @kAudioSubDeviceDriftCompensationKey:@(![uid isEqual:leftUID])}];
    }
    NSMutableDictionary *description = [@{
        @kAudioAggregateDeviceUIDKey:[@"com.jiayustudio.minitoo." stringByAppendingString:NSUUID.UUID.UUIDString],
        @kAudioAggregateDeviceNameKey:@"MiniToo 双箱播放", @kAudioAggregateDeviceMainSubDeviceKey:leftUID,
        @kAudioAggregateDeviceSubDeviceListKey:subdevices, @kAudioAggregateDeviceIsPrivateKey:@1,
        @kAudioAggregateDeviceIsStackedKey:@0
    } mutableCopy];
    if (physicalVolume) {
        if (@available(macOS 14.2,*)) {
            CATapDescription *source = [[CATapDescription alloc] initExcludingProcesses:@[] andDeviceUID:bhUID withStream:0];
            source.name = @"MiniToo 蓝牙双箱系统音频";
            source.privateTap = YES;
            source.muteBehavior = CATapUnmuted;
            OSStatus tapStatus = AudioHardwareCreateProcessTap(source, &_tap);
            if (tapStatus || !_tap) {
                [self stop];
                return fail(error, explain(@"无法读取系统播放音频。请在「隐私与安全性」中允许本 App 录制系统音频后重试", tapStatus));
            }
            AudioStreamBasicDescription tapFormat = {0};
            if (readValue(_tap, kAudioTapPropertyFormat, GLOBAL, &tapFormat, sizeof(tapFormat)) ||
                tapFormat.mChannelsPerFrame != 2 || tapFormat.mFormatID != kAudioFormatLinearPCM ||
                !(tapFormat.mFormatFlags & kAudioFormatFlagIsFloat) || tapFormat.mBitsPerChannel != 32 ||
                !closeRate(tapFormat.mSampleRate, nominalRate(_left))) {
                [self stop]; return fail(error, @"BlackHole 输出流 0 的立体声采集格式不可用。");
            }
            _tapUID = source.UUID.UUIDString;
            description[@kAudioAggregateDeviceTapListKey] = @[@{@kAudioSubTapUIDKey:_tapUID, @kAudioSubTapDriftCompensationKey:@YES}];
            // Start even while BlackHole is idle: only switch defaults after the IOProc is ready.
            description[@kAudioAggregateDeviceTapAutoStartKey] = @NO;
            _hardwareVolume = [[PairHardwareVolume alloc] initWithMaster:_hole left:_left right:_right];
            _hardwareVolume.continuingDirectPair = [original hasPrefix:@"com.jiayustudio.minitoo.midi.bt."] &&
                outputMembers.count == 2 && [outputMembers containsObject:leftUID] &&
                [outputMembers containsObject:rightUID] && validMembers(originalDevice, outputMembers) != nil;
        } else {
            [self stop]; return fail(error, @"蓝牙双箱硬件音量联动需要 macOS 14.2 或更新版本。");
        }
    }
    if (atomic_load(&_cancelled)) { [self stop]; return fail(error, @"已取消启动。"); }
    OSStatus status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)description, &_aggregate);
    if (status) { [self stop]; return fail(error, explain(@"无法建立双箱同步设备", status)); }
    _state = calloc(1, sizeof(RenderState));
    if (!_state) { [self stop]; return fail(error, @"无法分配音频缓冲区。"); }
    _state->systemVolumeMode = systemVolume;
    atomic_init(&_state->preparing, true);
    _state->cancelled = &_cancelled;
    if (physicalVolume) {
        _state->hardwareAudible = [_hardwareVolume audibleFlag];
        _state->mutedSinceRender = [_hardwareVolume silencedFlag];
        if (!_state->hardwareAudible || !_state->mutedSinceRender) { [self stop]; return fail(error, @"无法取得蓝牙音箱音量状态。"); }
    } else {
        PairTestLevel *level = [PairTestLevel new];
        AudioDeviceID hole = _hole;
        _testLevel = level;
        _state->testGain = &level->gain;
        _state->mutedSinceRender = &level->mutedSinceRender;
        _testLevelQueue = dispatch_queue_create("com.jiayustudio.minitoo.test-volume", DISPATCH_QUEUE_SERIAL);
        _testLevelListener = ^(UInt32 count, const AudioObjectPropertyAddress changes[]) {
            for (UInt32 i = 0; i < count; i++) {
                UInt32 selector = changes[i].mSelector;
                if (selector == kAudioDevicePropertyMute || selector == kAudioDevicePropertyVolumeScalar ||
                    selector == kAudioDevicePropertyVolumeDecibels) {
                    refreshTestLevel(hole, level);
                    break;
                }
            }
        };
        OSStatus listenerStatus = AudioObjectAddPropertyListenerBlock(hole, &outputChanges, _testLevelQueue, _testLevelListener);
        if (listenerStatus) _testLevelListener = nil;
        if (listenerStatus || !refreshTestLevel(hole, level)) {
            [self stop]; return fail(error, @"无法读取 BlackHole 的系统音量或静音状态。");
        }
    }
    BOOL ready = NO;
    for (int attempt = 0; attempt < 60; attempt++) {
        if (atomic_load(&_cancelled)) { [self stop]; return fail(error, @"已取消启动。"); }
        BOOL tapReady = !_tap || ([objectValue(_aggregate, kAudioAggregateDevicePropertyTapList) isEqual:@[_tapUID]] &&
                                  [objectValue(_aggregate, kAudioAggregateDevicePropertyMainSubDevice) isEqual:leftUID]);
        if (tapReady && activeComposition(_aggregate, _order) && configureRender(_state, _aggregate, _hole, _left, _right)) {
            ready = YES; break;
        }
        [NSThread sleepForTimeInterval:.035];
    }
    if (!ready) { [self stop]; return fail(error, @"双箱音频通道暂未就绪。请检查两台音箱均为立体声输出，且可使用相同采样率。"); }
    _state->capacity = (UInt32)ceil(_state->rate * .25) + 1;
    _state->pulseFrames = (UInt32)llround(_state->rate * .075);
    _state->beatFrames = (UInt32)llround(_state->rate * .45);
    _state->ringL = calloc(_state->capacity, sizeof(float));
    _state->ringR = calloc(_state->capacity, sizeof(float));
    _state->pulse = calloc(_state->pulseFrames, sizeof(float));
    if (!_state->ringL || !_state->ringR || !_state->pulse) { [self stop]; return fail(error, @"无法分配延迟缓冲区。"); }
    for (UInt32 f = 0; f < _state->pulseFrames; f++) {
        double t = f / _state->rate;
        double env = fmin(1, fmin(t * 180, (_state->pulseFrames - f - 1) * 80 / _state->rate));
        _state->pulse[f] = (float)(.063 * env * sin(2 * M_PI * 660 * t));
    }
    initializeBalance(_state, _channelBalanceDB);
    self.delayMilliseconds = _delayMilliseconds;
    _state->previousDelay = atomic_load(&_state->wantedDelay);
    status = AudioDeviceCreateIOProcID(_aggregate, render, _state, &_io);
    if (status) { [self stop]; return fail(error, explain(@"无法注册音频回调", status)); }
    if (atomic_load(&_cancelled)) { [self stop]; return fail(error, @"已取消启动。"); }
    status = AudioDeviceStart(_aggregate, _io);
    if (status) { [self stop]; return fail(error, explain(@"无法启动两个音箱", status)); }
    _started = YES;
    for (int i = 0; i < 70 && !atomic_load(&_state->lastRender) && !atomic_load(&_cancelled); i++)
        [NSThread sleepForTimeInterval:.025];
    if (atomic_load(&_cancelled)) { [self stop]; return fail(error, @"已取消启动。"); }
    if (!atomic_load(&_state->lastRender)) {
        [self stop];
        if (physicalVolume) return fail(error, @"双箱系统音频采集未就绪。请检查两只蓝牙音箱，并在「隐私与安全性」允许本 App 录制系统音频。");
        return fail(error, systemVolume ? @"双箱音频回调未就绪。请检查 BlackHole 与两台音箱的连接。"
                                        : @"双箱音频回调未就绪。请检查蓝牙连接和麦克风输入权限后重试。");
    }
    BOOL followAlerts = (physicalVolume || systemVolume) &&
                        routeAlertsWithPair(alerts, original, leftUID, rightUID, alertMembers);
    if (![uidOf(defaultFor(kAudioHardwarePropertyDefaultOutputDevice)) isEqual:original] ||
        (followAlerts && ![uidOf(defaultFor(kAudioHardwarePropertyDefaultSystemOutputDevice)) isEqual:alerts])) {
        [self stop];
        return fail(error, @"准备期间系统输出已更换，已取消启动。");
    }
    recovery[@"output"] = original;
    if (outputMembers) recovery[@"outputMembers"] = outputMembers;
    if (physicalVolume) recovery[@"hardwarePair"] = @[leftUID, rightUID];
    // Only journal a selector we actually intend to change. In particular,
    // USB compatibility playback never owns the user's alert output.
    if (followAlerts && ![alerts isEqual:bhUID]) {
        // macOS can move alerts automatically with the media default. Journal
        // both before changing either, so a rollback covers that case as well.
        recovery[@"alerts"] = alerts;
        if (alertMembers) recovery[@"alertMembers"] = alertMembers;
    }
    if (!setJournal(recovery)) {
        [self stop]; return fail(error, @"无法保存系统输出的恢复记录。");
    }
    if (![original isEqual:bhUID]) {
        if (atomic_load(&_cancelled) || ![uidOf(defaultFor(kAudioHardwarePropertyDefaultOutputDevice)) isEqual:original]) {
            [self stop]; return fail(error, @"已取消启动或系统输出已更换。");
        }
        status = setDefault(kAudioHardwarePropertyDefaultOutputDevice, _hole);
        if (status || !waitDefault(kAudioHardwarePropertyDefaultOutputDevice, _hole)) {
            [self stop]; return fail(error, explain(@"切换系统播放源失败", status));
        }
    }
    if (followAlerts && ![alerts isEqual:bhUID] && defaultFor(kAudioHardwarePropertyDefaultSystemOutputDevice) != _hole) {
        if (atomic_load(&_cancelled) ||
            ![uidOf(defaultFor(kAudioHardwarePropertyDefaultSystemOutputDevice)) isEqual:alerts]) {
            [self stop]; return fail(error, @"已取消启动或提示音输出已更换。");
        }
        status = setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, _hole);
        if (status || !waitDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, _hole)) {
            [self stop]; return fail(error, explain(@"切换系统提示音输出失败", status));
        }
    }
    if (atomic_load(&_cancelled) || defaultFor(kAudioHardwarePropertyDefaultOutputDevice) != _hole ||
        (physicalVolume && alertsBypassBluetoothPair(_hole, _order))) {
        [self stop]; return fail(error, @"已取消启动或系统输出已更换。");
    }
    if (_hardwareVolume && ![_hardwareVolume start:error]) { [self stop]; return NO; }
    if (atomic_load(&_cancelled) || defaultFor(kAudioHardwarePropertyDefaultOutputDevice) != _hole ||
        (physicalVolume && alertsBypassBluetoothPair(_hole, _order))) {
        [self stop]; return fail(error, @"已取消启动或系统输出已更换。");
    }
    _running = YES;
    atomic_store(&_state->preparing, false);
    return YES;
}
- (void)playTest:(NSInteger)mode { (void)[self requestTest:mode error:NULL]; }
- (BOOL)requestTest:(NSInteger)mode error:(NSError **)error {
    if (!_running || mode < 1 || mode > 3) return fail(error, @"试听未就绪。");
    NSString *issue = [self healthIssue];
    if (issue) return fail(error, issue);
    if ((_testLevel && (!refreshTestLevel(_hole, _testLevel) || !(atomic_load(&_testLevel->gain) > 0))) ||
        (_hardwareVolume && (![_hardwareVolume audible] || !usableTestEndpoint(_hole))) ||
        ((mode & 1) && !usableTestEndpoint(_left)) || ((mode & 2) && !usableTestEndpoint(_right)))
        return fail(error, @"试听目标已静音、音量为零或状态不可用。");
    atomic_store(&_state->requestedTest, (int)mode);
    return YES;
}
- (NSString *)healthIssue {
    if (!_running) return nil;
    NSString *volumeIssue = [_hardwareVolume healthIssue];
    if (volumeIssue) return volumeIssue;
    if (!uintValue(_left, kAudioDevicePropertyDeviceIsAlive) || !uintValue(_right, kAudioDevicePropertyDeviceIsAlive) ||
        !activeComposition(_aggregate, _order)) return @"音箱已断开，双箱播放已停止。";
    if (defaultFor(kAudioHardwarePropertyDefaultOutputDevice) != _hole) return @"系统播放输出已更换，双箱播放已停止。";
    if (_tap && alertsBypassBluetoothPair(_hole, _order))
        return @"提示音已改为直出音箱，双箱播放已停止。";
    if (_tap && (!closeRate(nominalRate(_hole), _state->rate) ||
                 !closeRate(nominalRate(_left), _state->rate) || !closeRate(nominalRate(_right), _state->rate)))
        return @"系统音频与蓝牙音箱的采样率已变化，请重新开启双箱播放。";
    if (fabs(nominalRate(_aggregate) - _state->rate) > 1 || atomic_load(&_state->invalidBuffers)) return @"音频格式已变化，请重新开始双箱播放。";
    uint64_t last = atomic_load(&_state->lastRender);
    double seconds = (double)(mach_absolute_time() - last) * _timebase.numer / _timebase.denom / 1e9;
    if (seconds > 2.0) return @"音频回调已中断，请检查音箱连接。";
    return nil;
}
- (void)stop {
    _running = NO;
    if (_started && _aggregate && _io) AudioDeviceStop(_aggregate, _io);
    _started = NO;
    if (_io && _aggregate) AudioDeviceDestroyIOProcID(_aggregate, _io);
    _io = NULL;
    if (_aggregate) AudioHardwareDestroyAggregateDevice(_aggregate);
    _aggregate = 0;
    if (_tap) {
        if (@available(macOS 14.2,*)) AudioHardwareDestroyProcessTap(_tap);
        _tap = 0;
    }
    _tapUID = nil;
    BOOL unsafe = _hardwareVolume.unsafeToRestore;
    [_hardwareVolume stop];
    unsafe = unsafe || _hardwareVolume.unsafeToRestore;
    _hardwareVolume = nil;
    if (_lease >= 0) _recoveryIssue = restoreRouting(unsafe);
    if (_state) {
        free(_state->ringL); free(_state->ringR); free(_state->pulse); free(_state);
        _state = NULL;
    }
    if (_testLevelListener) AudioObjectRemovePropertyListenerBlock(_hole, &outputChanges, _testLevelQueue, _testLevelListener);
    _testLevelListener = nil;
    _testLevelQueue = nil;
    _testLevel = nil;
    _order = nil;
    if (_lease >= 0) { close(_lease); _lease = -1; }
}
- (void)dealloc { [self stop]; }
@end
