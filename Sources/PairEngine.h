#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// Serialize access to each instance except cancelStartup. A pending instance is
/// owned by its startup queue until handed to the UI. Positive delay retards R.
@interface PairEngine : NSObject
+ (NSArray<NSDictionary *> *)outputDevices;
+ (BOOL)blackHoleAvailable;
+ (void)recoverInterruptedRouting;
/// Returns a user-facing reason when recovery is still pending. No playback is started.
+ (nullable NSString *)retryInterruptedRouting;
/// An unsuccessful stop or startup rollback leaves a retryable routing journal.
@property(nonatomic, copy, readonly, nullable) NSString *recoveryIssue;
/// Capture both defaults before an asynchronous public-pair preparation step.
- (void)snapshotStartupDefaults;
/// May be called before or during start from any thread. Discard a cancelled instance.
- (void)cancelStartup;
/// Preflight a public aggregate and its mapped physical destinations.
+ (nullable NSString *)directTestIssueForDevice:(UInt32)device mode:(NSInteger)mode;
@property(nonatomic, readonly, getter=isRunning) BOOL running;
@property(nonatomic, readonly) BOOL systemVolumeMode;
@property(nonatomic) NSInteger delayMilliseconds;
/// Positive dB trims only left; negative dB trims only right. Range −12…+12 dB, unity at zero.
@property(nonatomic) double channelBalanceDB;
/// BlackHole source frames with absolute amplitude above 0.00001, before test tones and delay.
@property(nonatomic, readonly) uint64_t leftSignalFrames;
@property(nonatomic, readonly) uint64_t rightSignalFrames;
- (BOOL)startWithLeftUID:(NSString *)leftUID rightUID:(NSString *)rightUID error:(NSError **)error;
/// A2DP pairs follow BlackHole through both hardware volumes. Other outputs use driver-scaled loopback.
/// Each speaker receives only its first physical channel.
- (BOOL)startSystemVolumeWithLeftUID:(NSString *)leftUID rightUID:(NSString *)rightUID error:(NSError **)error;
- (void)stop;
/// 1 = left, 2 = right, 3 = three simultaneous pulse pairs.
- (BOOL)requestTest:(NSInteger)mode error:(NSError **)error;
- (void)playTest:(NSInteger)mode;
- (nullable NSString *)healthIssue;
@end
NS_ASSUME_NONNULL_END
