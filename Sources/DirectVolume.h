#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>

NS_ASSUME_NONNULL_BEGIN
// Only available when the current output is the app's live Bluetooth MIDI pair.
@interface DirectVolume : NSObject
+ (nullable NSNumber *)levelForDevice:(AudioDeviceID)device muted:(BOOL *)muted;
+ (BOOL)setLevel:(float)level muted:(BOOL)muted device:(AudioDeviceID)device error:(NSError **)error;
@end

@interface DirectVolume (Keys)
+ (void)installVolumeKeySupport;
+ (void)submitLevel:(float)level muted:(BOOL)muted device:(AudioDeviceID)device
         completion:(void (^)(NSError * _Nullable error))completion;
@end
NS_ASSUME_NONNULL_END
