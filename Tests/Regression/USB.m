// Offline regression. No system defaults, clock wait, USB registry, Core Audio I/O or playback.
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CommonCrypto/CommonDigest.h>
#import <math.h>
#define Global kAudioObjectPropertyScopeGlobal
#define Out kAudioObjectPropertyScopeOutput
#define System kAudioObjectSystemObject
#define NSUserDefaults StubDefaults
@interface StubDefaults : NSObject
@property(strong) NSMutableDictionary *data;
+ (instancetype)standardUserDefaults;
- (void)setObject:(id)obj forKey:(NSString *)k;
- (void)setBool:(BOOL)x forKey:(NSString *)k;
- (NSDictionary *)dictionaryForKey:(NSString *)k;
@end
@implementation StubDefaults
+ (instancetype)standardUserDefaults {
    static StubDefaults *s;
    if (!s) {
        s = [self new];
        s.data = [NSMutableDictionary dictionary];
    }
    return s;
}
- (void)setObject:(id)obj forKey:(NSString *)k {
    self.data[k] = obj;
}
- (void)setBool:(BOOL)x forKey:(NSString *)k {
    self.data[k] = @(x);
}
- (NSDictionary *)dictionaryForKey:(NSString *)k {
    return self.data[k];
}
@end

@interface MIDIPair : NSObject
+ (NSArray<NSString *> *)preferredUSBRolesForUIDs:(NSArray<NSString *> *)uids;
@end

static NSString *LeftKey = @"left", *RightKey = @"right";
@interface Selection : NSObject
@property(copy) NSString *leftUID, *rightUID, *lastIssue, *linkedLeft, *linkedRight, *screenStatus;
@property BOOL wired;
@property(strong) NSArray *devices;
@end
@implementation Selection
#include "Assignments.inc"

@end
static NSTimeInterval now = 100;
@interface Clock : NSObject
+ (Clock *)processInfo;
- (NSTimeInterval)systemUptime;
@end
@implementation Clock
+ (Clock *)processInfo { return [Clock new]; }
- (NSTimeInterval)systemUptime { return now; }
@end
#define NSProcessInfo Clock

static NSDictionary *saved, *map;
static NSArray *live, *order, *ensured;
static UInt32 media = 99, stereo[2] = {1, 2}, aggregateChannels = 4, memberChannels = 2;
static BOOL ready = YES, stock = YES, supportsLayout = YES;
static Float64 secondRate = 48000;
static NSData *labels;
static unsigned ensures, reads, preferenceWrites;
static NSDictionary *savedAnchor(BOOL wired) { return saved; }
static UInt32 lookup(NSString *u) {
    if ([u isEqual:@"agg"]) return 42;
    if (!u || !live) return 0;
    NSUInteger index = [live indexOfObject:u];
    return index == NSNotFound ? 0 : 44 + (UInt32)index;
}
static UInt32 uintHAL(UInt32 d, UInt32 s) {
    if (s == kAudioDevicePropertyDeviceIsAlive) return d != 0;
    return s == kAudioHardwarePropertyDefaultOutputDevice ? media : 0;
}
static id cfHAL(UInt32 d, UInt32 s) {
    if (s == kAudioAggregateDevicePropertyFullSubDeviceList) return order;
    if (s == kAudioObjectPropertyName) return d == 42 ? @"MiniToo 双箱立体声 USB" : @"Divoom Audio";
    return nil;
}
static BOOL stockStructure(UInt32 d, NSArray *v) { return stock; }
static NSString *modeName(BOOL w) { return @"MiniToo 双箱立体声 USB"; }
static BOOL readyMembers(UInt32 d, NSArray *v) { return ready; }
static UInt32 channels(UInt32 d) { return d == 42 ? aggregateChannels : (d ? memberChannels : 0); }
static Float64 rateHAL(UInt32 d) { return d == 45 ? secondRate : 48000; }
static NSArray *liveDivoomUSBOutputs(void) { return live; }
static NSDictionary *USBPortMap(NSArray *uids) { return map; }
static BOOL mockHasProperty(AudioObjectID d, const AudioObjectPropertyAddress *address) {
    return address->mSelector == kAudioDevicePropertyPreferredChannelLayout && supportsLayout;
}
#define AudioObjectHasProperty mockHasProperty
static NSData *dataHAL(UInt32 d, UInt32 s, UInt32 sc) {
    return s == kAudioDevicePropertyPreferredChannelLayout ? labels : nil;
}
static OSStatus readHAL(UInt32 d, UInt32 s, UInt32 sc, void *v, UInt32 z) {
    if (s != kAudioDevicePropertyPreferredChannelsForStereo || z != sizeof(stereo)) return -1;
    reads++;
    memcpy(v, stereo, sizeof(stereo));
    return noErr;
}
static UInt32 currentAnchor(BOOL w, NSString *l, NSString *r) { return 42; }
static BOOL saveAnchor(BOOL wired, NSString *uid, NSArray *members, NSString *l, NSString *r) {
    preferenceWrites++;
    saved = @{@"uid":uid, @"members":members, @"left":l, @"right":r, @"leftPort":map[l], @"rightPort":map[r]};
    return YES;
}

@implementation MIDIPair
+ (UInt32)ensureLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired error:(NSError **)e {
    if (!wired) return 0;
    ensures++;
    ensured = @[left, right];
    return 42;
}
#include "MidipairChecks.inc"
@end

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "USB FAIL at line %d: %s\n", __LINE__, #condition); return 1; \
} } while (0)
static NSArray *pollAfterDebounce(void) {
    now += 20;
    if ([MIDIPair repairSelectedUSBIfNeeded]) return @[];
    now += 2.1;
    return [MIDIPair repairSelectedUSBIfNeeded];
}
static NSDictionary *speaker(NSString *uid) {
    return @{@"uid":uid, @"name":@"Divoom Audio"};
}
static void setStereo(UInt32 l, UInt32 r) {
    stereo[0] = l;
    stereo[1] = r;
}
int main(void) {
    @autoreleasepool {
        NSString *shared = @"Serial", *old2 = @"PortB", *new1 = @"PortA";
        NSArray *previous = @[shared, old2], *reversed = @[old2, shared];
        order = previous;
        saved = @{@"uid":@"agg", @"left":shared, @"right":old2, @"members":previous,
                  @"leftPort":@"A", @"rightPort":@"B"};
        Selection *sel = [Selection new];
        sel.wired = YES;
        sel.leftUID = shared;
        sel.rightUID = old2;
        sel.devices = @[speaker(shared), speaker(old2)];
        [sel saveAssignment];

        // The serial UID survived, but now represents the other physical speaker.
        live = @[new1, shared];
        sel.devices = @[speaker(shared), speaker(new1)];
        map = @{shared:@"B", new1:@"A"};
        [sel matchUSBSpeakers:sel.devices];
        NSDictionary *prefs = [NSUserDefaults standardUserDefaults].data;
        CHECK([sel.leftUID isEqual:new1] && [sel.rightUID isEqual:shared]);
        CHECK([prefs[@"usb.left"] isEqual:new1] && [prefs[@"usb.right"] isEqual:shared]);
        CHECK(![prefs[@"usb.verifyPositions"] boolValue]);
        CHECK(!pollAfterDebounce() && !ensures && !preferenceWrites);
        media = 42;
        ready = NO;
        CHECK([pollAfterDebounce() isEqual:live] && [ensured isEqual:live] && ensures == 1);

        // Do not auto-save an ambiguous assignment, or seize unrelated USB interfaces.
        map = @{shared:@"B", new1:@"C"};
        sel.leftUID = shared;
        sel.rightUID = old2;
        [sel saveAssignment];
        [sel matchUSBSpeakers:sel.devices];
        CHECK([sel.leftUID isEqual:shared] && [prefs[@"usb.right"] isEqual:old2]);
        CHECK([prefs[@"usb.verifyPositions"] boolValue] && sel.lastIssue.length);
        CHECK(!pollAfterDebounce() && ensures == 1);
        map = @{shared:@"B", new1:@"A"};
        sel.devices = @[speaker(shared), speaker(new1), @{@"uid":@"desk", @"name":@"Interface"}];
        sel.leftUID = @"desk";
        [sel matchUSBSpeakers:sel.devices];
        CHECK([sel.leftUID isEqual:@"desk"]);

        // Four channels and drift correction alone cannot establish valid stereo.
        ready = YES;
        live = previous;
        map = @{shared:@"A", old2:@"B"};
        UInt32 forward[2] = {1, 3}, reverse[2] = {3, 1};
        labels = speakerLayout(4, forward);
        CHECK(![MIDIPair existingLeft:shared right:old2 wired:YES]);
        CHECK([pollAfterDebounce() isEqual:previous] && ensures == 2 && reads > 0);
        setStereo(1, 3);
        CHECK([MIDIPair existingLeft:shared right:old2 wired:YES] == 42);
        CHECK(![MIDIPair existingLeft:old2 right:shared wired:YES]);
        CHECK(![MIDIPair repairSelectedUSBIfNeeded] && ensures == 2);

        // Labels stale, then the user selects 3/1. Repair labels in that direction only.
        labels = speakerLayout(4, reverse);
        CHECK(![MIDIPair existingLeft:shared right:old2 wired:YES]);
        CHECK([pollAfterDebounce() isEqual:previous] && ensures == 3);
        setStereo(3, 1);
        CHECK([MIDIPair existingLeft:old2 right:shared wired:YES] == 42);
        CHECK(![MIDIPair repairSelectedUSBIfNeeded] && ensures == 3);
        CHECK(preferenceWrites == 1 && [saved[@"leftPort"] isEqual:@"B"]);
        labels = speakerLayout(4, forward);
        CHECK([pollAfterDebounce() isEqual:reversed] && ensures == 4);
        labels = speakerLayout(4, reverse);
        CHECK(![MIDIPair repairSelectedUSBIfNeeded]);
        setStereo(1, 2);
        CHECK([pollAfterDebounce() isEqual:reversed] && ensures == 5);
        setStereo(3, 1);
        CHECK(![MIDIPair repairSelectedUSBIfNeeded]);
        live = @[new1, shared];
        map = @{shared:@"B", new1:@"A"};
        NSArray *reconnected = @[shared, new1];
        CHECK([[MIDIPair preferredUSBRolesForUIDs:live] isEqual:reconnected]);
        live = previous;
        map = @{shared:@"A", old2:@"B"};

        // Detect invalid formats and read failures, preserve unsupported layouts and BT.
        secondRate = 44100;
        CHECK(![MIDIPair existingLeft:old2 right:shared wired:YES]);
        secondRate = 48000;
        aggregateChannels = 2;
        CHECK(![MIDIPair existingLeft:old2 right:shared wired:YES]);
        memberChannels = 1;
        setStereo(1, 2);
        labels = speakerLayout(2, stereo);
        CHECK(![MIDIPair existingLeft:shared right:old2 wired:YES]);
        memberChannels = 2;
        setStereo(3, 1);
        aggregateChannels = 4;
        labels = nil;
        CHECK(![MIDIPair existingLeft:old2 right:shared wired:YES]);
        CHECK([MIDIPair existingLeft:old2 right:shared wired:NO] == 42);
        supportsLayout = NO;
        CHECK([MIDIPair existingLeft:old2 right:shared wired:YES] == 42);
        stock = NO;
        setStereo(1, 2);
        CHECK(!pollAfterDebounce() && ensures == 5);
        printf("PASS USB: serial moved, non-default isolation, ambiguous ports, 1/2 reset, manual 3/1, "
               "labels, rates, channels, BT unchanged (repairs=%u, preference updates=%u).\n", ensures, preferenceWrites);
    }
    return 0;
}
