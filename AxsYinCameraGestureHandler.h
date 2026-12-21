#import <Foundation/Foundation.h>

@interface AxsYinCameraGestureHandler : NSObject

+ (instancetype)axs_yincamera_sharedHandler;
- (void)axs_yincamera_prepareVolumeSnapshotForUp:(BOOL)up;
- (void)axs_yincamera_pressVolumeUpWithActions:(id)actions;
- (void)axs_yincamera_pressVolumeDownWithActions:(id)actions;

- (void)axs_yincamera_releaseVolumeUp;
- (void)axs_yincamera_releaseVolumeDown;

- (void)axs_yincamera_noteLockButtonDown;
- (void)axs_yincamera_noteLockButtonUp;
- (void)axs_yincamera_noteScreenshotTriggered;

@property (nonatomic, assign) BOOL pressUpTrackingAvailable;

@end
