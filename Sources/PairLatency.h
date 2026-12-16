#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>

NS_ASSUME_NONNULL_BEGIN

/// A snapshot of the current public MiniToo Bluetooth aggregate, in program L/R order.
/// All latency values are sample frames. Device latency excludes any acoustic measurement.
@interface PairLatency : NSObject
@property(nonatomic, readonly) AudioDeviceID device, leftDevice, rightDevice;
@property(nonatomic, readonly, copy) NSString *leftUID, *rightUID;
@property(nonatomic, readonly) Float64 sampleRate, leftExtraFrames, rightExtraFrames;
@property(nonatomic, readonly) UInt32 leftLatencyFrames, rightLatencyFrames;
@property(nonatomic, readonly) BOOL leftWritable, rightWritable;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Pass both UIDs to guard the application's selection, or nil/nil to infer from HAL.
+ (nullable instancetype)currentLeftUID:(nullable NSString *)left
                              rightUID:(nullable NSString *)right
                                 error:(NSError * _Nullable * _Nullable)error;

/// Absolute Float64 frame values. nil preserves a side. Use the returned fresh snapshot
/// for the next change, including restoring a previous pair of values. Not a realtime API.
/// A stale route or external edit fails closed. A partial write triggers guarded rollback.
- (nullable PairLatency *)applyLeftFrames:(nullable NSNumber *)left
                             rightFrames:(nullable NSNumber *)right
                                   error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
