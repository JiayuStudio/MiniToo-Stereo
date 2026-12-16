// Pure signal simulation. Link Sources/AcousticDSP.m and Accelerate.
#import "../Sources/AcousticDSP.h"
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void check(int condition, const char *name) {
    if (!condition) {
        fprintf(stderr, "FAIL acoustic: %s\n", name);
        exit(1);
    }
}
static uint32_t randomState = 5;
static double noise(void) {
    randomState = 1664525u * randomState + 1013904223u;
    return ((double)(randomState >> 8)/8388608.) - 1.;
}
static float resample(const float *stereo, size_t n, int side, double index) {
    if (index < 0 || index >= n-1) return 0;
    size_t first = (size_t)index;
    double frac = index-first;
    return (float)(stereo[first*2+side]*(1.-frac) + stereo[first*2+side+2]*frac);
}
typedef enum { Dry, Room, MissingLeft, MissingRight, MissingOne, TooNoisy,
               Music, StrongEcho, Wandering, Late, Invert, DoubleTake } Scene;

static AcousticEstimate simulate(double hz, double rate, double deltaMS, double origin,
                                 double ppm, Scene scene) {
    size_t n = AcousticFrameCount(hz), count = (size_t)(5.1 * rate);
    float *stereo = calloc(n*2, sizeof(float)), *mic = calloc(count, sizeof(float));
    check(stereo && mic && AcousticGenerate(stereo, n, hz), "allocate/generate");
    float peak[2] = {0};
    for (size_t i = 0; i < n; ++i) {
        check(!stereo[i*2] || !stereo[i*2+1], "exclusive excitation");
        if (i < .350*hz) check(!stereo[i*2] && !stereo[i*2+1], "silent preroll");
        for (int s=0;s<2;++s) peak[s] = fmaxf(peak[s],fabsf(stereo[i*2+s]));
    }
    check(peak[0] == 1 && peak[1] == 1 && n <= hz * 3.6, "unit peak and duration");
    double lp[2] = {0};
    for (size_t i = 0; i < count; ++i) {
        double t = i / (rate*(1.+ppm*1.e-6)) - origin;
        double out = (scene == TooNoisy ? .13 : .00085)*noise();
        if (scene == Music || scene == Room) {
            // Synthetic chord, bass, high harmonics and a changing attack pattern.
            double env = exp(-3*fmod(t+3., .447));
            double chord = sin(2*M_PI*220*t) + .7*sin(2*M_PI*329.63*t) +
                           .5*sin(2*M_PI*523.25*t) + .35*sin(2*M_PI*1567.98*t);
            out += env * (scene == Music ? .12 : .004) * chord;
        }
        for (int side = 0; side < 2; ++side) {
            if (scene == Music || (scene == MissingLeft && !side) || (scene == MissingRight && side)) continue;
            double sourceTime = t - (side ? deltaMS / 1000. : 0.);
            if (scene == MissingOne && side && sourceTime > 1.55) continue;
            if (scene == Wandering && side && sourceTime > .82 && sourceTime < 1.1)
                sourceTime -= .0035;
            double x = resample(stereo, n, side, sourceTime * hz);
            if (scene == Room) {
                x += .24 * resample(stereo, n, side, (sourceTime - (side ? .014 : .0091))*hz);
                x -= .17 * resample(stereo, n, side, (sourceTime - .0037)*hz);
                lp[side] += (x-lp[side]) * (side ? .65 : .52);
                x = lp[side];
            }
            if (scene == StrongEcho && side)
                x += .96 * resample(stereo, n, side, (sourceTime - .008)*hz);
            if (scene == DoubleTake)
                x += .95 * resample(stereo, n, side, (sourceTime - .205)*hz);
            if (scene == Invert && side) x = -x;
            out += x * (scene == TooNoisy ? .001 : (side ? .024 : .059));
        }
        mic[i] = (float)out;
    }
    AcousticEstimate answer = AcousticMeasure(mic, count, rate, hz);
    free(stereo);
    free(mic);
    return answer;
}
static void accepted(double hz, double rate, double delta, double start, double ppm, Scene scene) {
    AcousticEstimate a = simulate(hz,rate,delta,start,ppm,scene);
    printf("acoustic %g -> %g expected %+.3f ms, got %+.4f ms, spread %.4f ms, confidence %.3f, status %d\n",
           hz,rate,delta,a.delayMS,a.spreadMS,a.confidence,a.status);
    fflush(stdout);
    check(a.status == AcousticOK && a.pairs == 3 && a.confidence > .35 &&
          a.confidence <= 1 && fabs(a.delayMS-delta) < .10, "valid estimate within 0.1 ms");
}
static void rejected(Scene scene, AcousticStatus expected) {
    AcousticEstimate r = simulate(44100,48000,scene == Late ? 210. : -16.3,.371,0,scene);
    printf("acoustic reject scene %d with status %d\n",scene,r.status);
    fflush(stdout);
    check(r.status != AcousticOK && r.status == expected && !r.delayMS && !r.confidence, "invalid case must fail closed");
}
int main(void) {
    check(!AcousticFrameCount(NAN) && !AcousticFrameCount(8000) &&
          !AcousticGenerate(NULL, 100, 48000), "invalid generation");
    check(AcousticMeasure(NULL,0,48000,44100).status == AcousticInvalid, "invalid measurement");
    float *empty = calloc(4 * 44100, sizeof(float));
    check(empty && AcousticMeasure(empty,4 * 44100,44100,44100).status == AcousticWeak, "silence");
    empty[33] = NAN;
    check(AcousticMeasure(empty,4 * 44100,44100,44100).status == AcousticInvalid, "bad sample");
    free(empty);
    accepted(44100,48000,0.,.21713,0,Dry);
    accepted(44100,48000,-130.412,.56831,-85,Room);
    accepted(48000,44100,130.819,.35122,125,Room);
    accepted(44100,48000,.275,.28135,0,Room);
    accepted(44100,44100,-.527,.52118,0,Invert);
    accepted(48000,48000,15.228,-.0835,60,Room);
    accepted(48000,96000,-159.731,.925,92,Room);
    accepted(44100,48000,169.57,.107,0,Dry);
    rejected(MissingLeft,AcousticWeak);
    rejected(MissingRight,AcousticWeak);
    rejected(MissingOne,AcousticWeak);
    rejected(TooNoisy,AcousticWeak);
    rejected(Music,AcousticWeak);
    rejected(StrongEcho,AcousticAmbiguous);
    rejected(DoubleTake,AcousticAmbiguous);
    rejected(Wandering,AcousticUnstable);
    rejected(Late,AcousticOutOfRange);
    puts("PASS AcousticDSP: sign, sub-ms accuracy, drift, rate conversion, missing / weak / unstable / ambiguous signals.");
    return 0;
}
