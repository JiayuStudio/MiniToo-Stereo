// No hardware or real key events. Replay only system sound messages in memory.
#import <AppKit/AppKit.h>
#import "DirectVolume.h"
#include <assert.h>
static BOOL muted;
static float level;
static AudioDeviceID selectedDevice = 900;
static unsigned writes;
@implementation DirectVolume
+ (NSNumber *)levelForDevice:(AudioDeviceID)device muted:(BOOL *)flag {
    if (device != 900) return nil;
    @synchronized(self) { *flag = muted; return @(level); }
}
+ (BOOL)setLevel:(float)gain muted:(BOOL)mute device:(AudioDeviceID)device error:(NSError **)error {
    assert(device == 900);
    @synchronized(self) { level = gain; muted = mute; writes++; }
    return YES;
}
@end
#define AudioObjectGetPropertyData(object,a,q,p,n,d) ((*(AudioDeviceID *)(d) = selectedDevice), noErr)
#import "DirectKeys.m"
static BOOL simulate(int key, int flags) {
    NSEvent *event = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint
                       modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                       subtype:NX_SUBTYPE_AUX_CONTROL_BUTTONS data1:(key<<16)|flags data2:0];
    return [DirectVolume handleSoundEvent:event];
}
static void waitUntilIdle(void) {
    for (int i=0; i<100 && writing; ++i)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(!writing);
}
int main(void) {
    @autoreleasepool {
        level = .125;
        assert(!simulate(NX_KEYTYPE_SOUND_UP, NX_KEYUP << 8));
        assert(!simulate(NX_KEYTYPE_PLAY, NX_KEYDOWN << 8));
        assert(!simulate(NX_KEYTYPE_MUTE, (NX_KEYDOWN << 8) | 1));
        assert(writes == 0);
        for (int n=0; n<5;n++) assert(simulate(NX_KEYTYPE_SOUND_UP, NX_KEYDOWN << 8));
        for (int n=0; n<2;n++) assert(simulate(NX_KEYTYPE_SOUND_DOWN, NX_KEYDOWN << 8));
        waitUntilIdle();
        assert(writes <= 2 && level == .3125f && !muted);
        assert(simulate(NX_KEYTYPE_MUTE, NX_KEYDOWN << 8)); waitUntilIdle();
        assert(muted && level == .3125f);
        assert(simulate(NX_KEYTYPE_SOUND_UP, NX_KEYDOWN << 8)); waitUntilIdle();
        assert(!muted && level == .3125f);
        for (int n=0; n<9;n++) [DirectVolume adjustSound:NX_KEYTYPE_SOUND_DOWN fine:NO];
        waitUntilIdle();
        assert(level == 0 && muted);
        [DirectVolume adjustSound:NX_KEYTYPE_SOUND_UP fine:YES]; waitUntilIdle();
        assert(!muted && level == .015625f);
        selectedDevice = 901;
        assert(!simulate(NX_KEYTYPE_SOUND_UP, NX_KEYDOWN << 8));
        puts("PASS: direct sound event decoding, coalescing, bounds, mute, fine volume and change of output.");
    }
}
