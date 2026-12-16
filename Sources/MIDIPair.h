#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>

NS_ASSUME_NONNULL_BEGIN

@interface MIDIPair : NSObject
/// Port survives a USB reset. The connection ID changes after USB re-enumeration.
+ (nullable NSString *)usbPortIdentityForUID:(NSString *)uid;
+ (nullable NSString *)usbConnectionIdentityForUID:(NSString *)uid;
/// Resolve Divoom roles from the saved physical ports before trusting a reused serial UID.
/// Also respects the current 1/3 or 3/1 selection on the same devices. No writes.
+ (NSArray<NSString *> * _Nullable)preferredUSBRolesForUIDs:(NSArray<NSString *> *)uids;
/// Poll only while USB mode is selected. Returns physical left/right UIDs after successful repair.
+ (NSArray<NSString *> * _Nullable)repairSelectedUSBIfNeeded;
/// Read-only; returns zero if the device, members or saved left/right routing do not match.
+ (AudioDeviceID)existingLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired;
+ (AudioDeviceID)ensureLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)selectDevice:(AudioDeviceID)device error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
