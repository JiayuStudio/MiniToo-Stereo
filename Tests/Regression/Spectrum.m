// Drive the production tap callback and peak collector without touching any HAL device.
#import "MiniSpectrum.m"
#include <assert.h>

static double peak(NSArray<NSNumber *> *bands) {
    assert(bands.count == Bands);
    double max = 0;
    for (NSNumber *n in bands) {
        assert(isfinite(n.doubleValue) && n.doubleValue >= 0 && n.doubleValue <= 1);
        max = fmax(max, n.doubleValue);
    }
    return max;
}

static void feed(SpectrumAnalyzer *a, int frames, int side) {
    float stereo[2 * 511];
    AudioBufferList block = {.mNumberBuffers = 1, .mBuffers = {{.mNumberChannels = 2, .mData = stereo}}};
    for (int first = 0; first < frames; ) {
        int n = MIN(frames - first, 511);
        block.mBuffers[0].mDataByteSize = n * 2 * sizeof(float);
        for (int i = 0; i < n; i++) {
            float pulse = 0.1f * sin(2 * M_PI * 440 * (first + i) / a->rate);
            stereo[2 * i] = side == 0 ? pulse : 0;
            stereo[2 * i + 1] = side == 1 ? pulse : 0;
        }
        sampleInput(0, NULL, &block, NULL, NULL, NULL, &a->ring);
        first += n;
        // A deterministic 60 ms analysis cadence, independent of the simulated screen ACK.
        if (a->ring.used >= N / 2 + a->rate * .060) collectPeaks(a);
    }
}

static void run(int rate, int latencyMS, int side) {
    SpectrumAnalyzer *a = newAnalyzer();
    assert(a);
    a->rate = rate;
    a->ring.slot[0] = 0;
    a->ring.slot[1] = 1;
    assert(takePeaks(a) == nil);
    feed(a, rate / 10, side);
    feed(a, rate * (latencyMS - 100) / 1000, -1);
    NSArray *levels = takePeaks(a);
    assert(levels.count == 2);
    double value = peak(levels[side]);
    assert(value > .6 && peak(levels[1 - side]) == 0);
    NSArray *idle = takePeaks(a);
    assert(peak(idle[0]) == 0 && peak(idle[1]) == 0);
    feed(a, rate / 4, -1);
    idle = takePeaks(a);
    assert(peak(idle[0]) == 0 && peak(idle[1]) == 0);
    printf("PASS %d Hz, %c 100 ms transient retained at %d ms (%.4f), opposite and next frames silent\n",
           rate, side == 0 ? 'L' : 'R', latencyMS, value);
    freeAnalyzer(a);
}

int main(void) {
    @autoreleasepool {
        for (NSNumber *rate in @[@44100, @48000]) {
            run(rate.intValue, 850, 0);
            run(rate.intValue, 1650, 1);
            run(rate.intValue, 6000, 0);
        }
    }
    return 0;
}
