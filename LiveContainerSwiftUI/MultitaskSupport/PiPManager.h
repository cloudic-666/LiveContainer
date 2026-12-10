//
//  PiPManager.h
//  LiveContainer
//
//  Created by s s on 2025/6/3.
//
@import Foundation;
@import AVKit;
@import UIKit;
#import "FoundationPrivate.h"
#import "AppSceneViewController.h"

API_AVAILABLE(ios(16.0))
@interface PiPManager : NSObject<AVPictureInPictureControllerDelegate>
@property (class, nonatomic, readonly) PiPManager *shared;
@property (nonatomic, readonly) bool isPiP;
- (BOOL)isPiPWithVC:(AppSceneViewController*)vc;
- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc;
- (void)stopPiP;
- (void)startPiPWithVC:(AppSceneViewController*)vc;
- (void)startPiPWithVC:(AppSceneViewController*)vc landscapeVideo:(BOOL)landscapeVideo;
- (BOOL)isNativeMediaPiPActive;
- (void)stopNativeMediaPiP;
- (void)startNativeMediaPiPWithURL:(NSString *)urlString
                           headers:(NSDictionary<NSString *, NSString *> *)headers
                         startTime:(double)startTime
                              rate:(float)rate;

@end
