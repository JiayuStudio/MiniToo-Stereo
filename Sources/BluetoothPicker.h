#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
/// Main-thread sheet. Only a confirmed pair of distinct, live music outputs
/// invokes the completion. Cancel leaves the caller's assignments untouched.
@interface BluetoothPicker : NSObject
/// After dismissal, once the final preview write has finished, ask the owner
/// to restore its current assignment. Also fires on cancel and partial failure.
@property (nonatomic,copy,nullable) void (^didPreview)(void);
- (void)presentForWindow:(NSWindow *)window
                    left:(NSString * _Nullable)leftUID
                   right:(NSString * _Nullable)rightUID
              completion:(void (^)(NSString *leftUID, NSString *rightUID))done;
- (void)cancel;
@end
NS_ASSUME_NONNULL_END
