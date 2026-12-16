// Embed the shipping IOProc in the test executable, without exposing test-only API.
#import "../Sources/PairEngine.m"

enum { Block = 127, Outputs = 3 };
typedef struct {
    UInt32 count;
    AudioBuffer buffers[Outputs];
} ThreeBuffers;

static void require(BOOL ok, const char *message) {
    if (!ok) {
        fprintf(stderr, "FAIL — %s\n", message);
        exit(1);
    }
}

static float sample(unsigned frame, unsigned side) {
    // Different signs and non-repeating short-window patterns expose crossfeed and frame shifts.
    float value = (float)((frame * (side + 5) + side * 37) % 251 + 1) / 512;
    return side == 0 ? value : -value;
}

static void checkMapping(double rate, int delayMS, BOOL splitInput) {
    int shift = (int)llround(rate * abs(delayMS) / 1000);
    RenderState state = {0};
    state.rate = rate;
    state.inputCount = splitInput ? 2 : 1;
    state.inputs[0].channels = splitInput ? 1 : 2;
    state.inputs[1].channels = 1;
    state.inputBuffer[1] = splitInput ? 1 : 0;
    state.inputChannel[1] = splitInput ? 0 : 1;
    state.outputCount = Outputs;
    state.outputs[0] = (Stream){2, 0, Silent};
    state.outputs[1] = (Stream){2, 2, Left};
    state.outputs[2] = (Stream){2, 4, Right};
    state.capacity = (UInt32)shift + Block + 1;
    state.ringL = calloc(state.capacity, sizeof(float));
    state.ringR = calloc(state.capacity, sizeof(float));
    require(state.ringL && state.ringR, "ring allocation");
    state.previousDelay = delayMS < 0 ? -shift : shift;
    atomic_store(&state.wantedDelay, state.previousDelay);

    float stereo[2 * Block], right[Block], result[Outputs][2 * Block];
    ThreeBuffers input = {state.inputCount};
    input.buffers[0] = (AudioBuffer){state.inputs[0].channels, sizeof(float) * Block * state.inputs[0].channels, stereo};
    input.buffers[1] = (AudioBuffer){1, sizeof(right), right};
    ThreeBuffers output = {Outputs};
    for (unsigned i = 0; i < Outputs; ++i)
        output.buffers[i] = (AudioBuffer){2, sizeof(result[i]), result[i]};

    // Cross at least two ring wrap points and multiple callback boundaries.
    for (unsigned start = 0; start < 3 * state.capacity; start += Block) {
        for (unsigned f = 0; f < Block; ++f) {
            if (splitInput) {
                stereo[f] = sample(start + f, 0);
                right[f] = sample(start + f, 1);
            } else {
                stereo[2 * f] = sample(start + f, 0);
                stereo[2 * f + 1] = sample(start + f, 1);
            }
        }
        memset(result, 0xFF, sizeof(result));
        render(0, NULL, (AudioBufferList *)&input, NULL, (AudioBufferList *)&output, NULL, &state);
        require(!atomic_load(&state.invalidBuffers), "valid buffer list rejected");
        require(atomic_load(&state.lastRender) != 0, "render heartbeat missing");
        for (unsigned f = 0; f < Block; ++f) {
            for (unsigned side = 0; side < 2; ++side) {
                unsigned offset = ((side == 0 && delayMS < 0) || (side == 1 && delayMS > 0)) ? (unsigned)shift : 0;
                float expected = start + f < offset ? 0 : sample(start + f - offset, side);
                for (unsigned lane = 0; lane < 2; ++lane) {
                    require(result[side + 1][2 * f + lane] == expected, "incorrect side, sample offset, or speaker lane");
                    require(result[0][2 * f + lane] == 0, "signal fed back into the capture device");
                }
            }
        }
    }

    // A user-requested speaker test replaces program material, then releases it.
    if (delayMS == 0) {
        float pulse[] = {0.125f, 0.25f};
        state.pulse = pulse;
        state.pulseFrames = 2;
        state.beatFrames = 12;
        for (int mode = 1; mode <= 3; ++mode) {
            atomic_store(&state.requestedTest, mode);
            render(0, NULL, (AudioBufferList *)&input, NULL, (AudioBufferList *)&output, NULL, &state);
            for (unsigned f = 0; f < Block; ++f) {
                for (unsigned side = 0; side < 2; ++side) {
                    BOOL pulseActive = f < 3 * state.beatFrames && f % state.beatFrames < 2 && (mode & (1 << side));
                    float expected = f >= 3 * state.beatFrames ? stereo[2 * f + side] : (pulseActive ? pulse[f % state.beatFrames] : 0);
                    require(result[side + 1][2 * f] == expected && result[side + 1][2 * f + 1] == expected,
                            "speaker test wrong side, pulse spacing, or program resumption");
                }
            }
            require(!state.testMode, "calibration pulse remains active");
        }
        puts("PASS — left, right and simultaneous pulses end after three beats; program audio resumes.");
    }

    input.buffers[0].mDataByteSize -= sizeof(float);
    memset(result, 0xFF, sizeof(result));
    render(0, NULL, (AudioBufferList *)&input, NULL, (AudioBufferList *)&output, NULL, &state);
    require(atomic_load(&state.invalidBuffers), "unexpected stream layout went undetected");
    for (unsigned i = 0; i < Outputs; ++i)
        for (unsigned lane = 0; lane < 2 * Block; ++lane)
            require(result[i][lane] == 0, "malformed input should silence every output");
    free(state.ringL);
    free(state.ringR);
    printf("PASS — %.0f Hz, %d ms = %d frames, %s input, both speaker lanes, feedback silence, layout-change silence.\n",
           rate, delayMS, shift, splitInput ? "planar" : "interleaved");
}

// HAL can expose two channels in one stream or as two mono streams for a speaker.
static void checkSystemVolume(BOOL monoStreams) {
    enum { Frames = 8, MaxBuffers = 5 };
    typedef struct { UInt32 count; AudioBuffer buffers[MaxBuffers]; } Buffers;
    RenderState state = {0};
    _Atomic(float) testGain = .25f;
    state.systemVolumeMode = YES;
    state.testGain = &testGain;
    state.inputCount = 1;
    state.inputs[0].channels = 2;
    state.inputChannel[1] = 1;
    state.outputCount = monoStreams ? 5 : 3;
    state.outputs[0] = (Stream){2, 0, Silent};
    state.leftFirstChannel = 2;
    state.rightFirstChannel = 4;
    if (monoStreams) {
        state.outputs[1] = (Stream){1, 2, Left};
        state.outputs[2] = (Stream){1, 3, Left};
        state.outputs[3] = (Stream){1, 4, Right};
        state.outputs[4] = (Stream){1, 5, Right};
    } else {
        state.outputs[1] = (Stream){2, 2, Left};
        state.outputs[2] = (Stream){2, 4, Right};
    }
    float ringL[Frames], ringR[Frames], pulse[Frames], source[Frames][2];
    float result[MaxBuffers][2 * Frames];
    state.capacity = Frames;
    state.ringL = ringL;
    state.ringR = ringR;
    state.pulse = pulse;
    state.pulseFrames = Frames;
    state.beatFrames = Frames;
    Buffers input = {1, {{2, sizeof(source), source}}}, output = {state.outputCount};
    for (UInt32 i = 0; i < output.count; i++) {
        UInt32 channels = state.outputs[i].channels;
        output.buffers[i] = (AudioBuffer){channels, channels * Frames * sizeof(float), result[i]};
    }
    for (unsigned f = 0; f < Frames; f++) {
        source[f][0] = sample(f, 0) * .25f;
        source[f][1] = sample(f, 1) * .25f;
        pulse[f] = .125f;
    }
    // Mute cancels the sequence. Unmute immediately restores only the program.
    for (int block = 0; block <= 4; block++) {
        if (block == 1) atomic_store(&state.requestedTest, 2);
        if (block == 2) atomic_store(&testGain, 0);
        if (block == 3) atomic_store(&testGain, .5f);
        memset(result, 0xff, sizeof(result));
        render(0, NULL, (AudioBufferList *)&input, NULL, (AudioBufferList *)&output, NULL, &state);
        require(!atomic_load(&state.invalidBuffers), "system-volume stream layout rejected");
        for (unsigned i = 0; i < output.count; i++) {
            Stream st = state.outputs[i];
            for (unsigned f = 0; f < Frames; f++) {
                for (unsigned ch = 0; ch < st.channels; ch++) {
                    UInt32 physical = st.first + ch;
                    float expected = 0;
                    if (block == 0 || block >= 3) {
                        if (physical == 2) expected = source[f][0];
                        if (physical == 4) expected = source[f][1];
                    } else if (physical == 4) {
                        expected = pulse[f] * atomic_load(&testGain);
                    }
                    require(result[i][f * st.channels + ch] == expected,
                            "system volume: altered media gain, extra physical lane, or incorrect test volume/mute");
                }
            }
        }
    }
    require(!state.testMode, "system-volume test did not release");
    // BlackHole delivers silent program PCM while the native system control is muted.
    memset(source, 0, sizeof(source));
    memset(result, 0xff, sizeof(result));
    atomic_store(&testGain, 0);
    render(0, NULL, (AudioBufferList *)&input, NULL, (AudioBufferList *)&output, NULL, &state);
    for (unsigned i = 0; i < output.count; i++)
        for (unsigned j = 0; j < state.outputs[i].channels * Frames; j++)
            require(result[i][j] == 0, "system-volume silence produced nonzero output");
    printf("PASS — system volume, %s speaker streams, first physical lanes only, media gain, live test attenuation and mute.\n",
           monoStreams ? "mono" : "stereo");
}

static void checkBluetoothHardwareGate(void) {
    enum { Frames = 16 };
    _Atomic(bool) audible = false;
    RenderState state = {0};
    state.hardwareAudible = &audible;
    state.systemVolumeMode = YES;
    state.inputCount = 1;
    state.inputs[0] = (Stream){2, 0, Silent};
    state.inputChannel[1] = 1;
    state.outputCount = 2;
    state.leftFirstChannel = 0;
    state.rightFirstChannel = 2;
    state.outputs[0] = (Stream){2, 0, Left};
    state.outputs[1] = (Stream){2, 2, Right};
    float left[Frames][2], right[Frames][2], source[Frames][2], ringL[Frames], ringR[Frames], pulse[Frames];
    state.capacity = Frames; state.ringL = ringL; state.ringR = ringR;
    state.beatFrames = state.pulseFrames = Frames; state.pulse = pulse;
    ThreeBuffers in = {1, {{2, sizeof(source), source}}};
    ThreeBuffers out = {2, {{2, sizeof(left), left}, {2, sizeof(right), right}}};
    for (unsigned f = 0; f < Frames; ++f) {
        source[f][0] = sample(f, 0);
        source[f][1] = sample(f, 1);
        pulse[f] = .125f;
    }
    // First run is gated before hardware is synchronized. Also mute during a
    // left test and try a fresh right test while muted. Neither can escape later.
    for (unsigned block = 0; block < 6; block++) {
        BOOL open = block == 1 || block == 2 || block == 5;
        atomic_store(&audible, open);
        if (block == 2) atomic_store(&state.requestedTest, 1);
        if (block == 4) atomic_store(&state.requestedTest, 2);
        memset(left, 0xff, sizeof(left)); memset(right, 0xff, sizeof(right));
        render(0, NULL, (AudioBufferList *)&in, NULL, (AudioBufferList *)&out, NULL, &state);
        require(!atomic_load(&state.invalidBuffers), "A2DP tap layout rejected");
        require(atomic_load(&state.lastRender), "closed gate lost IO heartbeat");
        for (unsigned f = 0; f < Frames; ++f) {
            float l = !open ? 0 : (block == 2 ? pulse[f] : source[f][0]);
            float r = !open || block == 2 ? 0 : source[f][1];
            require(left[f][0] == l && right[f][0] == r && !left[f][1] && !right[f][1],
                    "A2DP unscaled PCM, single lanes, mute or pending tone incorrect");
        }
    }
    puts("PASS — stereo pre-fader tap to two A2DP outputs, unity program and tone, hardware readiness/mute gate.");
}

static void checkAlertsOwnership(void) {
    NSString *l = @"left", *r = @"right", *pair = @"com.jiayustudio.minitoo.midi.bt.current";
    require(routeAlertsWithPair(l, @"other", l, r, nil) && routeAlertsWithPair(r, @"other", l, r, nil),
            "an alert routed directly to a member must follow the pair");
    require(routeAlertsWithPair(@"shared", @"shared", l, r, nil), "alerts shared with former default must follow");
    require(routeAlertsWithPair(pair, @"other", l, r, @[r,l]), "matching public aggregate alerts not recognized");
    require(!routeAlertsWithPair(pair, @"other", l, r, @[l,@"unrelated"]) &&
            !routeAlertsWithPair(@"other", @"original", l, r, nil), "unrelated alert routing would be changed");
    puts("PASS — alert routing follows only the original shared default, either selected speaker or their own public aggregate.");
}

static void checkChannelBalance(BOOL systemVolume) {
    enum { Frames = 64 };
    RenderState s = {0};
    s.rate = 48000; s.inputCount = 1; s.inputs[0].channels = 2; s.inputChannel[1] = 1;
    s.outputCount = 2; s.leftFirstChannel = 0; s.rightFirstChannel = 2;
    s.outputs[0] = (Stream){2, 0, Left}; s.outputs[1] = (Stream){2, 2, Right};
    _Atomic(bool) audible = true;
    s.systemVolumeMode = systemVolume; s.hardwareAudible = systemVolume ? &audible : NULL;
    float src[Frames][2], outL[Frames][2], outR[Frames][2], ringL[Frames], ringR[Frames], pulse[Frames];
    s.capacity = Frames; s.ringL = ringL; s.ringR = ringR;
    s.beatFrames = s.pulseFrames = Frames; s.pulse = pulse;
    for (unsigned f=0; f<Frames; f++) { src[f][0] = .5f; src[f][1] = -.5f; pulse[f] = .25f; }
    ThreeBuffers in = {1, {{2,sizeof(src),src}}};
    ThreeBuffers out = {2, {{2,sizeof(outL),outL},{2,sizeof(outR),outR}}};
    initializeBalance(&s, 6);
    float previousCut = balanceCut(6);
    float maxStep = 2 * (1.0f - powf(10,-12.0f/20)) / (float)s.balanceRampFrames + .000003f;
    for (unsigned block=0; block<39; block++) {
        if (block == 1) atomic_store(&s.requestedTest, 3); // both sides of the same test pulse
        if (block == 4) atomic_store(&s.wantedBalance, balanceCut(-12));
        if (block == 13) atomic_store(&s.wantedBalance, balanceCut(0));
        if (block == 22) atomic_store(&s.wantedBalance, balanceCut(12));
        if (block == 24) atomic_store(&s.wantedBalance, balanceCut(-6)); // retarget during a ramp
        if (block == 33 && systemVolume) {
            atomic_store(&audible, false);
            atomic_store(&s.wantedBalance, balanceCut(3));
            atomic_store(&s.requestedTest, 3);
        }
        if (block == 34 && systemVolume) atomic_store(&audible,true);
        render(0,NULL,(AudioBufferList *)&in,NULL,(AudioBufferList *)&out,NULL,&s);
        require(!atomic_load(&s.invalidBuffers),"valid balance test buffers rejected");
        for (unsigned f=0; f<Frames; ++f) {
            BOOL pulseBlock = block >= 1 && block <= 3;
            float l = outL[f][0], r = outR[f][0];
            require(outL[f][1] == (systemVolume ? 0 : l) && outR[f][1] == (systemVolume ? 0 : r),
                    "balance changed speaker lane routing");
            if (block==33 && systemVolume) {
                require(l == 0 && r == 0,"balance bypassed hardware mute");
                previousCut=balanceCut(3); continue;
            }
            float lg=l/(pulseBlock ? .25f : .5f), rg=r/(pulseBlock ? .25f : -.5f);
            require(lg <= 1 && rg <= 1 && (lg == 1 || rg == 1),"balance boosted or attenuated both sides");
            float cut = rg-lg;
            require(fabsf(cut-previousCut)<maxStep,"balance changed discontinuously across a frame or buffer boundary");
            previousCut=cut;
            if (block<=3) require(fabsf(lg-powf(10,-6.0f/20))<.000002f && rg==1,"initial left trim or test pulse incorrect");
            if (block==12) require(lg==1 && fabsf(rg-powf(10,-12.0f/20))<.000002f,"right trim or ramp duration incorrect");
            if (block==21) require(l==src[f][0] && r==src[f][1],"zero balance must be sample transparent");
            if (block==32) require(lg==1 && fabsf(rg-powf(10,-6.0f/20))<.000002f,"retargeted ramp failed to settle");
            if (block>=34 && systemVolume)
                require(fabsf(lg-powf(10,-3.0f/20))<.000002f && rg==1,"unmute used stale gain or replayed a muted pulse");
        }
    }
    printf("PASS — %s balance: startup, positive/negative trim, test tones, 10 ms ramps, mid-ramp changes and unity.\n",
           systemVolume ? "system" : "compatibility");
}

int main(void) {
    @autoreleasepool {
        PairEngine *engine = [PairEngine new];
        require(engine.channelBalanceDB == 0, "balance must default to unity");
        engine.channelBalanceDB = 20; require(engine.channelBalanceDB == 12, "positive balance limit");
        engine.channelBalanceDB = -20; require(engine.channelBalanceDB == -12, "negative balance limit");
        engine.channelBalanceDB = NAN; require(engine.channelBalanceDB == -12, "nonfinite balance changed valid trim");
        checkChannelBalance(NO);
        checkChannelBalance(YES);
        checkBluetoothHardwareGate();
        checkAlertsOwnership();
        checkSystemVolume(NO);
        checkSystemVolume(YES);
        checkMapping(44100, 0, NO);
        checkMapping(44100, 10, NO);
        checkMapping(48000, -7, YES);
        checkMapping(48000, 250, YES);
    }
    return 0;
}
