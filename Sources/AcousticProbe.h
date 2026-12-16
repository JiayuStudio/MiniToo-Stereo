#import "AcousticDSP.h"
#import "PairLatency.h"

NS_ASSUME_NONNULL_BEGIN
// No capture or playback unless the active output still matches the snapshot.
// All methods except cancel are called on a non-realtime serial worker.
@interface AcousticProbe : NSObject
- (void)cancel;
@property(nonatomic, readonly) BOOL cancelled;
- (BOOL)measure:(PairLatency *)route peak:(float)amplitude
        result:(AcousticEstimate *)result error:(NSError * _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
