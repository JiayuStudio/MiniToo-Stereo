#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <math.h>

// Shared by normal control and crash recovery. A non-zero step is never silence.
static const Float32 speakerTolerance = 1.f / 127.f + .001f;
static inline BOOL MiniTooLevelsAligned(Float32 master, Float32 left, Float32 right) {
    return (master == 0) == (left == 0) && (master == 0) == (right == 0) &&
           fabsf(left - master) <= speakerTolerance && fabsf(right - master) <= speakerTolerance &&
           fabsf(left - right) <= speakerTolerance;
}

NS_ASSUME_NONNULL_BEGIN
@interface PairHardwareVolume : NSObject
/// Transition from the exact same active public L/R pair. Set before start.
@property(nonatomic) BOOL continuingDirectPair;
- (instancetype)initWithMaster:(AudioDeviceID)master left:(AudioDeviceID)left right:(AudioDeviceID)right;
- (BOOL)start:(NSError *_Nullable *_Nullable)error;
- (BOOL)audible;
/// Stable storage for an IOProc. Retain this controller until that IOProc has stopped.
- (const _Atomic(bool) *)audibleFlag;
/// Sticky between callbacks so a fast mute / unmute also retires queued tones.
- (_Atomic(bool) *)silencedFlag;
- (nullable NSString *)healthIssue;
/// True when emergency attenuation could not be confirmed on both original UIDs.
@property(nonatomic, readonly) BOOL unsafeToRestore;
- (void)stop;
@end
NS_ASSUME_NONNULL_END
