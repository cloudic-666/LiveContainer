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

API_AVAILABLE(ios(16.0))
@interface PiPManager()
@property(nonatomic, strong) UIView *pipVideoCallContentView;
@property(nonatomic, strong) AVPictureInPictureVideoCallViewController *pipVideoCallViewController;
@property(nonatomic, strong) AVPictureInPictureController *pipController;
@property(nonatomic) AppSceneViewController* displayingVC;
@property(nonatomic, assign) BOOL landscapeVideoMode;
@property(nonatomic, weak) CALayer *observedBoundsLayer;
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
    return self.pipController.isPictureInPictureActive;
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

- (void)pictureInPictureControllerWillStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    self.displayingVC.shouldIgnoreSceneUpdates = NO;
    [self.displayingDecoratedVC unminimizeWindowPiP];
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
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
    [self removeBoundsObserver];
    NSLog(@"%@", error.description);
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(NSObject*)object change:(NSDictionary<NSString *,id> *) change context:(void *) context {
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
