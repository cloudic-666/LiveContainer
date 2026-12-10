//
//  PiPManager.m
//  LiveContainer
//
//  Created by s s on 2025/6/3.
//
#include "PiPManager.h"
#include "AppSceneViewController.h"
#include "DecoratedAppSceneViewController.h"
#include "../../LiveContainer/utils.h"
@import AVFoundation;

static void *kNativePiPObserverContext = &kNativePiPObserverContext;

API_AVAILABLE(ios(16.0))
@interface PiPManager()
@property(nonatomic, strong) UIView *pipVideoCallContentView;
@property(nonatomic, strong) AVPictureInPictureVideoCallViewController *pipVideoCallViewController;
@property(nonatomic, strong) AVPictureInPictureController *pipController;
@property(nonatomic) AppSceneViewController* displayingVC;
@property(nonatomic, assign) BOOL landscapeVideoMode;
@property(nonatomic, weak) CALayer *observedBoundsLayer;

// Native AVPlayer PiP relay properties
@property(nonatomic, strong) AVPlayer *nativePlayer;
@property(nonatomic, strong) AVPlayerItem *nativePlayerItem;
@property(nonatomic, strong) AVPlayerLayer *nativePlayerLayer;
@property(nonatomic, strong) UIView *nativePlayerHostView;
@property(nonatomic, strong) AVPictureInPictureController *nativePiPController;
@property(nonatomic, strong) NSTimer *nativePiPRetryTimer;
@property(nonatomic, assign) NSInteger nativePiPRetryCount;
@property(nonatomic, assign) BOOL nativePiPStartAttempted;
@property(nonatomic, assign) BOOL nativePiPShouldResumeOnStop;
@property(nonatomic, assign) double nativePiPInitialTime;
@property(nonatomic, assign) float nativePiPTargetRate;
@end


@implementation PiPManager
API_AVAILABLE(ios(16.0))
static PiPManager* sharedInstance = nil;

+ (instancetype)shared {
    if(!sharedInstance)
        sharedInstance = [[self alloc] init];
    return sharedInstance;
}

- (DecoratedAppSceneViewController *)displayingDecoratedVC {
    return (id)self.displayingVC.delegate;
}

- (BOOL)isPiP {
    return self.pipController.isPictureInPictureActive || self.nativePiPController.isPictureInPictureActive;
}

- (BOOL)isNativeMediaPiPActive {
    return self.nativePiPController != nil && (self.nativePiPController.isPictureInPictureActive || self.nativePlayer != nil);
}

- (UIWindow *)activeHostWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) return w;
            }
            if (ws.windows.firstObject) return ws.windows.firstObject;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.windows.firstObject) return ws.windows.firstObject;
        }
    }
    return nil;
}

- (void)cleanupNativeMediaPiPWithSync:(BOOL)shouldSync resumeGuest:(BOOL)resumeGuest {
    [self.nativePiPRetryTimer invalidate];
    self.nativePiPRetryTimer = nil;

    double syncTime = self.nativePiPInitialTime;
    if (self.nativePlayer) {
        CMTime cur = self.nativePlayer.currentTime;
        if (CMTIME_IS_NUMERIC(cur)) {
            double sec = CMTimeGetSeconds(cur);
            if (isfinite(sec) && sec >= 0) {
                syncTime = sec;
            }
        }
    }

    if (self.nativePiPController) {
        @try {
            [self.nativePiPController removeObserver:self forKeyPath:@"pictureInPicturePossible" context:kNativePiPObserverContext];
        } @catch (__unused NSException *e) {}
    }
    if (self.nativePlayerItem) {
        @try {
            [self.nativePlayerItem removeObserver:self forKeyPath:@"status" context:kNativePiPObserverContext];
        } @catch (__unused NSException *e) {}
    }

    [self.nativePlayer pause];
    [self.nativePlayer replaceCurrentItemWithPlayerItem:nil];
    [self.nativePlayerLayer removeFromSuperlayer];
    [self.nativePlayerHostView removeFromSuperview];

    self.nativePiPController.delegate = nil;
    self.nativePiPController = nil;
    self.nativePlayerLayer = nil;
    self.nativePlayerHostView = nil;
    self.nativePlayerItem = nil;
    self.nativePlayer = nil;
    self.nativePiPStartAttempted = NO;
    self.nativePiPShouldResumeOnStop = NO;
    self.nativePiPRetryCount = 0;

    if (shouldSync) {
        NSDictionary *syncPayload = @{
            @"time": @(syncTime),
            @"shouldResume": @(resumeGuest),
            @"ts": @([[NSDate date] timeIntervalSince1970])
        };
        [NSUserDefaults.lcSharedDefaults setObject:syncPayload forKey:@"LCGuestMediaRelaySync"];
        [NSUserDefaults.lcSharedDefaults synchronize];
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFSTR("com.livecontainer.guest.mediaRelaySync"),
            NULL,
            NULL,
            true
        );
    }
}

- (void)stopNativeMediaPiP {
    if (self.nativePiPController.isPictureInPictureActive) {
        [self.nativePiPController stopPictureInPicture];
    } else if (self.nativePlayer != nil) {
        [self cleanupNativeMediaPiPWithSync:YES resumeGuest:YES];
    }
}

- (void)tryStartNativeMediaPiPIfReady {
    if (!self.nativePiPController || !self.nativePlayer || self.nativePiPStartAttempted) {
        return;
    }
    if (self.nativePiPController.isPictureInPictureActive) {
        self.nativePiPStartAttempted = YES;
        [self.nativePiPRetryTimer invalidate];
        self.nativePiPRetryTimer = nil;
        return;
    }
    if (self.nativePlayerItem.status == AVPlayerItemStatusFailed) {
        NSLog(@"[LiveContainer] Native PiP item failed: %@", self.nativePlayerItem.error);
        [self cleanupNativeMediaPiPWithSync:YES resumeGuest:YES];
        return;
    }
    if (self.nativePiPController.isPictureInPicturePossible && self.nativePlayerItem.status == AVPlayerItemStatusReadyToPlay) {
        self.nativePiPStartAttempted = YES;
        [self.nativePiPRetryTimer invalidate];
        self.nativePiPRetryTimer = nil;
        [self.nativePiPController startPictureInPicture];
        return;
    }
    self.nativePiPRetryCount += 1;
    if (self.nativePiPRetryCount >= 24) {
        NSLog(@"[LiveContainer] Native PiP timed out waiting for ready state");
        [self cleanupNativeMediaPiPWithSync:YES resumeGuest:YES];
    }
}

- (void)startNativeMediaPiPWithURL:(NSString *)urlString
                           headers:(NSDictionary<NSString *, NSString *> *)headers
                         startTime:(double)startTime
                              rate:(float)rate {
    if (urlString.length == 0) return;
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        // 停掉任何已有画中画
        if (self.pipController.isPictureInPictureActive) {
            [self.pipController stopPictureInPicture];
        }
        [self cleanupNativeMediaPiPWithSync:NO resumeGuest:NO];

        if (![AVPictureInPictureController isPictureInPictureSupported]) {
            [self cleanupNativeMediaPiPWithSync:YES resumeGuest:YES];
            return;
        }

        NSError *audioError = nil;
        [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:&audioError];
        [[AVAudioSession sharedInstance] setActive:YES error:&audioError];

        NSDictionary *options = nil;
        if ([headers isKindOfClass:NSDictionary.class] && headers.count > 0) {
            options = @{@"AVURLAssetHTTPHeaderFieldsKey": headers};
        }
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:options];
        AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
        AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
        player.allowsExternalPlayback = NO;
        player.preventsDisplaySleepDuringVideoPlayback = YES;

        UIWindow *hostWindow = [self activeHostWindow];
        if (!hostWindow) {
            [self cleanupNativeMediaPiPWithSync:YES resumeGuest:YES];
            return;
        }

        UIView *hostView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 16, 9)];
        hostView.backgroundColor = UIColor.clearColor;
        hostView.alpha = 0.01;
        hostView.userInteractionEnabled = NO;
        hostView.clipsToBounds = YES;
        [hostWindow addSubview:hostView];

        AVPlayerLayer *layer = [AVPlayerLayer playerLayerWithPlayer:player];
        layer.frame = hostView.bounds;
        layer.videoGravity = AVLayerVideoGravityResizeAspect;
        [hostView.layer addSublayer:layer];

        AVPictureInPictureController *pip = [[AVPictureInPictureController alloc] initWithPlayerLayer:layer];
        if (!pip) {
            [hostView removeFromSuperview];
            [self cleanupNativeMediaPiPWithSync:YES resumeGuest:YES];
            return;
        }
        pip.delegate = self;
        pip.canStartPictureInPictureAutomaticallyFromInline = YES;

        self.nativePlayer = player;
        self.nativePlayerItem = item;
        self.nativePlayerLayer = layer;
        self.nativePlayerHostView = hostView;
        self.nativePiPController = pip;
        self.nativePiPInitialTime = (isfinite(startTime) && startTime > 0) ? startTime : 0;
        self.nativePiPTargetRate = (isfinite(rate) && rate > 0.1f && rate <= 4.0f) ? rate : 1.0f;
        self.nativePiPStartAttempted = NO;
        self.nativePiPShouldResumeOnStop = NO;
        self.nativePiPRetryCount = 0;

        [pip addObserver:self forKeyPath:@"pictureInPicturePossible" options:NSKeyValueObservingOptionNew context:kNativePiPObserverContext];
        [item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:kNativePiPObserverContext];

        float targetRate = self.nativePiPTargetRate;
        if (self.nativePiPInitialTime > 0.5) {
            CMTime seekTarget = CMTimeMakeWithSeconds(self.nativePiPInitialTime, 600);
            [player seekToTime:seekTarget toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(__unused BOOL finished) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self.nativePlayer == player) {
                        [player playImmediatelyAtRate:targetRate];
                        [self tryStartNativeMediaPiPIfReady];
                    }
                });
            }];
        } else {
            [player playImmediatelyAtRate:targetRate];
        }

        __weak typeof(self) weakSelf = self;
        self.nativePiPRetryTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(__unused NSTimer * _Nonnull timer) {
            [weakSelf tryStartNativeMediaPiPIfReady];
        }];
    });
}

- (BOOL)isPiPWithVC:(AppSceneViewController*)vc {
    return self.pipController.isPictureInPictureActive && self.displayingVC == vc;
}

- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc {
    return self.pipController.isPictureInPictureActive && self.displayingDecoratedVC == vc;
}

- (instancetype)init {
    NSError* error = nil;
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:&error];
    [[AVAudioSession sharedInstance] setActive:YES withOptions:1 error:&error];
    return self;
}

- (void)removeBoundsObserver {
    if (self.observedBoundsLayer) {
        @try {
            [self.observedBoundsLayer removeObserver:self forKeyPath:@"bounds"];
        } @catch (__unused NSException *e) {}
        self.observedBoundsLayer = nil;
    }
}

- (CGSize)preferredPiPSizeForVC:(AppSceneViewController *)vc {
    CGSize src = vc.view.bounds.size;
    if (self.landscapeVideoMode && src.height > src.width) {
        return CGSizeMake(480.0, 270.0);
    }
    if (src.width > 1 && src.height > 1) {
        return src;
    }
    return CGSizeMake(480.0, 270.0);
}

- (void)startPiPWithVC:(AppSceneViewController*)vc {
    [self startPiPWithVC:vc landscapeVideo:NO];
}

- (void)startPiPWithVC:(AppSceneViewController*)vc landscapeVideo:(BOOL)landscapeVideo {
    [self.pipController stopPictureInPicture];
    if(self.displayingVC) {
        [self.displayingDecoratedVC unminimizeWindowPiP];
        [self pictureInPictureControllerDidStopPictureInPicture:self.pipController];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([self.pipController isPictureInPictureActive] * 0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.displayingVC = vc;
        self.landscapeVideoMode = landscapeVideo;
        self.pipVideoCallViewController = [AVPictureInPictureVideoCallViewController new];
        self.pipVideoCallViewController.preferredContentSize = [self preferredPiPSizeForVC:vc];
        if(vc.usesHostingControllerAPI) {
            self.pipVideoCallContentView = [[UIView alloc] initWithFrame:self.pipVideoCallViewController.view.bounds];
            self.pipVideoCallContentView.layer.anchorPoint = CGPointMake(0, 0);
            self.pipVideoCallContentView.layer.position = CGPointMake(0, 0);
            [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
        } else {
            self.pipVideoCallContentView = vc.contentView;
        }
        self.pipVideoCallViewController.view.clipsToBounds = YES;
        AVPictureInPictureControllerContentSource* contentSource =  [[AVPictureInPictureControllerContentSource alloc] initWithActiveVideoCallSourceView:vc.view contentViewController:self.pipVideoCallViewController];
        self.pipController = [[AVPictureInPictureController alloc] initWithContentSource:contentSource];
        self.pipController.canStartPictureInPictureAutomaticallyFromInline = YES;
        self.pipController.delegate = self;
        [self.pipController setValue:@1 forKey:@"controlsStyle"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.pipController startPictureInPicture];
        });
    });

}

- (void)stopPiP {
    [self.pipController stopPictureInPicture];
}

// PIP delegate
- (void)pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController == self.nativePiPController) {
        return;
    }
    [self.displayingDecoratedVC minimizeWindowPiP];
    if(self.displayingVC.usesHostingControllerAPI) {
        self.pipVideoCallContentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
        self.pipVideoCallViewController.additionalSafeAreaInsets = self.displayingVC.view.safeAreaInsets;
        [self.pipVideoCallContentView addSubview:self.displayingVC.contentView];
    } else {
        self.displayingVC.contentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
    }
    [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
    [self removeBoundsObserver];
    CALayer *targetLayer = self.pipVideoCallViewController.view.layer;
    [targetLayer addObserver:self
                  forKeyPath:@"bounds"
                     options:NSKeyValueObservingOptionNew
                     context:NULL];
    self.observedBoundsLayer = targetLayer;
    self.pipVideoCallViewController.preferredContentSize = [self preferredPiPSizeForVC:self.displayingVC];
    [self.displayingVC setBackgroundNotificationEnabled:false];
    self.displayingVC.shouldIgnoreSceneUpdates = YES;
}



- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:(void (^)(BOOL))completionHandler {
    if (pictureInPictureController == self.nativePiPController) {
        self.nativePiPShouldResumeOnStop = YES;
        completionHandler(YES);
        return;
    }
    completionHandler(YES);
}

- (void)pictureInPictureControllerWillStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController == self.nativePiPController) {
        return;
    }
    self.displayingVC.shouldIgnoreSceneUpdates = NO;
    [self.displayingDecoratedVC unminimizeWindowPiP];
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController == self.nativePiPController) {
        BOOL resume = self.nativePiPShouldResumeOnStop;
        [self cleanupNativeMediaPiPWithSync:YES resumeGuest:resume];
        return;
    }
    [self removeBoundsObserver];
    [self.displayingVC.view insertSubview:self.displayingVC.contentView atIndex:0];
    [self.displayingVC setBackgroundNotificationEnabled:true];
    // resize if needed (eg orientation differs)
    [self.displayingDecoratedVC updateVerticalConstraints];
    
    self.pipVideoCallContentView.transform = CGAffineTransformIdentity;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCAutoEndPiP"]) {
        self.pipController = nil;
        self.pipVideoCallViewController = nil;
    }
    // FIXME: HostingController path causes a tiny flicker during transition to and from PiP.
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController failedToStartPictureInPictureWithError:(NSError *)error {
    if (pictureInPictureController == self.nativePiPController) {
        NSLog(@"[LiveContainer] Native PiP failed: %@", error.description);
        [self cleanupNativeMediaPiPWithSync:YES resumeGuest:YES];
        return;
    }
    [self removeBoundsObserver];
    NSLog(@"%@", error.description);
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(NSObject*)object change:(NSDictionary<NSString *,id> *) change context:(void *) context {
    if (context == kNativePiPObserverContext) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self tryStartNativeMediaPiPIfReady];
        });
        return;
    }
    if (object != self.observedBoundsLayer) {
        return;
    }
    CGRect rect = [change[@"new"] CGRectValue];
    CGFloat contentW = self.displayingVC.contentView.bounds.size.width;
    CGFloat contentH = self.displayingVC.contentView.bounds.size.height;
    if (contentW <= 1.0 || contentH <= 1.0 || rect.size.width <= 1.0 || rect.size.height <= 1.0) {
        return;
    }
    CGFloat scale = (self.displayingVC.usesHostingControllerAPI && self.displayingVC.scaleRatio > 0.01) ? self.displayingVC.scaleRatio : 1.0;
    if (self.landscapeVideoMode && contentH > contentW) {
        // 竖屏播放页居中裁切为 16:9 横屏小窗：宽度铺满小窗，垂直居中对齐画面正中的视频区域
        CGFloat sx = rect.size.width / (contentW * scale);
        CGFloat scaledH = contentH * scale * sx;
        CGFloat ty = (rect.size.height - scaledH) * 0.5;
        self.pipVideoCallContentView.transform = CGAffineTransformConcat(
            CGAffineTransformMakeScale(sx, sx),
            CGAffineTransformMakeTranslation(0, ty)
        );
    } else {
        CGAffineTransform transform1 = CGAffineTransformScale(
            CGAffineTransformIdentity,
            rect.size.width / contentW / scale,
            rect.size.height / contentH / scale
        );
        self.pipVideoCallContentView.transform = transform1;
    }
}

@end
