#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>

NS_ASSUME_NONNULL_BEGIN
@interface MiniSpectrum : NSObject
- (BOOL)startDevice:(AudioDeviceID)device error:(NSError **)error;
/// Consume the sixteen band peaks per speaker since the last call. Nil until a
/// complete PCM window arrives. Serialize start, levels and stop with each other.
- (nullable NSArray<NSArray<NSNumber *> *> *)levels;
- (void)stop;
@end
NS_ASSUME_NONNULL_END
