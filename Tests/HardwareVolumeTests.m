// Isolated control-plane test. Every HAL call in the production source is replaced here.
// The test executable links Foundation only and has no connection to audio hardware.
#import <AudioToolbox/AudioHardwareService.h>
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#import <math.h>

typedef struct {
    Float32 vol;
    UInt32 mute;
} TestState;
static TestState state[4];
static NSMutableArray<NSDictionary *> *listeners;
static UInt32 ignoreVolumeOn, failMuteOn;
static BOOL delayMaster;
static unsigned virtualVolumeWrites, speakerWrites[4], dropNextWrite;
static dispatch_queue_t controlQueue;

static OSStatus testRead(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qsz, const void *q,
                         UInt32 *size, void *value) {
    if (d < 1 || d > 3)
        return -1;
    switch (a->mSelector) {
    case kAudioDevicePropertyDeviceUID: {
        NSString *ids[] = {@"", @"BlackHole2ch_UID", @"test-left", @"test-right"};
        *(CFTypeRef *)value = CFBridgingRetain(ids[d]);
        *size = sizeof(CFTypeRef);
        return 0;
    }
    case kAudioDevicePropertyTransportType:
        *(UInt32 *)value = d == 1 ? kAudioDeviceTransportTypeVirtual : kAudioDeviceTransportTypeBluetooth;
        return 0;
    case kAudioHardwareServiceDeviceProperty_VirtualMainVolume:
        *(Float32 *)value = state[d].vol;
        return 0;
    case kAudioDevicePropertyMute:
        *(UInt32 *)value = state[d].mute;
        return 0;
    default:
        return -1;
    }
}
static OSStatus testWrite(AudioObjectID d, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q,
                          UInt32 size, const void *value) {
    if (a->mSelector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
        Float32 requested = *(const Float32 *)value;
        if (d == 1) virtualVolumeWrites++;
        else speakerWrites[d]++;
        if (d == dropNextWrite) {
            dropNextWrite = 0;
            return 0;
        }
        if (d == 1 && delayMaster) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), controlQueue, ^{
              state[1].vol = requested;
            });
        } else if (d != ignoreVolumeOn) {
            state[d].vol = d == 1 ? requested : roundf(requested * 127) / 127;
        }
        return 0;
    }
    if (a->mSelector == kAudioDevicePropertyMute) {
        if (d == failMuteOn)
            return -1;
        state[d].mute = *(const UInt32 *)value;
        return 0;
    }
    return -1;
}
static Boolean testHas(AudioObjectID d, const AudioObjectPropertyAddress *a) {
    return a->mSelector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume ||
           a->mSelector == kAudioDevicePropertyMute;
}
static OSStatus testSettable(AudioObjectID d, const AudioObjectPropertyAddress *a, Boolean *settable) {
    *settable = testHas(d, a);
    return 0;
}
static OSStatus testListen(AudioObjectID d, const AudioObjectPropertyAddress *a, dispatch_queue_t queue,
                           AudioObjectPropertyListenerBlock action) {
    controlQueue = queue;
    [listeners addObject:@{@"id" : @(d), @"sel" : @(a->mSelector), @"block" : [action copy]}];
    return 0;
}
static OSStatus testUnlisten(AudioObjectID d, const AudioObjectPropertyAddress *a, dispatch_queue_t queue,
                             AudioObjectPropertyListenerBlock action) {
    for (NSDictionary *entry in [listeners copy])
        if ([entry[@"id"] unsignedIntValue] == d && [entry[@"sel"] unsignedIntValue] == a->mSelector &&
            entry[@"block"] == action)
            [listeners removeObject:entry];
    return 0;
}
#define AudioObjectGetPropertyData testRead
#define AudioObjectSetPropertyData testWrite
#define AudioObjectHasProperty testHas
#define AudioObjectIsPropertySettable testSettable
#define AudioObjectAddPropertyListenerBlock testListen
#define AudioObjectRemovePropertyListenerBlock testUnlisten
#import "../Sources/PairHardwareVolume.m"
static void require(BOOL ok, const char *reason) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", reason);
        exit(1);
    }
}
static void changed(unsigned id, Float32 value, UInt32 mute) {
    dispatch_sync(controlQueue, ^{
      state[id] = (TestState){value, mute};
      for (NSDictionary *entry in listeners) {
          if ([entry[@"id"] unsignedIntValue] == id &&
              [entry[@"sel"] unsignedIntValue] == kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
              AudioObjectPropertyListenerBlock block = entry[@"block"];
              AudioObjectPropertyAddress a = mainVolume();
              block(1, &a);
              break;
          }
      }
    });
}
static void master(Float32 value, UInt32 mute) { changed(1, value, mute); }
static void settled(PairHardwareVolume *v) {
    [NSThread sleepForTimeInterval:.15];
    require(!v.healthIssue, "ordinary hardware controls cannot fail the route");
}
int main(void) {
    @autoreleasepool {
        listeners = [NSMutableArray array];
        PairHardwareVolume *v = [[PairHardwareVolume alloc] initWithMaster:1 left:2 right:3];
        const _Atomic(bool) *gate = v.audibleFlag;
        state[1] = (TestState){.85f, 0};
        state[2] = (TestState){.6f, 0};
        state[3] = (TestState){.4f, 1};
        NSError *error = nil;
        require([v start:&error], "safe muted startup");
        require(fabsf(state[1].vol - .4f) < 1e-6 && state[2].vol <= .6f && state[3].vol == .4f,
                "start takes floor, never raises physical devices");
        require(!atomic_load(gate) && state[1].mute && state[2].mute && state[3].mute,
                "preserve user's hardware mute");
        master(.4f, 0);
        require(atomic_load(gate) && !state[2].mute && !state[3].mute, "explicit master unmute");
        master(.76f, 0);
        require(atomic_load(gate) && fabsf(state[2].vol - .76f) < .008f && state[2].vol == state[3].vol,
                "synchronized quantized receiver levels");
        Float32 previousLeft = state[2].vol;
        master(.59f, 0);
        changed(2, previousLeft, 0);
        settled(v);
        require(atomic_load(gate) && fabsf(state[1].vol - .59f) < .001f && state[2].vol == state[3].vol,
                "late higher receiver echo cannot undo a Mac reduction");
        unsigned priorMasterWrites = virtualVolumeWrites;
        unsigned priorRightWrites = speakerWrites[3];
        changed(2, .30f, 0);
        require(atomic_load(gate), "isolated report should not blank both channels");
        settled(v);
        require(atomic_load(gate) && state[1].vol == .59f && state[2].vol == state[3].vol &&
                priorRightWrites == speakerWrites[3], "lower report is not a Mac command, good side untouched");
        changed(3, .63f, 0);
        settled(v);
        require(atomic_load(gate) && state[1].vol == .59f && state[2].vol == state[3].vol,
                "higher report is not a Mac command");
        changed(2, .52f, 0);
        changed(3, .41f, 0);
        settled(v);
        require(atomic_load(gate) && state[1].vol == .59f && state[2].vol == state[3].vol &&
                virtualVolumeWrites == priorMasterWrites, "two reports cannot write back a new slider value");
        delayMaster = YES;
        changed(2, 0, 0);
        require(!v.audible, "hardware zero closes the gate immediately");
        settled(v);
        require(!v.audible && !state[1].vol && !state[3].vol, "delayed Mac zero acknowledgment");
        delayMaster = NO;
        master(.59f, 0);
        changed(3, state[3].vol, 1);
        settled(v);
        require(!atomic_load(gate) && state[1].mute && state[2].mute, "hardware mute writes back to both");
        changed(3, state[3].vol, 0);
        settled(v);
        require(!atomic_load(gate) && state[1].mute && state[3].mute, "ordinary receiver event preserves mute");
        master(.76f, 0);
        changed(2, .22f, 0);
        master(.51f, 0);
        settled(v);
        require(atomic_load(gate) && fabsf(state[1].vol-.51f)<.001f && fabsf(state[2].vol-.51f)<.008f,
                "Mac change supersedes uncommitted receiver changes");
        master(.76f, 1);
        require(!atomic_load(gate) && state[2].mute && state[3].mute, "gate and hardware mute");
        atomic_store(v.silencedFlag, false);
        master(.76f, 0);
        master(.76f, 1);
        master(.76f, 0);
        require(atomic_load(gate) && atomic_exchange(v.silencedFlag,false), "fast mute cancels a queued tone");
        master(0, 0);
        require(!atomic_load(gate) && state[2].vol == 0 && state[3].vol == 0, "zero must really reach both");
        changed(3, .76f, 0);
        settled(v);
        require(!atomic_load(gate) && state[1].vol==0 && state[3].vol==0, "stale echo cannot undo zero");
        [v stop];
        require(!atomic_load(gate) && !listeners.count,
                "stop removes listeners and disables stable gate storage");
        state[1] = (TestState){0, 0};
        state[2] = (TestState){.9f, 0};
        state[3] = (TestState){.7f, 0};
        require([v start:&error] && !atomic_load(gate) && state[2].vol == 0 && state[3].vol == 0,
                "restart at zero does not resurrect old loudness");
        master(.25f, 0);
        require(atomic_load(gate), "explicit raise after zero");
        ignoreVolumeOn = 2;
        master(.65f, 0);
        require(!atomic_load(gate) && state[2].vol < .3f && state[3].vol > .6f,
                "no PCM while left endpoint has not acknowledged");
        [NSThread sleepForTimeInterval:1.0];
        require(!atomic_load(gate) && v.healthIssue.length,
                "timeout reports asymmetric hardware and stays silent");
        ignoreVolumeOn = 0;
        require(!v.unsafeToRestore && state[2].mute && state[3].mute && state[3].vol <= .25f + speakerTolerance,
                "after timeout, both devices are muted at a conservative level");
        [v stop];
        require([v start:&error] && !atomic_load(gate), "mute preserved through restart");
        master(.5f, 0);
        require(atomic_load(gate) && !v.healthIssue, "explicit recovery after failed ACK");
        failMuteOn = 3;
        master(.5f, 1);
        require(!atomic_load(gate) && v.healthIssue.length, "hardware rejection keeps both sides gated");
        [v stop];
        failMuteOn = 0;
        require(gate == v.audibleFlag && !atomic_load(gate) && !listeners.count, "fixed-lifetime RT gate");
        puts("PASS: startup floor/mute, Mac ownership, feedback isolation, zero & mute, delayed ACK, failure and teardown.");

        // Replay the values observed before the upgrade. These are isolated
        // virtual endpoints, including the 93.75% test. Never sent to hardware.
        state[1] = (TestState){.9375f, 0};
        state[2] = state[3] = (TestState){.108912f, 0};
        require([v start:&error] && state[1].vol == .108912f, "no high stale starting value on hardware");
        priorMasterWrites = virtualVolumeWrites;
        Float32 sweep[] = {.225026f, .241614f, .382609f, .552633f, .818035f, .614836f, .9375f};
        for (int k=0; k<sizeof(sweep)/sizeof(sweep[0]); k++) master(sweep[k], 0);
        changed(2, .108912f, 0);
        settled(v);
        require(state[1].vol == .9375f && MiniTooLevelsAligned(state[1].vol,state[2].vol,state[3].vol),
                "single old low cannot reset Mac");
        [NSThread sleepForTimeInterval:.45];
        changed(2, .108912f, 0);
        changed(3, .108912f, 0);
        settled(v);
        require(state[1].vol == .9375f && MiniTooLevelsAligned(state[1].vol,state[2].vol,state[3].vol),
                "two delayed low reports cannot reset Mac");
        master(.108912f, 0);
        [NSThread sleepForTimeInterval:.45];
        dispatch_sync(controlQueue, ^{ state[3].vol = .9375f; });
        require(!v.healthIssue, "missed notification detected by heartbeat");
        settled(v);
        require(state[1].vol == .108912f && MiniTooLevelsAligned(state[1].vol,state[2].vol,state[3].vol)
                && virtualVolumeWrites == priorMasterWrites, "old high cannot undo lower user setting");
        puts("PASS: field sweep 10.8912 to 93.75, stale lower & higher on either/both sides, missed notification.");
        dropNextWrite = 2;
        master(.375f, 0);
        require(!v.audible, "guard while recovering a dropped write");
        [NSThread sleepForTimeInterval:.35];
        require(!v.healthIssue && v.audible && MiniTooLevelsAligned(.375f,state[2].vol,state[3].vol),
                "automatic retry of dropped left volume");
        master(.25f, 0);
        changed(2,.108912f,0);
        master(.3125f,0);
        settled(v);
        require(state[1].vol == .3125f && MiniTooLevelsAligned(.3125f,state[2].vol,state[3].vol),
                "Mac command supersedes a scheduled feedback check");
        master(.625f,0);
        [v stop];
        for (int i=0; i<5; i++) {
            require([v start:&error] && state[1].vol == .625f && v.audible, "no rounding creep on restarts");
            [v stop];
        }
        require(!listeners.count, "clean teardown after restart");
        puts("PASS: dropped-write recovery, newest Mac command wins, five restarts without rounding drift.");
        state[1] = (TestState){.108912f,0};
        state[2] = state[3] = (TestState){.3125f,0};
        v.continuingDirectPair = YES;
        require([v start:&error] && state[1].vol == .3125f && v.audible,
                "inactive virtual fader must not reset the active speaker pair");
        [v stop];
        state[1] = (TestState){0,0};
        require([v start:&error] && !v.audible && !state[1].vol && !state[2].vol && !state[3].vol,
                "direct transition preserves zero");
        [v stop];
        puts("PASS: direct to linked mode keeps matched level, silent floor protected.");
    }
}
