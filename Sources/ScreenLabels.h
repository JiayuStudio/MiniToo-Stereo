#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface ScreenLabels : NSObject
/// Entries have name, canonical address, four-digit suffix and connected.
+ (NSArray<NSDictionary *> *)pairedScreens;
/// Returns an exact paired address from a Core Audio Bluetooth UID (including HFP).
+ (nullable NSString *)addressForAudioUID:(NSString *)uid;
/// Completion covers the two RFCOMM writes, never a claim of RTC readback.
+ (void)sendBeijingTimeLeftUID:(NSString *)left rightUID:(NSString *)right
                       current:(BOOL (^)(void))current completion:(void (^)(BOOL,NSString *))completion;
/// Device acknowledgements are separate; callback runs on the main queue.
+ (void)sendLeft:(NSString *)leftAddress right:(NSString *)rightAddress
      completion:(void (^)(BOOL leftACK, BOOL rightACK, NSString *message))completion;
/// Each snapshot contains 16 measured normalized heights per channel in low-to-high frequency order.
+ (void)sendSpectrumLeft:(NSString *)leftAddress right:(NSString *)rightAddress
               leftBands:(NSArray<NSNumber *> *)leftBands rightBands:(NSArray<NSNumber *> *)rightBands
              completion:(void (^)(BOOL leftACK, BOOL rightACK, NSString *message))completion;
/// Close an in-flight spectrum stream, including during the opening handshake.
+ (void)cancelSpectrum;
@end
NS_ASSUME_NONNULL_END
