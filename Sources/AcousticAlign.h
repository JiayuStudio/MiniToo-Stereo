#import "AcousticProbe.h"

NS_ASSUME_NONNULL_BEGIN
// Signed frames are L extra minus R extra. R arriving later requires delaying L.
BOOL CorrectionFrames(PairLatency *route, AcousticEstimate measured, double *left, double *right);
@interface AcousticAlign : NSObject
@property(nonatomic,readonly) BOOL verified;
@property(nonatomic,readonly) double residual;
@property(nonatomic,readonly,copy) NSString *message;
@property(nonatomic,readonly,nullable) PairLatency *finalRoute;
- (void)run:(PairLatency *)route probe:(AcousticProbe *)probe
     report:(void (^)(NSString *status))report;
@end
NS_ASSUME_NONNULL_END
