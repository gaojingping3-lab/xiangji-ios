#import "AxsYinCameraGestureHandler.h"
#import "AxsYinCameraConfig.h"
#import "AxsYinCameraKeyState.h"
#import "AxsYinCameraRecorder.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>
#import <mach/mach_time.h>
#import <objc/message.h>
#import <objc/runtime.h>

static double AxsYinCameraNow(void) {
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        mach_timebase_info(&timebase);
    });
    return (double)mach_absolute_time() * timebase.numer / timebase.denom / 1000000000.0;
}

static BOOL AxsYinCameraReadSystemVolume(float *outVolume, NSString * __autoreleasing *outCategory) {
    if (!outVolume) {
        return NO;
    }
    @try {
        Class controllerClass = NSClassFromString(@"AVSystemController");
        SEL sharedSel = NSSelectorFromString(@"sharedAVSystemController");
        if (controllerClass && [controllerClass respondsToSelector:sharedSel]) {
            id controller = ((id (*)(id, SEL))objc_msgSend)(controllerClass, sharedSel);
            if (controller) {
                SEL activeSel = NSSelectorFromString(@"getActiveCategoryVolume:andName:");
                if ([controller respondsToSelector:activeSel]) {
                    float vol = -1.0f;
                    NSString * __autoreleasing cat = nil;
                    BOOL ok = ((BOOL (*)(id, SEL, float *, NSString * __autoreleasing *))objc_msgSend)(
                        controller, activeSel, &vol, &cat);
                    if (ok && vol >= 0.0f && vol <= 1.0f &&
                        [cat isKindOfClass:[NSString class]] && cat.length > 0) {
                        *outVolume = vol;
                        if (outCategory) {
                            *outCategory = cat;
                        }
                        return YES;
                    }
                }
                SEL getSel = NSSelectorFromString(@"getVolume:forCategory:");
                if ([controller respondsToSelector:getSel]) {
                    float vol = -1.0f;
                    BOOL ok = ((BOOL (*)(id, SEL, float *, NSString *))objc_msgSend)(
                        controller, getSel, &vol, @"Audio/Video");
                    if (ok && vol >= 0.0f && vol <= 1.0f) {
                        *outVolume = vol;
                        if (outCategory) {
                            *outCategory = @"Audio/Video";
                        }
                        return YES;
                    }
                }
            }
        }
    } @catch (NSException *exception) {
    }
    @try {
        float vol = [[AVAudioSession sharedInstance] outputVolume];
        if (vol >= 0.0f && vol <= 1.0f) {
            *outVolume = vol;
            if (outCategory) {
                *outCategory = @"Audio/Video";
            }
            return YES;
        }
    } @catch (NSException *exception) {
    }
    return NO;
}

static void AxsYinCameraApplySystemVolume(float volume, NSString *category) {
    float clamped = volume < 0.0f ? 0.0f : (volume > 1.0f ? 1.0f : volume);
    NSString *targetCategory = category.length > 0 ? category : @"Audio/Video";
    @try {
        Class controllerClass = NSClassFromString(@"AVSystemController");
        SEL sharedSel = NSSelectorFromString(@"sharedAVSystemController");
        if (!controllerClass || ![controllerClass respondsToSelector:sharedSel]) {
            return;
        }
        id controller = ((id (*)(id, SEL))objc_msgSend)(controllerClass, sharedSel);
        if (!controller) {
            return;
        }
        SEL setSel = NSSelectorFromString(@"setVolumeTo:forCategory:");
        if ([controller respondsToSelector:setSel]) {
            ((BOOL (*)(id, SEL, float, NSString *))objc_msgSend)(
                controller, setSel, clamped, targetCategory);
        }
    } @catch (NSException *exception) {
    }
}

@interface AxsYinCameraGestureHandler ()
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) AxsYinCameraKeyState *up;
@property (nonatomic, strong) AxsYinCameraKeyState *down;
@property (nonatomic, strong) id upActions;
@property (nonatomic, strong) id downActions;

@property (nonatomic, assign) double upTrackedDownAt;
@property (nonatomic, assign) double downTrackedDownAt;

@property (nonatomic, strong) NSObject *volumeLock;
@property (nonatomic, assign) BOOL upVolumeSnapshotValid;
@property (nonatomic, assign) float upVolumeSnapshot;
@property (nonatomic, assign) double upVolumeSnapshotAt;
@property (nonatomic, copy) NSString *upVolumeCategory;

@property (nonatomic, assign) BOOL downVolumeSnapshotValid;
@property (nonatomic, assign) float downVolumeSnapshot;
@property (nonatomic, assign) double downVolumeSnapshotAt;
@property (nonatomic, copy) NSString *downVolumeCategory;

@property (nonatomic, assign) BOOL upPostReleaseRestorePending;
@property (nonatomic, assign) float upPostReleaseVolume;
@property (nonatomic, copy) NSString *upPostReleaseCategory;
@property (nonatomic, assign) double upPostReleaseExpireAt;

@property (nonatomic, assign) BOOL downPostReleaseRestorePending;
@property (nonatomic, assign) float downPostReleaseVolume;
@property (nonatomic, copy) NSString *downPostReleaseCategory;
@property (nonatomic, assign) double downPostReleaseExpireAt;

@property (nonatomic, assign) BOOL lockButtonDown;
@property (nonatomic, assign) double lastLockButtonDownAt;
@property (nonatomic, assign) double lastLockButtonEventAt;
@property (nonatomic, assign) double lastScreenshotEventAt;

- (NSString *)axs_yincamera_videoTrigger;
- (NSString *)axs_yincamera_cameraSwitchTrigger;
- (NSString *)axs_yincamera_photoTrigger;
- (double)axs_yincamera_longPressDuration;
- (double)axs_yincamera_effectiveLongThresholdWithDoubleActive:(BOOL)doubleActive;
- (BOOL)axs_yincamera_shouldRestoreVolume;
- (BOOL)axs_yincamera_shouldIgnoreDuringScreenshot;
- (BOOL)axs_yincamera_shouldIgnoreForScreenshotAt:(double)now;
- (void)axs_yincamera_restoreVolumeForUp:(BOOL)up isLongPress:(BOOL)isLongPress;
- (void)axs_yincamera_flushPostReleaseRestoreForUp:(BOOL)up;
- (void)axs_yincamera_clearVolumeSnapshots;
- (void)axs_yincamera_handleScreenshotNotification:(NSNotification *)notification;
- (void)axs_yincamera_fireSwitchCamera;
- (void)axs_yincamera_fireVideoToggle;
- (void)axs_yincamera_firePhoto;
- (void)axs_yincamera_fireGesture:(NSString *)gesture keyName:(NSString *)keyName;
- (BOOL)axs_yincamera_actionsProvidesIsDown:(id)actions up:(BOOL)up;
- (void)axs_yincamera_rememberActions:(id)actions up:(BOOL)up;
- (BOOL)axs_yincamera_isKeyStillDown:(BOOL)up;
- (void)axs_yincamera_handlePressUp:(BOOL)up actions:(id)actions;
@end

@implementation AxsYinCameraGestureHandler

+ (instancetype)axs_yincamera_sharedHandler {
    static AxsYinCameraGestureHandler *sharedHandler;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedHandler = [[self alloc] init];
    });
    return sharedHandler;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.axs.yincamera.gesture", NULL);
        _up = [[AxsYinCameraKeyState alloc] init];
        _down = [[AxsYinCameraKeyState alloc] init];
        _volumeLock = [[NSObject alloc] init];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(axs_yincamera_handleScreenshotNotification:)
                                                     name:UIApplicationUserDidTakeScreenshotNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Trigger configuration

- (NSString *)axs_yincamera_videoTrigger {
    AxsYinCameraConfig *config = [AxsYinCameraConfig axs_yincamera_shared];
    NSString *trigger = [config axs_yincamera_stringForKey:@"videoTrigger" defaultValue:nil];
    if ([trigger isEqualToString:@"none"] ||
        [trigger isEqualToString:@"long-up"] ||
        [trigger isEqualToString:@"long-down"] ||
        [trigger isEqualToString:@"double-up"] ||
        [trigger isEqualToString:@"double-down"]) {
        return trigger;
    }
    if (trigger.length == 0) {
        NSString *legacyKey = [config axs_yincamera_stringForKey:@"longVideoKey" defaultValue:nil];
        if ([legacyKey isEqualToString:@"up"]) {
            return @"long-up";
        }
        if ([legacyKey isEqualToString:@"down"]) {
            return @"long-down";
        }
    }
    return @"long-down";
}

- (NSString *)axs_yincamera_cameraSwitchTrigger {
    AxsYinCameraConfig *config = [AxsYinCameraConfig axs_yincamera_shared];
    NSString *trigger = [config axs_yincamera_stringForKey:@"cameraSwitchTrigger" defaultValue:nil];
    if ([trigger isEqualToString:@"none"] ||
        [trigger isEqualToString:@"long-up"] ||
        [trigger isEqualToString:@"long-down"] ||
        [trigger isEqualToString:@"double-up"] ||
        [trigger isEqualToString:@"double-down"]) {
        return trigger;
    }
    if (trigger.length == 0) {
        NSString *legacyKey = [config axs_yincamera_stringForKey:@"doubleCameraKey" defaultValue:nil];
        if ([legacyKey isEqualToString:@"up"]) {
            return @"double-up";
        }
        if ([legacyKey isEqualToString:@"down"]) {
            return @"double-down";
        }
    }
    return @"double-up";
}

- (NSString *)axs_yincamera_photoTrigger {
    AxsYinCameraConfig *config = [AxsYinCameraConfig axs_yincamera_shared];
    NSString *trigger = [config axs_yincamera_stringForKey:@"photoTrigger" defaultValue:nil];
    if (![trigger isEqualToString:@"none"] &&
        ![trigger isEqualToString:@"long-up"] &&
        ![trigger isEqualToString:@"long-down"] &&
        ![trigger isEqualToString:@"double-up"] &&
        ![trigger isEqualToString:@"double-down"]) {
        trigger = @"long-up";
    }
    return trigger;
}

- (double)axs_yincamera_longPressDuration {
    return [[AxsYinCameraConfig axs_yincamera_shared]
        axs_yincamera_doubleForKey:@"longPressDuration" defaultValue:0.5];
}

- (double)axs_yincamera_effectiveLongThresholdWithDoubleActive:(BOOL)doubleActive {
    double duration = [self axs_yincamera_longPressDuration];
    if (doubleActive && duration < 0.73) {
        return 0.73;
    }
    return duration;
}

- (BOOL)axs_yincamera_shouldRestoreVolume {
    return [[AxsYinCameraConfig axs_yincamera_shared]
        axs_yincamera_boolForKey:@"restoreVolumeAfterTrigger" defaultValue:YES];
}

- (BOOL)axs_yincamera_shouldIgnoreDuringScreenshot {
    return [[AxsYinCameraConfig axs_yincamera_shared]
        axs_yincamera_boolForKey:@"ignoreDuringScreenshot" defaultValue:YES];
}

#pragma mark - Volume snapshot & restore

- (void)axs_yincamera_prepareVolumeSnapshotForUp:(BOOL)up {
    if (![[AxsYinCameraConfig axs_yincamera_shared] axs_yincamera_isEnabled] ||
        ![self axs_yincamera_shouldRestoreVolume]) {
        return;
    }
    double now = AxsYinCameraNow();
    @synchronized (self.volumeLock) {
        if (up) {
            if (self.upVolumeSnapshotValid && (now - self.upVolumeSnapshotAt) < 0.85) {
                return;
            }
        } else {
            if (self.downVolumeSnapshotValid && (now - self.downVolumeSnapshotAt) < 0.85) {
                return;
            }
        }
    }

    float volume = -1.0f;
    NSString *category = nil;
    if (!AxsYinCameraReadSystemVolume(&volume, &category)) {
        return;
    }

    @synchronized (self.volumeLock) {
        if (up) {
            self.upVolumeSnapshot = volume;
            self.upVolumeCategory = category;
            self.upVolumeSnapshotAt = now;
            self.upVolumeSnapshotValid = YES;
        } else {
            self.downVolumeSnapshot = volume;
            self.downVolumeCategory = category;
            self.downVolumeSnapshotAt = now;
            self.downVolumeSnapshotValid = YES;
        }
    }
}

- (void)axs_yincamera_restoreVolumeForUp:(BOOL)up isLongPress:(BOOL)isLongPress {
    if (![self axs_yincamera_shouldRestoreVolume]) {
        return;
    }
    double now = AxsYinCameraNow();
    BOOL hasSnapshot = NO;
    float targetVolume = 0.0f;
    NSString *targetCategory = nil;

    @synchronized (self.volumeLock) {
        if (up) {
            if (self.upVolumeSnapshotValid && (now - self.upVolumeSnapshotAt) < 5.0) {
                hasSnapshot = YES;
                targetVolume = self.upVolumeSnapshot;
                targetCategory = self.upVolumeCategory;
            }
            self.upVolumeSnapshotValid = NO;
            if (hasSnapshot && isLongPress) {
                self.upPostReleaseRestorePending = YES;
                self.upPostReleaseVolume = targetVolume;
                self.upPostReleaseCategory = targetCategory;
                self.upPostReleaseExpireAt = now + 2.5;
            }
        } else {
            if (self.downVolumeSnapshotValid && (now - self.downVolumeSnapshotAt) < 5.0) {
                hasSnapshot = YES;
                targetVolume = self.downVolumeSnapshot;
                targetCategory = self.downVolumeCategory;
            }
            self.downVolumeSnapshotValid = NO;
            if (hasSnapshot && isLongPress) {
                self.downPostReleaseRestorePending = YES;
                self.downPostReleaseVolume = targetVolume;
                self.downPostReleaseCategory = targetCategory;
                self.downPostReleaseExpireAt = now + 2.5;
            }
        }
    }

    if (!hasSnapshot) {
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AxsYinCameraApplySystemVolume(targetVolume, targetCategory);
    });
}

- (void)axs_yincamera_flushPostReleaseRestoreForUp:(BOOL)up {
    if (![self axs_yincamera_shouldRestoreVolume]) {
        return;
    }
    double now = AxsYinCameraNow();
    BOOL shouldRestore = NO;
    float targetVolume = 0.0f;
    NSString *targetCategory = nil;

    @synchronized (self.volumeLock) {
        if (up) {
            if (self.upPostReleaseRestorePending) {
                if (now <= self.upPostReleaseExpireAt) {
                    shouldRestore = YES;
                    targetVolume = self.upPostReleaseVolume;
                    targetCategory = self.upPostReleaseCategory;
                }
                self.upPostReleaseRestorePending = NO;
            }
        } else {
            if (self.downPostReleaseRestorePending) {
                if (now <= self.downPostReleaseExpireAt) {
                    shouldRestore = YES;
                    targetVolume = self.downPostReleaseVolume;
                    targetCategory = self.downPostReleaseCategory;
                }
                self.downPostReleaseRestorePending = NO;
            }
        }
    }

    if (!shouldRestore) {
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AxsYinCameraApplySystemVolume(targetVolume, targetCategory);
    });
}

- (void)axs_yincamera_clearVolumeSnapshots {
    @synchronized (self.volumeLock) {
        self.upVolumeSnapshotValid = NO;
        self.downVolumeSnapshotValid = NO;
        self.upPostReleaseRestorePending = NO;
        self.downPostReleaseRestorePending = NO;
    }
}

#pragma mark - Screenshot & lock button guard

- (BOOL)axs_yincamera_shouldIgnoreForScreenshotAt:(double)now {
    if (![self axs_yincamera_shouldIgnoreDuringScreenshot]) {
        return NO;
    }
    BOOL lockHeld = self.lockButtonDown && (now - self.lastLockButtonDownAt < 3.0);
    BOOL recentLock = self.lastLockButtonEventAt > 0 && (now - self.lastLockButtonEventAt < 0.85);
    BOOL recentScreenshot = self.lastScreenshotEventAt > 0 && (now - self.lastScreenshotEventAt < 1.2);
    return lockHeld || recentLock || recentScreenshot;
}

- (void)axs_yincamera_noteLockButtonDown {
    dispatch_async(self.queue, ^{
        double now = AxsYinCameraNow();
        self.lockButtonDown = YES;
        self.lastLockButtonDownAt = now;
        self.lastLockButtonEventAt = now;
        if ([self axs_yincamera_shouldIgnoreDuringScreenshot]) {
            [self.up resetSequence];
            [self.down resetSequence];
            [self axs_yincamera_clearVolumeSnapshots];
        }
    });
}

- (void)axs_yincamera_noteLockButtonUp {
    dispatch_async(self.queue, ^{
        double now = AxsYinCameraNow();
        self.lockButtonDown = NO;
        self.lastLockButtonEventAt = now;
    });
}

- (void)axs_yincamera_noteScreenshotTriggered {
    dispatch_async(self.queue, ^{
        double now = AxsYinCameraNow();
        self.lastScreenshotEventAt = now;
        if ([self axs_yincamera_shouldIgnoreDuringScreenshot]) {
            [self.up resetSequence];
            [self.down resetSequence];
            [self axs_yincamera_clearVolumeSnapshots];
        }
    });
}

- (void)axs_yincamera_handleScreenshotNotification:(NSNotification *)notification {
    [self axs_yincamera_noteScreenshotTriggered];
}

#pragma mark - Firing actions

- (void)axs_yincamera_fireSwitchCamera {
    if (![[AxsYinCameraConfig axs_yincamera_shared] axs_yincamera_isEnabled]) {
        return;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.axs.yincamera.ensure-hook"),
                                         NULL, NULL, true);
    [[AxsYinCameraRecorder axs_yincamera_sharedRecorder] axs_yincamera_switchCamera];
}

- (void)axs_yincamera_fireVideoToggle {
    if (![[AxsYinCameraConfig axs_yincamera_shared] axs_yincamera_isEnabled]) {
        return;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.axs.yincamera.ensure-hook"),
                                         NULL, NULL, true);
    [[AxsYinCameraRecorder axs_yincamera_sharedRecorder] axs_yincamera_toggleVideo];
}

- (void)axs_yincamera_firePhoto {
    if (![[AxsYinCameraConfig axs_yincamera_shared] axs_yincamera_isEnabled]) {
        return;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.axs.yincamera.ensure-hook"),
                                         NULL, NULL, true);
    [[AxsYinCameraRecorder axs_yincamera_sharedRecorder] axs_yincamera_capturePhoto];
}

- (void)axs_yincamera_fireGesture:(NSString *)gesture keyName:(NSString *)keyName {
    if (![[AxsYinCameraConfig axs_yincamera_shared] axs_yincamera_isEnabled]) {
        return;
    }
    NSString *trigger = [NSString stringWithFormat:@"%@-%@", gesture, keyName];
    BOOL fired = NO;
    if ([[self axs_yincamera_cameraSwitchTrigger] isEqualToString:trigger]) {
        [self axs_yincamera_fireSwitchCamera];
        fired = YES;
    }
    if ([[self axs_yincamera_videoTrigger] isEqualToString:trigger]) {
        [self axs_yincamera_fireVideoToggle];
        fired = YES;
    }
    if ([[self axs_yincamera_photoTrigger] isEqualToString:trigger]) {
        [self axs_yincamera_firePhoto];
        fired = YES;
    }
    if (fired) {
        BOOL isUp = [keyName isEqualToString:@"up"];
        BOOL isLongPress = [gesture isEqualToString:@"long"];
        [self axs_yincamera_restoreVolumeForUp:isUp isLongPress:isLongPress];
    }
}

#pragma mark - Volume button state

- (void)axs_yincamera_pressVolumeUpWithActions:(id)actions {
    [self axs_yincamera_handlePressUp:YES actions:actions];
}

- (void)axs_yincamera_pressVolumeDownWithActions:(id)actions {
    [self axs_yincamera_handlePressUp:NO actions:actions];
}

- (BOOL)axs_yincamera_actionsProvidesIsDown:(id)actions up:(BOOL)up {
    if (!actions) {
        return NO;
    }
    const char *ivarName = up ? "_volumeIncreaseIsDown" : "_volumeDecreaseIsDown";
    Class cls = object_getClass(actions);
    while (cls) {
        if (class_getInstanceVariable(cls, ivarName)) {
            return YES;
        }
        cls = class_getSuperclass(cls);
    }
    return NO;
}

- (void)axs_yincamera_rememberActions:(id)actions up:(BOOL)up {
    if (!actions) {
        return;
    }
    BOOL providesIsDown = [self axs_yincamera_actionsProvidesIsDown:actions up:up];
    if (up) {
        if (providesIsDown || !self.upActions) {
            self.upActions = actions;
        }
    } else {
        if (providesIsDown || !self.downActions) {
            self.downActions = actions;
        }
    }
}

- (BOOL)axs_yincamera_isKeyStillDownOriginal:(BOOL)up {
    id actions = up ? self.upActions : self.downActions;
    if (!actions) {
        return YES;
    }
    const char *ivarName = up ? "_volumeIncreaseIsDown" : "_volumeDecreaseIsDown";
    Class cls = object_getClass(actions);
    while (cls) {
        Ivar ivar = class_getInstanceVariable(cls, ivarName);
        if (ivar) {
            return *(BOOL *)((uint8_t *)(__bridge void *)actions + ivar_getOffset(ivar)) != NO;
        }
        cls = class_getSuperclass(cls);
    }
    NSString *key = up ? @"volumeIncreaseIsDown" : @"volumeDecreaseIsDown";
    @try {
        id value = [actions valueForKey:key];
        if ([value isKindOfClass:[NSNumber class]]) {
            return [value boolValue];
        }
    } @catch (NSException *exception) {
    }
    return YES;
}

- (BOOL)axs_yincamera_isKeyStillDown:(BOOL)up {
    BOOL original = [self axs_yincamera_isKeyStillDownOriginal:up];
    if (original) {
        return YES;
    }
    @try {
        if (!self.pressUpTrackingAvailable) {
            return NO;
        }
        double trackedAt = up ? self.upTrackedDownAt : self.downTrackedDownAt;
        AxsYinCameraKeyState *state = up ? self.up : self.down;
        BOOL tracked = trackedAt > 0 && state.lastPress > 0 &&
                       trackedAt >= state.lastPress - 0.05;
        return tracked;
    } @catch (NSException *exception) {
        return NO;
    }
}

- (void)axs_yincamera_releaseVolumeUp {
    [self axs_yincamera_flushPostReleaseRestoreForUp:YES];
    dispatch_async(self.queue, ^{
        self.upTrackedDownAt = 0;
    });
}

- (void)axs_yincamera_releaseVolumeDown {
    [self axs_yincamera_flushPostReleaseRestoreForUp:NO];
    dispatch_async(self.queue, ^{
        self.downTrackedDownAt = 0;
    });
}

#pragma mark - Press handling

- (void)axs_yincamera_handlePressUp:(BOOL)up actions:(id)actions {
    dispatch_async(self.queue, ^{
        [self axs_yincamera_rememberActions:actions up:up];
        AxsYinCameraKeyState *state = up ? self.up : self.down;
        double now = AxsYinCameraNow();
        if ([self axs_yincamera_shouldIgnoreForScreenshotAt:now]) {
            [state resetSequence];
            return;
        }
        if (now - state.lastDownEvent < 0.15) {
            return;
        }
        if (state.lastLongFire > 0 && now - state.lastLongFire < 0.25) {
            return;
        }
        state.lastDownEvent = now;
        if (up) { self.upTrackedDownAt = now; } else { self.downTrackedDownAt = now; }

        NSString *keyName = up ? @"up" : @"down";
        NSString *doubleTrigger = [@"double-" stringByAppendingString:keyName];
        NSString *longTrigger = [@"long-" stringByAppendingString:keyName];
        NSString *videoTrigger = [self axs_yincamera_videoTrigger];
        NSString *switchTrigger = [self axs_yincamera_cameraSwitchTrigger];
        NSString *photoTrigger = [self axs_yincamera_photoTrigger];
        BOOL doubleActive = [videoTrigger isEqualToString:doubleTrigger] ||
                            [switchTrigger isEqualToString:doubleTrigger] ||
                            [photoTrigger isEqualToString:doubleTrigger];
        BOOL longActive = [videoTrigger isEqualToString:longTrigger] ||
                          [switchTrigger isEqualToString:longTrigger] ||
                          [photoTrigger isEqualToString:longTrigger];

        if (doubleActive) {
            double interval = now - state.lastPress;
            if (state.lastPress > 0 && interval >= 0.055 && interval <= 0.65) {
                [state resetSequence];
                [self axs_yincamera_fireGesture:@"double" keyName:keyName];
                return;
            }
            if (interval < 0.055) {
                return;
            }
        }

        [state cancelLong];
        state.lastPress = now;
        if (longActive) {
            double threshold = [self axs_yincamera_effectiveLongThresholdWithDoubleActive:doubleActive];
            __weak typeof(self) weakSelf = self;
            dispatch_block_t longBlock = dispatch_block_create(0, ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || state.lastPress == 0) {
                    return;
                }
                if ([strongSelf axs_yincamera_shouldIgnoreForScreenshotAt:AxsYinCameraNow()]) {
                    state.lastPress = 0;
                    [state cancelLong];
                    return;
                }
                BOOL stillDown = [strongSelf axs_yincamera_isKeyStillDown:up];
                state.lastPress = 0;
                if (stillDown) {
                    state.lastLongFire = AxsYinCameraNow();
                    [strongSelf axs_yincamera_fireGesture:@"long" keyName:keyName];
                }
                [state cancelLong];
            });
            state.longBlock = longBlock;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(threshold * 1000000000.0)),
                           self.queue, longBlock);
        }
    });
}

@end
