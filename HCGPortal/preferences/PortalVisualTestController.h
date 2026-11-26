//
//  PortalVisualTestController.h
//  HCG Portal — Settings › HCG Portal › Visual Test (0.1.0~beta5).
//
//  The REAL portal (PortalOverlayView + PortalView, the same code SpringBoard runs)
//  inside the Settings app, independent of SpringBoard and the Cover Sheet. It shows
//  whether the renderer draws, animates and lays out, and whether touches, the menu and
//  the destinations respond. Nothing is opened from here, and it exists only inside
//  Settings, which iOS shows only on an unlocked iPhone.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class PortalOverlayView;

@interface PortalVisualTestController : UIViewController
@property (nonatomic, readonly, nullable) PortalOverlayView *overlay;
/// The live check lines shown on the page.
@property (nonatomic, readonly, copy) NSArray<NSString *> *checks;
@property (nonatomic, readonly) NSInteger orbActivations, menuOpens, menuCloses, itemTaps;
@end

NS_ASSUME_NONNULL_END
