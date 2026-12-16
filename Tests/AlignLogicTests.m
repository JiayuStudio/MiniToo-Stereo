// Controller only. These in-memory snapshots and scripted estimates replace
// the actual HAL, microphone, output, and wall clock. Link Foundation alone.
#import "../Sources/AcousticAlign.h"
#import <math.h>
#import <unistd.h>

static void require(BOOL condition, const char *name) {
    if (!condition) {
        fprintf(stderr, "FAIL alignment: %s\n", name);
        exit(1);
    }
}
static PairLatency *live;
static AcousticProbe *probe;
static AcousticEstimate script[4];
static double written[6][2];
static float peaks[4];
static int measurements, writes, reports, sleeps;
static BOOL rejectWrite;
static void (^onMeasurement)(void), (^onWait)(void), (^onReport)(void);

@interface PairLatency ()
- (instancetype)initDevice:(AudioDeviceID)device rate:(double)rate left:(double)l right:(double)r;
@end
@implementation PairLatency
- (instancetype)initDevice:(AudioDeviceID)device rate:(double)rate left:(double)l right:(double)r {
    if ((self = [super init])) {
        _device = device;
        _leftDevice = 41;
        _rightDevice = 42;
        _leftUID = @"test-L";
        _rightUID = @"test-R";
        _leftExtraFrames = l;
        _rightExtraFrames = r;
        _leftWritable = _rightWritable = YES;
        _sampleRate = rate;
    }
    return self;
}
+ (instancetype)currentLeftUID:(NSString *)left rightUID:(NSString *)right error:(NSError **)error {
    return live && [left isEqual:live.leftUID] && [right isEqual:live.rightUID] ? live : nil;
}
- (PairLatency *)applyLeftFrames:(NSNumber *)left rightFrames:(NSNumber *)right error:(NSError **)error {
    // Like production, a stale candidate has no authority to undo external edits.
    if (self != live || rejectWrite) {
        if (error) *error = [NSError errorWithDomain:@"MockLatency" code:3 userInfo:nil];
        return nil;
    }
    require(writes < 6 && left && right, "bounded, absolute correction");
    written[writes][0] = left.doubleValue;
    written[writes++][1] = right.doubleValue;
    live = [[PairLatency alloc] initDevice:self.device rate:self.sampleRate
                                     left:left.doubleValue right:right.doubleValue];
    return live;
}
@end

@implementation AcousticProbe {
    BOOL stopped;
}
- (void)cancel { stopped = YES; }
- (BOOL)cancelled { return stopped; }
- (BOOL)measure:(PairLatency *)route peak:(float)peak result:(AcousticEstimate *)result error:(NSError **)error {
    require(route == live && !stopped, "do not probe after cancellation or route change");
    require(measurements < 4 && peak > 0 && peak <= .06301f, "bounded measurement count and level");
    peaks[measurements] = peak;
    *result = script[measurements++];
    if (onMeasurement) onMeasurement();
    return result->status == AcousticOK;
}
@end
static int advanceClock(useconds_t delay) {
    require(delay > 0 && ++sleeps < 500, "bounded clock waits");
    if (onWait) onWait();
    return 0;
}
#define usleep advanceClock
#import "../Sources/AcousticAlign.m"
#undef usleep

static AcousticEstimate estimate(double delta) {
    return (AcousticEstimate){.status=AcousticOK, .delayMS=delta, .pairs=3,
                              .confidence=.89, .spreadMS=.2};
}
static void setup(double rate, double left, double right) {
    live = [[PairLatency alloc] initDevice:13 rate:rate left:left right:right];
    probe = [AcousticProbe new];
    measurements = writes = reports = sleeps = 0;
    rejectWrite = NO;
    onMeasurement = onWait = onReport = nil;
    for (int i=0;i<4;i++) script[i] = (AcousticEstimate){.status=AcousticWeak};
}
static void runController(AcousticAlign *a, PairLatency *route) {
    [a run:route probe:probe report:^(NSString *text){
        require(text.length > 0, "empty status");
        reports++;
        if (onReport) onReport();
    }];
    require(a.message.length > 0, "missing terminal message");
}
static AcousticAlign *run(void) {
    AcousticAlign *a = [AcousticAlign new];
    runController(a,live);
    return a;
}
static void expectFrames(double milliseconds, double left, double right) {
    double l = NAN, r = NAN;
    require(CorrectionFrames(live, estimate(milliseconds), &l, &r), "valid correction");
    require(l == left && r == right, "wrong sign, rounding or shared baseline");
}
static void checkFrames(void) {
    setup(48000,0,0);
    expectFrames(12.5,600,0);
    expectFrames(-12.5,0,600);
    setup(44100,27.5,27.5);
    expectFrames(5,248.5,27.5);
    expectFrames(-5,27.5,248.5);
    setup(48000,960,480);
    expectFrames(-15,480,720);
    expectFrames(-10,480,480);
    setup(48000,480,960);
    expectFrames(15,720,480);
    expectFrames(10,480,480);
    expectFrames(-140,480,7680);
    double l = 1, r = 2;
    require(!CorrectionFrames(live, estimate(-140.125), &l, &r) && l == 1 && r == 2, "cumulative limit");
    setup(8000,0,0);
    require(!CorrectionFrames(live,estimate(3),&l,&r), "invalid rate");
    setup(48000,NAN,0);
    require(!CorrectionFrames(live,estimate(3),&l,&r), "invalid old delay");
    puts("PASS correction: signed R-L, half frames, shared delay, both zero crossings and 150 ms limit.");
}
static void checkRejections(void) {
    for (int i=0;i<12;i++) {
        setup(48000,18,21);
        AcousticEstimate invalid = estimate(5);
        if (i==0) invalid.status = AcousticInvalid;
        if (i==1) invalid.status = AcousticWeak;
        if (i==2) invalid.status = AcousticAmbiguous;
        if (i==3) invalid.status = AcousticUnstable;
        if (i==4) invalid.status = AcousticOutOfRange;
        if (i==5) invalid.confidence = .1;
        if (i==6) invalid.pairs = 2;
        if (i==7) invalid.spreadMS = 1.001;
        if (i==8) invalid.delayMS = NAN;
        if (i==9) invalid.delayMS = 151;
        if (i==10) invalid.spreadMS = NAN;
        if (i==11) invalid.confidence = INFINITY;
        double l = -1, r = -2;
        require(!CorrectionFrames(live,invalid,&l,&r) && l == -1 && r == -2, "invalid frame calculation");
        for (int j=0;j<4;j++) script[j] = invalid;
        AcousticAlign *a = run();
        require(!a.verified && !writes && !isfinite(a.residual) && measurements, "invalid measurement wrote a correction");
    }
    puts("PASS rejection: missing, unstable, out-of-range and nonfinite estimates never write.");
}
static void checkClosedLoop(void) {
    setup(48000,15,15);
    script[0] = estimate(-.75);
    AcousticAlign *a = run();
    require(a.verified && a.residual == -.75 && a.finalRoute == live && !writes && measurements == 1, "already aligned");
    setup(48000,480,960);
    script[0] = estimate(15);
    script[1] = estimate(-.375);
    runController(a,live);
    require(a.verified && a.finalRoute == live && a.residual == -.375 && measurements == 2 && writes == 1,
            "correction requires fresh measurement");
    require(live.leftExtraFrames == 720 && live.rightExtraFrames == 480, "exact crossed correction");
    setup(48000,24,24);
    script[0] = estimate(-18);
    script[1] = estimate(3);
    script[2] = estimate(.1);
    a = run();
    require(a.verified && a.finalRoute == live && writes == 2 && measurements == 3 && a.residual == .1,
            "two-pass convergence");
    require(written[0][0]==24 && written[0][1]==888 && written[1][0]==24 && written[1][1]==744,
            "second correction must use the active baseline");
    setup(48000,0,0);
    script[0] = estimate(7);
    rejectWrite = YES;
    a = run();
    require(!a.verified && !writes && measurements == 1, "HAL refusal is not success");
    setup(48000,0,0);
    script[3] = estimate(20);
    a = run();
    require(!a.verified && measurements == 4 && !writes, "never write a final change with no pass left to verify");
    setup(48000,0,0);
    script[1] = estimate(7);
    script[2] = estimate(.24);
    a = run();
    require(a.verified && writes == 1 && measurements == 3 && peaks[0] < peaks[1] &&
            live.leftExtraFrames == 336 && a.residual == .24, "recovery after a weak first measurement");
    setup(48000,7200,0);
    script[0] = estimate(7);
    a = run();
    require(!a.verified && !writes && live.leftExtraFrames == 7200, "cumulative limit in the controller");
    puts("PASS loop: verified convergence, refusal, retry, cumulative and verification budgets.");
}
static void checkRollback(void) {
    setup(48000,96,144);
    script[0] = estimate(12);
    AcousticAlign *a = run();
    require(!a.verified && measurements == 4 && writes == 2 && a.finalRoute == live &&
            live.leftExtraFrames == 96 && live.rightExtraFrames == 144 && a.residual == 12,
            "weak remeasurement must restore both prior values");
    require(peaks[1]<peaks[2] && peaks[2]<peaks[3] && peaks[3] <= .06301f, "bounded weak-signal retry");
    setup(48000,0,0);
    script[0] = estimate(10);
    script[1] = estimate(4);
    script[2] = estimate(19);
    a = run();
    require(!a.verified && writes == 3 && a.finalRoute == live && a.residual == 4 &&
            live.leftExtraFrames == 480 && live.rightExtraFrames == 0,
            "restore best measured candidate instead of last unverified write");
    setup(48000,0,0);
    script[0] = estimate(10);
    onWait = ^{ [probe cancel]; };
    a = run();
    require(!a.verified && writes == 2 && measurements == 1 && !live.leftExtraFrames && !live.rightExtraFrames,
            "cancel after provisional write");
    puts("PASS rollback: weak verification, worse second candidate and cancellation after writing.");
}
static void switchOutput(void) {
    live = [[PairLatency alloc] initDevice:14 rate:44100 left:9 right:10];
}
static void checkStale(void) {
    setup(48000,0,0);
    [probe cancel];
    AcousticAlign *a = run();
    require(!a.verified && !measurements && !writes, "cancel before measurement");
    setup(48000,0,0);
    PairLatency *old = live;
    switchOutput();
    runController(a,old);
    require(!a.verified && !a.finalRoute && !measurements && !writes, "stale route at entry");
    setup(48000,0,0);
    script[0] = estimate(.25);
    onMeasurement = ^{ switchOutput(); };
    a = run();
    require(!a.verified && !a.finalRoute && !writes, "output changed while measuring");
    setup(48000,0,0);
    script[0] = estimate(13);
    onWait = ^{ switchOutput(); };
    a = run();
    require(!a.verified && !a.finalRoute && writes == 1 && live.leftExtraFrames == 9 && live.rightExtraFrames == 10,
            "never overwrite a different output on rollback");
    setup(48000,0,0);
    script[0] = estimate(13);
    onWait = ^{ live = [[PairLatency alloc] initDevice:13 rate:48000 left:88 right:19]; };
    a = run();
    require(!a.verified && !a.finalRoute && writes == 1 && live.leftExtraFrames == 88 && live.rightExtraFrames == 19,
            "preserve intervening external delay edit");
    setup(48000,0,0);
    script[0] = estimate(.125);
    runController(a,live);
    require(a.verified, "reusable controller can verify");
    setup(48000,0,0);
    runController(a,live);
    require(!a.verified && !isfinite(a.residual), "old success must expire after an inconclusive run");
    puts("PASS stale guard: route switch, external edits, cancellation and previous result expiry.");
}
static void checkProgressChanges(void) {
    // A report callback can yield to the owner, which may cancel the job or
    // change the output before the controller publishes its result.
    for (int step=1; step<=4; ++step) {
        for (int cancel=0; cancel<2; ++cancel) {
            setup(48000,24,24);
            script[0] = estimate(step <= 2 ? .125 : 9);
            script[1] = estimate(.125);
            onReport = ^{
                if (reports != step) return;
                if (cancel) [probe cancel];
                else switchOutput();
            };
            AcousticAlign *a = run();
            require(!a.verified && reports == step, "cancelled or stale result published during callback");
            require(measurements == step/2, "started an additional probe after cancellation");
            if (cancel)
                require(live.leftExtraFrames == 24 && live.rightExtraFrames == 24,
                        "cancelled verification left a provisional correction");
            else
                require(!a.finalRoute && live.device == 14 && live.leftExtraFrames == 9,
                        "changed output was overwritten by stale calibration");
        }
    }
    puts("PASS progress callbacks: cancellation and output changes before each probe and before publishing.");
}
int main(void) {
    @autoreleasepool {
        checkFrames();
        checkRejections();
        checkClosedLoop();
        checkRollback();
        checkStale();
        checkProgressChanges();
    }
    return 0;
}
