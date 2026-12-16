// Compile the production picker against in-memory Bluetooth, audio and screen
// adapters. No NSApplication, physical devices, NSWindow or HAL calls.
#import <AppKit/AppKit.h>
#import <IOBluetooth/IOBluetooth.h>
#import "PairEngine.h"
#import "ScreenLabels.h"
#include <assert.h>
#ifdef NDEBUG
#error This test must run with assertions.
#endif

static NSArray *paired, *outputs;
static NSString *sentLeft, *sentRight;
static NSUInteger pairStarts, pairStops, connectCalls, pinReplies;
static BOOL callback, deferPreview;
static void (^pendingPreview)(BOOL,BOOL,NSString *);
// Locally administered synthetic addresses. A and B share a short suffix.
static NSString *A, *B, *C;
static NSString *fixtureAddress(unsigned group, unsigned last) {
    return [NSString stringWithFormat:@"02:00:00:%02X:55:%02X",group,last];
}
static NSString *uid(NSString *address) {
    return [[address.lowercaseString stringByReplacingOccurrencesOfString:@":" withString:@"-"]
            stringByAppendingString:@":output"];
}
static NSDictionary *music(NSString *address) {
    return @{@"name":@"Divoom MiniToo-Audio", @"bluetooth":@YES, @"channels":@2,
             @"sampleRate":@44100, @"uid":uid(address)};
}

@interface TestDevice : NSObject
@property (copy) NSString *name, *addressString;
@property (atomic) BOOL isConnected, isPaired;
@end
@implementation TestDevice
+ (NSArray *)pairedDevices { return paired; }
- (IOReturn)openConnection:(id)target withPageTimeout:(BluetoothHCIPageTimeout)timeout
    authenticationRequired:(BOOL)authenticate {
    assert(!NSThread.isMainThread && authenticate && self.isPaired);
    connectCalls++;
    self.isConnected = YES;
    return kIOReturnSuccess;
}
@end
static TestDevice *speaker(NSString *address, BOOL online) {
    TestDevice *d = [TestDevice new];
    d.name = @"Mini Too Audio";
    d.addressString = address;
    d.isConnected = online;
    d.isPaired = YES;
    return d;
}

@interface TestInquiry : NSObject
@property (weak) id delegate;
@property NSInteger searchType, inquiryLength;
@property BOOL updateNewDeviceNames;
@property (copy) NSArray *foundDevices;
@end
@implementation TestInquiry
+ (instancetype)inquiryWithDelegate:(id)d {
    TestInquiry *i = [self new];
    i.delegate = d;
    return i;
}
- (IOReturn)start { return kIOReturnSuccess; }
- (IOReturn)stop { return kIOReturnSuccess; }
@end
@protocol TestInquiryDelegate <NSObject>
@end
@interface TestPair : NSObject
@property (weak) id delegate;
@end
@implementation TestPair
+ (instancetype)pairWithDevice:(TestDevice *)device {
    assert(!device.isPaired && [device.addressString isEqual:C]);
    return [self new];
}
- (IOReturn)start { pairStarts++; return kIOReturnSuccess; }
- (void)stop { pairStops++; }
- (void)replyPINCode:(ByteCount)n PINCode:(BluetoothPINCode *)pin { pinReplies++; }
- (void)replyUserConfirmation:(BOOL)yes { pinReplies++; }
@end
@interface TestAudio : NSObject
@end
@implementation TestAudio
+ (NSArray *)outputDevices { return outputs; }
@end
@interface TestScreens : NSObject
@end
@implementation TestScreens
+ (NSString *)addressForAudioUID:(NSString *)identifier {
    for (TestDevice *d in paired)
        if ([uid(d.addressString) isEqual:identifier.lowercaseString]) return d.addressString;
    return nil;
}
+ (void)sendLeft:(NSString *)left right:(NSString *)right completion:(void (^)(BOOL,BOOL,NSString *))reply {
    sentLeft = left; sentRight = right;
    if (deferPreview) pendingPreview = [reply copy];
    else reply(YES,YES,@"");
}
@end
#define IOBluetoothDevice TestDevice
#define IOBluetoothDevicePair TestPair
#define IOBluetoothDeviceInquiry TestInquiry
#define IOBluetoothDeviceInquiryDelegate TestInquiryDelegate
#define ScreenLabels TestScreens
#define PairEngine TestAudio
#import "../Sources/BluetoothPicker.m"

@interface TestSheet : NSObject
@property (copy) NSString *address;
@end
@implementation TestSheet
- (id)sheetParent { return nil; }
@end
@interface OfflinePicker : BluetoothPicker
@property NSUInteger prompts;
@end
@implementation OfflinePicker
- (void)renderList:(NSArray *)rows { self.rows = rows; }
- (void)askPairing:(TestPair *)sender number:(NSNumber *)number { self.prompts++; }
- (void)renderSelection {}
- (void)makeSheet { assert(0); }
@end

static void pump(void) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
}
static OfflinePicker *picker(void) {
    OfflinePicker *p = [OfflinePicker new];
    p.sheet = (id)[TestSheet new];
    p.nearby = [NSMutableDictionary dictionary];
    p.done = ^(NSString *left,NSString *right) {
        assert([left isEqual:uid(B)] && [right isEqual:uid(A)] && !callback);
        callback = YES;
    };
    [p reload];
    return p;
}

int main(void) {
    @autoreleasepool {
        A = fixtureAddress(0x44,0x66);
        B = fixtureAddress(0x77,0x66);
        C = fixtureAddress(0x44,0x77);
        NSString *hyphenated = [A stringByReplacingOccurrencesOfString:@":" withString:@"-"];
        assert([pickerAddress(hyphenated) isEqual:A] && !pickerAddress(@"55:66") && !pickerAddress(nil));
        assert(pickerMini(@"Divoom MiniToo-Audio") && pickerMini(@"STEPX MINI TOO") && !pickerMini(@"MiniTools"));
        NSArray *all = @[A,B,C];
        assert([pickerSuffix(A,all) isEqual:@"445566"] && [pickerSuffix(B,all) isEqual:@"775566"]);
        assert([pickerSuffix(C,all) isEqual:@"5577"]);
        assert(!pickerReady(@{A:@"u",B:@"u"},A,B));
        TestDevice *a = speaker(A,YES), *b = speaker(B,NO), *other = speaker(fixtureAddress(0,2),YES);
        other.name = @"Other";
        paired = @[a,b,other];
        outputs = @[music(A),music(B),music(C)];
        OfflinePicker *p = picker();
        assert(p.outputs.count == 1 && p.rows.count == 2 && !p.ready);
        TestSheet *button = [TestSheet new];
        button.address = other.addressString;
        [p connect:(id)button];
        assert(!p.busy && !connectCalls && !pairStarts);
        NSMutableDictionary *call = music(B).mutableCopy;
        call[@"channels"] = @1;
        call[@"sampleRate"] = @16000;
        outputs = @[music(A),call];
        button.address = B;
        [p connect:(id)button];
        for (int i=0;i<100 && p.opening;i++) pump();
        assert(connectCalls == 1 && !pairStarts && !p.ready && p.busy);
        [p accept:nil];
        assert(!callback);
        for (NSDictionary *bad in @[@{@"bluetooth":@NO}, @{@"name":@"Other"}, @{@"channels":@1},
                                     @{@"sampleRate":@16000}, @{@"sampleRate":@(NAN)}, @{@"uid":@"B:input"}]) {
            NSMutableDictionary *invalid = music(B).mutableCopy;
            [invalid addEntriesFromDictionary:bad];
            outputs = @[music(A),invalid];
            [p reload];
            assert(!p.ready);
        }
        outputs = @[music(A),music(B)];
        [p reload];
        assert(p.ready && !p.busy);
        __block unsigned int restored = 0;
        p.didPreview = ^{ assert(callback); restored++; };
        [p exchange:nil];
        [p identify:nil];
        assert([sentLeft isEqual:B] && [sentRight isEqual:A]);
        outputs = @[music(A)];
        [p accept:nil];
        assert(!callback && !p.ready);
        outputs = @[music(A),music(B)];
        [p reload];
        [p accept:nil];
        [p accept:nil];
        assert(callback && !p.sheet && a.isConnected && b.isConnected);
        pump();
        assert(restored == 1);
        puts("PASS unique suffixes, reconnect, HFP rejection, exact UID handoff, L/R, final disconnect check");

        callback = NO;
        p = picker();
        p.didPreview = ^{ assert(!callback); restored++; };
        [p exchange:nil]; [p identify:nil]; [p identify:nil];
        [p cancel]; [p cancel];
        pump();
        assert(restored == 2);
        p = picker();
        p.didPreview = ^{ restored++; };
        [p cancel];
        pump();
        assert(restored == 2);
        p = picker();
        p.didPreview = ^{ restored++; };
        deferPreview = YES;
        [p exchange:nil]; [p identify:nil];
        assert(p.identifying && pendingPreview);
        [p cancel];
        pump();
        assert(restored == 2 && !p.sheet);
        pendingPreview(YES,NO,@"");
        pendingPreview = nil;
        deferPreview = NO;
        pump();
        assert(restored == 3 && !callback && !p.sheet && !p.busy);
        puts("PASS restore after accept, cancel, in-flight partial preview and no-preview dismissal");

        p = picker();
        [p search:nil];
        TestInquiry *inquiry = p.inquiry;
        TestDevice *c = speaker(C,NO);
        c.isPaired = NO;
        c.name = nil;
        [p deviceInquiryDeviceFound:inquiry device:c];
        [p deviceInquiryDeviceFound:inquiry device:other];
        pump();
        assert(p.nearby.count == 0);
        c.name = @"Divoom MiniToo-Audio";
        [p deviceInquiryDeviceNameUpdated:inquiry device:c devicesRemaining:0];
        pump();
        [p reload];
        assert(p.nearby.count == 1 && p.rows.count == 3);
        button.address = C;
        [p connect:(id)button];
        assert(!pairStarts);
        [p deviceInquiryComplete:inquiry error:0 aborted:YES];
        pump();
        assert(pairStarts == 1 && p.pair);
        TestPair *pair = p.pair;
        [p devicePairingPINCodeRequest:pair];
        [p devicePairingUserConfirmationRequest:pair numericValue:123456];
        pump();
        assert(!pinReplies && p.prompts == 2);
        c.isConnected = YES;
        [p cancel];
        [p devicePairingFinished:pair error:0];
        pump();
        assert(!pairStops && !callback && !p.busy && !p.sheet && c.isConnected);
        puts("PASS named MiniToo only, search-to-pair ordering, no automatic PIN, late completion ignored");
    }
    return 0;
}
