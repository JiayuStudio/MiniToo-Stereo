// Standalone lifecycle tests. Import declarations before redirecting every app,
// permission, device, defaults, sleep and scheduling boundary to in-memory doubles.
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <unistd.h>
#import "../Sources/AutoSync.h"
#import "../Sources/AcousticAlign.h"
#import "../Sources/DirectVolume.h"
#import "../Sources/PairClock.h"

static void check(BOOL ok, const char *reason) {
    if (!ok) { fprintf(stderr,"FAIL observer: %s\n",reason); exit(1); }
}
enum { Pair = 27 };
static NSTimeInterval now;
static UInt32 output, rightID;
static BOOL muted, disabled, held, runningPair, failHold, inconclusive;
static double extra, sampleRate;
static int runs, cancellations, requests, stops, holds;
static AVAuthorizationStatus permission;
static void (^reply)(BOOL);
static AudioObjectPropertyListenerBlock changed;
static NSNotificationCenter *notifications;
static NSMutableArray *mainTasks, *workers;
static void enqueue(dispatch_queue_t queue, dispatch_block_t work) {
    [(queue==dispatch_get_main_queue()?mainTasks:workers) addObject:[work copy]];
}
static void drain(NSMutableArray *tasks) {
    int count=0;
    while (tasks.count) {
        check(++count<100,"unbounded scheduled work");
        dispatch_block_t block=tasks.firstObject;
        [tasks removeObjectAtIndex:0];
        block();
    }
}
static void flushTasks(void) {
    for(int i=0;i<8 && (workers.count || mainTasks.count);i++) { drain(workers); drain(mainTasks); }
    check(!workers.count && !mainTasks.count,"unexpected callback loop");
}
static void barrier(dispatch_queue_t q, dispatch_block_t block) { drain(workers); block(); }
static int nap(useconds_t delay) { now += delay / 1000000.; return 0; }

@interface ObserverWorld : NSObject
@property(readonly) NSNotificationCenter *notificationCenter;
@property(readonly) NSTimeInterval systemUptime;
@end
@implementation ObserverWorld
+ (instancetype)sharedWorkspace { return [self new]; }
+ (instancetype)standardUserDefaults { return [self new]; }
+ (instancetype)processInfo { return [self new]; }
- (NSNotificationCenter *)notificationCenter { return notifications; }
- (NSTimeInterval)systemUptime { return now; }
- (BOOL)boolForKey:(NSString *)k { return disabled; }
- (void)setBool:(BOOL)b forKey:(NSString *)k { disabled=b; }
+ (AVAuthorizationStatus)authorizationStatusForMediaType:(NSString *)type { return permission; }
+ (void)requestAccessForMediaType:(NSString *)type completionHandler:(void (^)(BOOL))callback {
    check(!reply,"duplicate authorization prompt"); requests++; reply=[callback copy];
}
@end

static OSStatus readObserver(AudioObjectID d,const AudioObjectPropertyAddress *a,UInt32 qs,const void *q,UInt32 *size,void *data) {
    check(*size==sizeof(UInt32),"unexpected HAL size");
    if (a->mSelector==kAudioHardwarePropertyDefaultOutputDevice) *(UInt32 *)data=output;
    else if (a->mSelector==kAudioDevicePropertyDeviceIsRunningSomewhere) *(UInt32 *)data=runningPair;
    else check(NO,"unknown HAL read");
    return noErr;
}
@implementation PairClock
- (BOOL)hold:(AudioDeviceID)d { check(d==Pair && output==Pair,"wrong clock route"); holds++; return held=!failHold; }
- (void)stop { held=NO; stops++; }
@end
@implementation DirectVolume
+ (NSNumber *)levelForDevice:(AudioDeviceID)d muted:(BOOL *)m { *m=muted; return d==output?@.25:nil; }
+ (BOOL)setLevel:(float)level muted:(BOOL)m device:(AudioDeviceID)d error:(NSError **)e {
    check(NO,"automatic calibration must not change volume"); return NO;
}
@end
@implementation PairLatency
- (instancetype)initFake {
    if ((self=[super init])) {
        _leftUID=@"L"; _rightUID=@"R"; _sampleRate=sampleRate; _leftExtraFrames=extra;
        _device=Pair; _leftDevice=40; _rightDevice=rightID;
    }
    return self;
}
+ (instancetype)currentLeftUID:(NSString *)l rightUID:(NSString *)r error:(NSError **)e {
    return output==Pair && [l isEqual:@"L"] && [r isEqual:@"R"] ? [[self alloc] initFake] : nil;
}
- (instancetype)applyLeftFrames:(NSNumber *)l rightFrames:(NSNumber *)r error:(NSError **)e {
    check(NO,"observer touched timing controls"); return nil;
}
@end
@implementation AcousticProbe {
    BOOL flag;
}
- (void)cancel { if (!flag) cancellations++; flag=YES; }
- (BOOL)cancelled { return flag; }
- (BOOL)measure:(PairLatency *)route peak:(float)p result:(AcousticEstimate *)r error:(NSError **)e {
    check(NO,"unexpected capture"); return NO;
}
@end
@implementation AcousticAlign
- (void)run:(PairLatency *)p probe:(AcousticProbe *)job report:(void (^)(NSString *))report {
    check(output==Pair && held && !job.cancelled && !muted &&
          permission==AVAuthorizationStatusAuthorized,"unexpected calibration");
    runs++; report(@"test pending");
    _verified=!inconclusive;
    _message=_verified?@"test verified":@"test not stable";
    _residual=_verified?.25:3.; _finalRoute=p;
}
@end
#define NSUserDefaults ObserverWorld
#define NSProcessInfo ObserverWorld
#define NSWorkspace ObserverWorld
#define NSWorkspaceWillSleepNotification @"testSleep"
#define NSWorkspaceDidWakeNotification @"testWake"
#define AVCaptureDevice ObserverWorld
#define AVMediaTypeAudio @"testAudio"
#define AudioObjectGetPropertyData readObserver
#define AudioObjectAddPropertyListenerBlock(d,a,q,b) ((void)(a), (changed=[b copy]), noErr)
#define AudioObjectRemovePropertyListenerBlock(d,a,q,b) ((void)(a), (changed=nil), noErr)
#define dispatch_async enqueue
#define dispatch_sync barrier
#define usleep nap
#import "../Sources/AutoSync.m"

static void poll(AutoSync *s,double dt) {
    now+=dt;
    [s updateDevice:Pair left:@"L" right:@"R"];
}
static void leavePair(void) {
    output=77;
    check(changed!=nil,"lost default observer");
    AudioObjectPropertyAddress address={kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,0};
    changed(1,&address);
}
static AutoSync *fresh(void) {
    mainTasks=[NSMutableArray array]; workers=[NSMutableArray array]; notifications=[NSNotificationCenter new];
    runs=cancellations=requests=stops=holds=0; reply=nil;
    inconclusive=NO; extra=0; sampleRate=44100;
    output=Pair; rightID=41; now=100; disabled=held=muted=failHold=NO; runningPair=YES;
    permission=AVAuthorizationStatusAuthorized;
    AutoSync *s=[AutoSync new]; check(s.enabled && changed && !s.busy,"initial lifecycle"); return s;
}
static void finish(AutoSync *s) {
    [s stop]; [s stop]; flushTasks();
    check(!s.busy && !held && !changed,"shutdown releases observers and clock");
}
static void selection(void) {
    AutoSync *s=fresh();
    poll(s,0); poll(s,.2); flushTasks(); check(!runs && !s.busy,"startup debounce");
    poll(s,1); check(s.busy,"selection starts one job");
    for(int i=0;i<10;i++) poll(s,.1);
    flushTasks();
    check(runs==1 && held && !s.busy,"completed first job");
    for(int i=0;i<8;i++) {poll(s,3); flushTasks();}
    check(runs==1 && held,"unchanged output repeated");
    [s recalibrate]; [s recalibrate]; flushTasks(); check(runs==2,"manual retry coalescing");
    rightID++; poll(s,3); poll(s,2); flushTasks(); check(runs==3,"replacement speaker not remeasured");
    leavePair(); flushTasks(); check(!held && !s.busy,"leaving pair");
    output=Pair; poll(s,1); poll(s,1); flushTasks(); check(runs==4,"return to pair");
    finish(s);
    puts("PASS observer selection, repeated heartbeat, manual request, reconnect and release.");
}
static void cancelCases(void) {
    AutoSync *s=fresh(); poll(s,0); poll(s,1);
    leavePair(); flushTasks();
    check(!runs && cancellations==1 && !held && !s.busy,"cancel during warmup");
    output=Pair; poll(s,0); poll(s,1); drain(workers);
    check(runs==1 && s.busy && mainTasks.count,"queued result");
    leavePair(); flushTasks();
    check(!s.busy && !held && ![s.status hasPrefix:@"test"],"stale result published");
    output=Pair; poll(s,0); poll(s,1);
    s.enabled=NO; flushTasks(); poll(s,3); flushTasks();
    check(disabled && !held && runs==1 && !s.busy,"disable pending work");
    s.enabled=YES; poll(s,0); poll(s,1); check(s.busy,"re-enable");
    finish(s); check(runs==1 && !disabled,"quit should cancel before worker starts");
    puts("PASS observer cancellation, stale result, disable, re-enable and quit.");
}
static void sleepCases(void) {
    AutoSync *s=fresh(); muted=YES;
    poll(s,0); poll(s,2); poll(s,4); flushTasks();
    check(!runs && !s.busy && !requests,"muted selection");
    muted=NO; poll(s,1); flushTasks(); check(runs==1 && held,"unmute resumes");
    [notifications postNotificationName:@"testSleep" object:nil]; flushTasks();
    poll(s,1); poll(s,8); flushTasks(); check(!held && runs==1,"sleep suspends");
    [notifications postNotificationName:@"testWake" object:nil]; poll(s,0); poll(s,2); flushTasks();
    check(held && runs==2,"wake did not re-arm");
    finish(s);
    puts("PASS observer mute, unmute, sleep and wake.");
}
static void grant(BOOL allowed) {
    permission=allowed?AVAuthorizationStatusAuthorized:AVAuthorizationStatusDenied;
    void (^callback)(BOOL)=reply; reply=nil; check(callback!=nil,"missing permission request");
    callback(allowed); flushTasks();
}
static void permissions(void) {
    AutoSync *s=fresh(); permission=AVAuthorizationStatusNotDetermined;
    poll(s,0); poll(s,1); poll(s,2); flushTasks();
    check(!runs && requests==1 && !s.busy,"duplicate or premature permission job");
    leavePair(); grant(YES); check(!runs && !held,"stale permission grant"); finish(s);
    s=fresh(); permission=AVAuthorizationStatusNotDetermined;
    poll(s,0); poll(s,1); grant(NO); poll(s,5); flushTasks();
    check(!runs && requests==1,"denied capture resumed");
    permission=AVAuthorizationStatusAuthorized; poll(s,1); flushTasks();
    check(runs==1 && held,"authorized route did not start");
    finish(s);
    puts("PASS observer permission pending, stale grant, denial and later approval.");
}
static void retryCases(void) {
    AutoSync *s=fresh(); inconclusive=YES;
    poll(s,0); poll(s,1); flushTasks();
    check(runs==1 && !s.busy,"first unsuccessful run");
    poll(s,11.9); flushTasks(); check(runs==1,"retry too early");
    poll(s,.2); flushTasks(); check(runs==2 && !s.busy,"retry missing");
    for(int i=0;i<6;i++) {poll(s,30); flushTasks();}
    check(runs==2,"continuous retries after two failures");
    inconclusive=NO;
    [s recalibrate]; flushTasks();
    check(runs==3 && !s.busy && held,"manual retry after automatic budget");
    extra=180;
    poll(s,3); poll(s,2); flushTasks();
    check(runs==4,"external delay edit");
    sampleRate=48000;
    poll(s,3); poll(s,2); flushTasks();
    check(runs==5,"clock rate change");
    finish(s);
    s=fresh(); failHold=YES;
    poll(s,0); poll(s,1); flushTasks();
    check(holds==1 && !runs && !held,"clock failure must not start capture");
    failHold=NO; poll(s,13); flushTasks();
    check(held && runs==1,"retry failed clock");
    finish(s);
    s=fresh(); inconclusive=YES;
    poll(s,0); poll(s,1); flushTasks();
    leavePair(); now+=30; flushTasks();
    check(runs==1 && !held,"pending retry outlived route");
    finish(s);
    puts("PASS observer one delayed retry, no loop, manual restart, timing changes and clock recovery.");
}
static void waitingClock(void) {
    AutoSync *s=fresh(); extra=441; permission=AVAuthorizationStatusNotDetermined;
    poll(s,0); poll(s,1); poll(s,2); flushTasks();
    check(held && !runs && holds==1 && requests==1 && !s.busy,"keep previous compensation while waiting");
    grant(YES);
    check(held && runs==1,"authorization after retaining clock");
    finish(s);
    s=fresh(); extra=441; permission=AVAuthorizationStatusNotDetermined;
    poll(s,0); poll(s,1); flushTasks();
    check(held && !runs,"pending clock missing");
    grant(NO); poll(s,1); flushTasks();
    check(!held && !runs,"denied authorization retained clock");
    finish(s);
    s=fresh(); extra=441; permission=AVAuthorizationStatusNotDetermined;
    poll(s,0); poll(s,1); flushTasks();
    leavePair(); grant(YES);
    check(!held && !runs && !s.busy,"stale authorization re-opened an old clock");
    finish(s);
    puts("PASS observer prior compensation clock retained without input while pending; denial and switch release it.");
}
static void rtcCases(void) {
    AutoSync *s=fresh();
    __block int calls=0;
    __block BOOL (^valid)(void);
    __block void (^done)(BOOL,NSString *);
    s.timeWriter=^(NSString *l,NSString *r,BOOL (^current)(void),void (^complete)(BOOL,NSString *)){
        calls++; valid=[current copy]; done=[complete copy];
    };
    poll(s,0); poll(s,1); poll(s,2); flushTasks();
    check(calls==1 && valid() && s.busy && !runs && !holds,"wait for wall clock before audio");
    leavePair(); check(!valid(),"cancel time submission on output change");
    done(YES,@"expired"); flushTasks();
    check(!s.busy && !runs && !s.timeStatus,"ignore stale time completion");
    output=Pair; poll(s,0); poll(s,1); check(calls==2 && valid(),"reconnect");
    done(NO,@"offline"); flushTasks(); poll(s,12); flushTasks();
    check(runs==1 && !s.busy && calls==2 && [s.timeStatus isEqual:@"offline"],"time failed but audio measured");
    [s recalibrate]; check(calls==3 && valid(),"manual recalibration includes time");
    done(YES,@"sent"); flushTasks();
    check(runs==2 && [s.timeStatus isEqual:@"sent"],"separate acoustic and transport results");
    finish(s);
    puts("PASS one wall-clock job before audio, cancellation, stale result, fallback and no re-entry.");
}
int main(void) {
    @autoreleasepool { selection(); cancelCases(); sleepCases(); permissions(); retryCases(); waitingClock(); rtcCases(); }
    return 0;
}
