#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
typedef void (^PairTimeWriter)(NSString *left,NSString *right,BOOL (^current)(void),
                               void (^finished)(BOOL sent,NSString *message));
@interface AutoSync : NSObject
@property(nonatomic,copy,nullable) PairTimeWriter timeWriter;
@property(nonatomic,copy,nullable) BOOL (^deferMeasurement)(void);
@property(nonatomic,readonly,nullable) NSString *timeStatus;
@property(nonatomic) BOOL enabled;
@property(nonatomic,readonly) BOOL busy;
@property(nonatomic,readonly) NSString *status;
- (void)updateDevice:(AudioDeviceID)device left:(nullable NSString*)left right:(nullable NSString*)right;
- (void)recalibrate;
- (void)stop;
@end
NS_ASSUME_NONNULL_END
