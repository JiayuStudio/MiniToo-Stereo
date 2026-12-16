// Independent hardware failure and continuous-adjustment checks.
#include "MockHardware.inc"
static void summary(const char *label, PairHardwareVolume *v) {
    NSString *issue = v.healthIssue;
    dispatch_sync(controlQueue, ^{
      printf("%-29s  master=%5.3f/%d left=%5.3f/%d right=%5.3f/%d gate=%d issue=%d\n", label, state[1].vol,
             state[1].mute, state[2].vol, state[2].mute, state[3].vol, state[3].mute,
             atomic_load(v.audibleFlag), issue.length > 0);
    });
}
int main(void) {
    @autoreleasepool {
        listeners = [NSMutableArray array];
        PairHardwareVolume *v = [[PairHardwareVolume alloc] initWithMaster:1 left:2 right:3];
        state[1] = state[2] = state[3] = (TestState){.4f, 0};
        NSError *error = nil;
        require([v start:&error], "start");
        summary("start OK", v);
        failMuteOn = 3;
        master(.4f, 1);
        summary("R rejects mute", v);
        require(v.healthIssue && !v.unsafeToRestore && !state[2].vol && !state[3].vol &&
                 !atomic_load(v.audibleFlag), "mute refusal falls back to verified stereo zero");
        [v stop];
        summary("after stop", v);
        require(!state[2].vol && !state[3].vol, "silence survives stop");
        state[1] = (TestState){.3f, 1};
        state[2] = (TestState){.6f, 0};
        state[3] = (TestState){.4f, 0};
        require(![v start:&error], "start expected to fail");
        summary("R rejects mute on start", v);
        require(!state[2].vol && !state[3].vol && !v.unsafeToRestore,"partial startup made safe");
        [v stop];
        ignoreVolumeOn = 3;
        state[1] = (TestState){.4f,1};
        state[2] = state[3] = (TestState){.4f,0};
        require(![v start:&error] && v.unsafeToRestore, "unresponsive endpoint must bar public restore");
        [v stop];
        require(v.unsafeToRestore, "unsafe latch must survive teardown");
        ignoreVolumeOn = 0;
        failMuteOn = 0;
        state[1] = state[2] = state[3] = (TestState){.4f, 0};
        require([v start:&error], "restart");
        master(.625f, 0);
        summary("Mac raised", v);
        changed(2, .24f, 0);
        summary("L knob at t0", v);
        require(v.audible, "no interruption while processing a nonzero knob request");
        [NSThread sleepForTimeInterval:.04];
        summary("L knob at 40 ms", v);
        require(v.audible, "ordinary adjustment remained audible");
        [NSThread sleepForTimeInterval:.10];
        summary("L knob at 140 ms", v);
        master(0, 1);
        [NSThread sleepForTimeInterval:.65];
        changed(3, .20f, 0);
        settled(v);
        summary("R rise from muted 0", v);
        require(!v.audible && state[3].vol==0, "hardware cannot undo system zero");
        master(.3f, 0);
        summary("Mac explicit unmute", v);
        ignoreVolumeOn = 2;
        master(.64f, 0);
        [NSThread sleepForTimeInterval:1.05];
        summary("L ignores raise", v);
        require(v.healthIssue && !atomic_load(v.audibleFlag), "ack timeout");
        [v stop];
        summary("after failed raise + stop", v);
        require(state[3].vol < .32f && state[2].vol < .32f && state[2].mute && state[3].mute &&
                !v.unsafeToRestore, "matched muted volumes after failed raise and stop");
        ignoreVolumeOn=0;
        require([v start:&error], "restart from quiet level");
        master(.38f,0);
        changed(2,.15f,0);
        [v stop];
        require(!v.unsafeToRestore && state[2].mute && state[3].mute, "stop during unsettled knob");
        puts("PASS hardware fail-safe, verified attenuation, continuous adjustment, explicit restart.");
        return 0;
    }
}
