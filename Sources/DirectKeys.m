#import "DirectVolume.h"
#import <AppKit/AppKit.h>
#import <IOKit/hidsystem/ev_keymap.h>
#import <IOKit/hidsystem/IOLLEvent.h>

// Direct playback has no system slider. Observe the three system-defined
// sound controls only. No text/key-down monitor or input permission is used.
static AudioDeviceID mediaDevice(void) {
    AudioDeviceID device = 0;
    AudioObjectPropertyAddress a = { kAudioHardwarePropertyDefaultOutputDevice,
                                     kAudioObjectPropertyScopeGlobal, 0 };
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &device)) return 0;
    return device;
}

// Owned by the main queue. A slider burst can have at most one write in
// progress plus its latest target. Never enqueue a backlog of past levels.
typedef struct { AudioDeviceID device; float level; BOOL muted; } DirectTarget;
static DirectTarget latest;
static void (^pendingCompletion)(NSError *);
static uint64_t sequence;
static BOOL writing;

@implementation DirectVolume (Keys)
+ (void)sendLatest {
    DirectTarget target = latest;
    uint64_t serial = sequence;
    writing = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL ok = [DirectVolume setLevel:target.level muted:target.muted device:target.device error:&error];
        if (!ok && !error)
            error = [NSError errorWithDomain:@"MiniToo.Volume" code:10
                                    userInfo:@{NSLocalizedDescriptionKey:@"未能确认直连双箱音量。"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sequence != serial) {
                [DirectVolume sendLatest];
                return;
            }
            writing = NO;
            void (^done)(NSError *) = pendingCompletion;
            pendingCompletion = nil;
            if (done) done(error);
        });
    });
}
+ (void)submitLevel:(float)level muted:(BOOL)muted device:(AudioDeviceID)device
         completion:(void (^)(NSError *))completion {
    NSAssert(NSThread.isMainThread, @"Submit from main queue");
    latest = (DirectTarget){device,level,muted};
    pendingCompletion = [completion copy];
    sequence++;
    if (!writing) [self sendLatest];
}
+ (BOOL)adjustSound:(NSInteger)key fine:(BOOL)fine {
    if (key != NX_KEYTYPE_SOUND_UP && key != NX_KEYTYPE_SOUND_DOWN && key != NX_KEYTYPE_MUTE) return NO;
    AudioDeviceID d = mediaDevice();
    BOOL muted = NO;
    NSNumber *current = d ? [self levelForDevice:d muted:&muted] : nil;
    if (!current) return NO;
    float v = current.floatValue;
    if (writing && latest.device == d) { v = latest.level; muted = latest.muted; }
    float step = fine ? 1.f/64 : 1.f/16;
    if (key == NX_KEYTYPE_MUTE) {
        muted = !muted;
        if (!muted && v == 0) v = step;
    } else if (key == NX_KEYTYPE_SOUND_DOWN) {
        v = fmaxf(0,v-step);
        muted = muted || v == 0;
    } else {
        if (!muted || v == 0) v = fminf(1,v+step);
        muted = NO;
    }
    [self submitLevel:v muted:muted device:d completion:^(NSError *issue) {
        if (issue) NSLog(@"双箱音量：%@",issue.localizedDescription);
    }];
    return YES;
}
+ (BOOL)handleSoundEvent:(NSEvent *)event {
    if (event.type != NSEventTypeSystemDefined || event.subtype != NX_SUBTYPE_AUX_CONTROL_BUTTONS) return NO;
    NSUInteger data = (NSUInteger)event.data1;
    NSInteger key = (data >> 16) & 0xffff;
    if (((data >> 8) & 0xff) != NX_KEYDOWN || (key == NX_KEYTYPE_MUTE && (data & 1))) return NO;
    NSEventModifierFlags mods = event.modifierFlags;
    if ((mods & NSEventModifierFlagOption) && !(mods & NSEventModifierFlagShift)) return NO;
    return [self adjustSound:key fine:(mods & NSEventModifierFlagOption) != 0];
}
+ (void)adjustMenu:(NSMenuItem *)item { [self adjustSound:item.tag fine:NO]; }
+ (BOOL)validateMenuItem:(NSMenuItem *)item {
    BOOL mute = NO;
    return [self levelForDevice:mediaDevice() muted:&mute] != nil;
}
+ (void)installVolumeKeySupport {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskSystemDefined handler:^(NSEvent *event) {
            [DirectVolume handleSoundEvent:event];
        }];
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskSystemDefined handler:^NSEvent *(NSEvent *event) {
            return [DirectVolume handleSoundEvent:event] ? nil : event;
        }];
    });
}
@end
