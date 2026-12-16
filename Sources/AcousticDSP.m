#import "AcousticDSP.h"
#import <Accelerate/Accelerate.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// Same spectrum and envelope on both speakers. Irregular gaps and the reversed
// middle pair identify the two trains without knowing when capture began.
enum { Rounds = 3 };
// At a +/-180 ms supported offset the opposite pulses remain separated.
// Shorten the interval over which the Bluetooth clocks are assumed stable.
static const double times[2][Rounds] = {{.350, 1.159, 1.363}, {.651, .843, 1.697}};
static const double sweepSeconds = .096, duration = 1.93;
static const double limitMS = 180., minimumMatch = .185;

static bool validRate(double rate) {
    return isfinite(rate) && rate >= 16000 && rate <= 192000;
}
static size_t emission(int side, int round, double rate) {
    return (size_t)llround(times[side][round] * rate);
}
static float sweep(double t) {
    // Short Hann ramps suppress clicks. The same continuous-time definition
    // generates the matched filter on the microphone's own sample grid.
    double edge = fmin(1., fmin(t, sweepSeconds - t) / .012);
    double window = .5 - .5 * cos(M_PI * edge);
    return (float)(window * sin(2. * M_PI * t * (850. + .5 * (7100. - 850.) * t / sweepSeconds)));
}
size_t AcousticFrameCount(double rate) {
    return validRate(rate) ? (size_t)llround(duration * rate) : 0;
}
bool AcousticGenerate(float *stereo, size_t frames, double rate) {
    if (!stereo || !validRate(rate) || frames != AcousticFrameCount(rate)) return false;
    memset(stereo, 0, sizeof(float) * frames * 2);
    const size_t count = (size_t)ceil(sweepSeconds * rate);
    const size_t first = 2 * emission(0, 0, rate);
    float peak = 0;
    for (size_t i = 0; i < count; ++i) {
        float x = sweep(i / rate);
        stereo[first + 2*i] = x;
        peak = fmaxf(peak, fabsf(x));
    }
    if (peak <= 0) return false;
    for (size_t i = 0; i < count; ++i) stereo[first + 2*i] /= peak;
    for (int side = 0; side < 2; ++side)
        for (int j = 0; j < Rounds; ++j) {
            size_t start = 2 * emission(side, j, rate) + side;
            if (start == first) continue;
            for (size_t i = 0; i < count; ++i) stereo[start + 2*i] = stereo[first + 2*i];
        }
    return true;
}

// Linear convolution with a reversed chirp. Normalize against the actual
// energy of each candidate window so a nearby box cannot mask the other.
static float *matched(const float *mono, size_t frames, size_t length, double rate) {
    size_t count = frames - length + 1, n = 1;
    vDSP_Length power = 0;
    while (n < frames + length - 1) { n <<= 1; ++power; }
    FFTSetup setup = vDSP_create_fftsetup(power, kFFTRadix2);
    float *work = calloc(4*n, sizeof(float));
    float *score = calloc(count, sizeof(float));
    if (!setup || !work || !score) {
        if (setup) vDSP_destroy_fftsetup(setup);
        free(work);
        free(score);
        return NULL;
    }
    DSPSplitComplex mic = {work, work+n}, kernel = {work+2*n, work+3*n};
    // One-pole highpass reduces rumble and rejects microphone DC. Apply the
    // identical filter to the known reference, with no extra time shift.
    double decay = exp(-2 * M_PI * 450. / rate), mean = 0., referenceEnergy = 0.;
    for (size_t i = 0; i < frames; ++i) {
        float sample = mono[i];
        mic.realp[i] = (float)(sample - mean);
        mean += (1. - decay) * (sample - mean);
    }
    // Reuse the output until convolution is ready to avoid another full buffer.
    double local = 0.;
    for (size_t i = 0; i < frames; ++i) {
        local += (double)mic.realp[i] * mic.realp[i];
        if (i >= length) local -= (double)mic.realp[i-length] * mic.realp[i-length];
        if (i + 1 >= length) score[i+1-length] = (float)fmax(0., local);
    }
    mean = 0.;
    for (size_t i = 0; i < length; ++i) {
        double x = sweep(i / rate);
        float y = (float)(x - mean);
        mean += (1. - decay) * (x - mean);
        kernel.realp[length-1-i] = y;
        referenceEnergy += (double)y * y;
    }
    vDSP_fft_zip(setup, &mic, 1, power, FFT_FORWARD);
    vDSP_fft_zip(setup, &kernel, 1, power, FFT_FORWARD);
    for (size_t i = 0; i < n; ++i) {
        float a = mic.realp[i], b = mic.imagp[i];
        mic.realp[i] = a * kernel.realp[i] - b * kernel.imagp[i];
        mic.imagp[i] = a * kernel.imagp[i] + b * kernel.realp[i];
    }
    vDSP_fft_zip(setup, &mic, 1, power, FFT_INVERSE);
    for (size_t i = 0; i < count; ++i) {
        double energy = score[i];
        double correlation = fabs(mic.realp[i+length-1]) / n;
        score[i] = energy > length * 1.e-12 ?
            (float)fmin(1., correlation / sqrt(energy * referenceEnergy)) : 0;
    }
    vDSP_destroy_fftsetup(setup);
    free(work);
    return score;
}

typedef struct {
    int index[Rounds];
    double strength, weakest;
} PeakTrain;

static int maximum(const float *score, int n, int center, int radius) {
    int lo = center - radius, hi = center + radius;
    if (lo < 1) lo = 1;
    if (hi >= n-1) hi = n-2;
    if (lo > hi) return -1;
    int best = lo;
    for (int i = lo+1; i <= hi; ++i) if (score[i] > score[best]) best = i;
    return best;
}
static double refined(const float *score, int i) {
    double l = score[i-1], c = score[i], r = score[i+1];
    double d = 2 * (2*c-l-r);
    return i + (d > 0 ? fmax(-.5, fmin(.5, (r-l)/d)) : 0.);
}
// Verify all three arrivals against the known inter-round separations. A
// second similarly strong path at a different lag makes calibration unsafe.
static AcousticStatus train(const float *score, int n, double rate,
                            const double when[Rounds], PeakTrain *best) {
    const int tolerance = (int)ceil(.005 * rate);
    const int separate = (int)ceil(.00062 * rate);
    int delta[Rounds];
    for (int j = 0; j < Rounds; ++j) delta[j] = (int)llround((when[j]-when[0]) * rate);
    double alternate = 0.;
    for (int i = 1; i < n-1 && i+delta[Rounds-1]-tolerance < n; ++i) {
        if (score[i] < minimumMatch || score[i] < score[i-1] || score[i] <= score[i+1]) continue;
        PeakTrain t = {.index={i}, .strength=score[i], .weakest=score[i]};
        for (int j = 1; j < Rounds; ++j) {
            int p = maximum(score, n, i+delta[j], tolerance);
            if (p < 0 || score[p] < minimumMatch) { t.strength = 0; break; }
            t.index[j] = p;
            t.strength += score[p];
            t.weakest = fmin(t.weakest, score[p]);
        }
        if (!t.strength) continue;
        t.strength = .5 * (t.weakest + t.strength / Rounds);
        bool distinct = abs(i-best->index[0]) >= separate;
        if (t.strength > best->strength) {
            if (distinct) alternate = fmax(alternate, best->strength);
            *best = t;
        } else if (distinct) alternate = fmax(alternate, t.strength);
    }
    if (!best->strength) return AcousticWeak;
    if (alternate > best->strength * .76) return AcousticAmbiguous;
    for (int j = 0; j < Rounds; ++j) {
        int p = best->index[j], span = (int)ceil(.048 * rate);
        int a = maximum(score, n, p-span, span-separate);
        int b = maximum(score, n, p+span, span-separate);
        if ((a >= 0 && score[a] > .72 * score[p]) ||
            (b >= 0 && score[b] > .72 * score[p])) return AcousticAmbiguous;
    }
    return AcousticOK;
}

AcousticEstimate AcousticMeasure(const float *mono, size_t frames, double captureRate, double playbackRate) {
    AcousticEstimate result = {.status=AcousticInvalid};
    if (!mono || !validRate(captureRate) || !validRate(playbackRate) ||
        frames < 2.3*captureRate || frames > 15.*captureRate) return result;
    for (size_t i = 0; i < frames; ++i) if (!isfinite(mono[i]) || fabsf(mono[i]) > 16) return result;
    size_t length = (size_t)ceil(sweepSeconds*captureRate);
    float *score = matched(mono, frames, length, captureRate);
    if (!score) return result;
    double when[2][Rounds], residual[2][Rounds], meanT[2] = {0}, meanD[2] = {0};
    double quality = 1., slopeNumerator = 0., slopeDenominator = 0.;
    PeakTrain match[2] = {0};
    for (int s = 0; s < 2; ++s) {
        for (int j = 0; j < Rounds; ++j)
            when[s][j] = emission(s, j, playbackRate) / playbackRate;
        result.status = train(score, (int)(frames - length + 1), captureRate, when[s], &match[s]);
        if (result.status != AcousticOK) { free(score); return result; }
        quality = fmin(quality, match[s].weakest);
        for (int j = 0; j < Rounds; ++j) {
            double t = when[s][j];
            double offset = refined(score, match[s].index[j]) / captureRate - t;
            residual[s][j] = offset;
            meanD[s] += offset / Rounds;
            meanT[s] += t / Rounds;
        }
        for (int j = 0; j < Rounds; ++j) {
            double dt = when[s][j] - meanT[s];
            slopeNumerator += dt*(residual[s][j] - meanD[s]);
            slopeDenominator += dt*dt;
        }
    }
    free(score);
    // Estimate one shared timebase error while keeping an independent intercept
    // for each speaker. No assumption about absolute mic or Bluetooth latency.
    double slope = slopeNumerator/slopeDenominator;
    double low = INFINITY, high = -INFINITY, sum = 0., worst = 0.;
    for (int j = 0; j < Rounds; ++j) {
        double gap = when[1][j] - when[0][j];
        double ms = 1000. * (residual[1][j]-residual[0][j] - slope*gap) / (1.+slope);
        low = fmin(low, ms);
        high = fmax(high, ms);
        sum += ms;
        for (int s = 0; s < 2; ++s)
            worst = fmax(worst, fabs(residual[s][j] - meanD[s] - slope*(when[s][j]-meanT[s])));
    }
    result.pairs = Rounds;
    result.spreadMS = high-low;
    if (fabs(slope) > .0015 || worst > .00085 || result.spreadMS > 1.0) {
        result.status = AcousticUnstable;
    } else if (fabs(sum/Rounds) > limitMS) {
        result.status = AcousticOutOfRange;
    } else {
        result.status = AcousticOK;
        result.delayMS = sum/Rounds;
        result.confidence = fmin(1., sqrt(quality)) * (1. - .25 * result.spreadMS);
    }
    return result;
}
