#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
@interface PairClock : NSObject
- (BOOL)hold:(AudioDeviceID)device;
- (void)stop;
@end
