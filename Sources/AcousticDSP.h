#pragma once
#include <stdbool.h>
#include <stddef.h>

typedef enum {
    AcousticOK = 0,
    AcousticInvalid,
    AcousticWeak,
    AcousticAmbiguous,
    AcousticUnstable,
    AcousticOutOfRange
} AcousticStatus;

typedef struct {
    AcousticStatus status;
    double delayMS;     // R arrival minus L arrival, after removing emission spacing.
                        // Positive means R is later. Apply a delay to L in that case.
    double confidence;  // 0...1, useful only when status == AcousticOK.
    double spreadMS;    // Largest minus smallest per-pair estimate.
    int pairs;          // Number of usable L/R observations, at most three.
} AcousticEstimate;

// Allocate 2 * AcousticFrameCount(rate) floats. The stereo waveform has unit peak.
// Apply playback gain externally. The first 350 ms are silent.
size_t AcousticFrameCount(double playbackRate);
bool AcousticGenerate(float *interleavedStereo, size_t frames, double playbackRate);

// Off the realtime thread. Supply the entire mono capture, including any lead-in
// and enough tail for all six pulses. Only AcousticOK permits applying a delay.
AcousticEstimate AcousticMeasure(const float *mono, size_t frames,
                                 double captureRate, double playbackRate);
