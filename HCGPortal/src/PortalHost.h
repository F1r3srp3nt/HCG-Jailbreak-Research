//
//  PortalHost.h
//  HCG Portal — Hakmi Capital Group
//
//  Where the portal lives on the Lock Screen, and what it must not cover.
//  Nothing is hooked here: views are found and measured read-only.
//
//  Host (the only one; checked every time): CSCoverSheetViewController
//    .mainPageContentViewController.view, the Lock Screen's main page, loaded and in a
//    visible window. It scrolls away with the camera / Today pages and slides up with the
//    unlock gesture. If it is unavailable, Portal stays hidden (no fallback container).
//
//  Anchor (the portal goes below it): the lowest visible edge of
//    -dateView (SBFLockScreenDateView), -dateViewController.view,
//    -complicationContainerViewController.view (Lock Screen widgets), and any
//    visible view whose class name contains "DateView", "ProminentDisplay",
//    "ProminentTime" or "ComplicationContainer" in the upper half.
//
//  Obstacles (the portal never covers them; it moves, shrinks, collapses to a
//  compact orb or hides): visible views whose class name contains
//    "NotificationListCell", "NotificationShortLook", "AdjunctItemView",
//    "MediaControls", "PlatterView", "QuickActionsButton", "QuickActionsView",
//    "ActivityItem", "CallToActionLabel", "PageControl", "TeachableMoments".
//
//  The class names are iOS 15–17 header evidence; which ones the phone really
//  has is recorded in the status report (device row L2).
//
//  0.1.0~beta6 (from the beta 5 device evidence, iPhone 11 Pro Max, iOS 17.4):
//    - Every rectangle is the VISIBLE part of a view: its bounds clipped by every
//      ancestor that clips (clipsToBounds / masksToBounds) and by the window, in host
//      coordinates. Scrolled-out notification cells and views outside the screen count
//      for nothing.
//    - A matched view whose visible rectangle is page-sized is a CONTAINER
//      (portal_obstacle_is_container): CSQuickActionsView and
//      CSTeachableMomentsContainerView span the page with the flashlight, camera and the
//      "swipe up" hint as small children. Its visible children with content (labels,
//      images, controls, effects, a background or layer contents) are measured instead;
//      transparent empty views count for nothing.
//    - Hidden and transparent views (alpha < 0.02 on the view or an ancestor) are skipped.
//    - Each obstacle, each ignored view (with the reason) and the clock rectangle are
//      recorded for the Last Presentation Attempt report.
//

#import <UIKit/UIKit.h>

#import "PortalCore.h"

NS_ASSUME_NONNULL_BEGIN

@interface PortalHostMeasurement : NSObject
@property (nonatomic) PortalLayoutInput input;
@property (nonatomic, copy) NSString *anchorSource;       // class that set the anchor, or "estimated"
@property (nonatomic, copy) NSString *obstacleSummary;    // "NCNotificationListCell×2, CSQuickActionsButton×2"
/// One name per input.obstacles entry ("CSQuickActionsButton in CSQuickActionsView").
@property (nonatomic, copy) NSArray<NSString *> *obstacleNames;
/// "SBFLockScreenDateView (0, 67, 414, 132)" for each view that set or could set the anchor.
@property (nonatomic, copy) NSArray<NSString *> *clockLines;
/// Ignored views with the reason ("CSQuickActionsView (0, 0, 414, 896): container, 2 children measured"),
/// at most 40 lines, then counts per reason.
@property (nonatomic, copy) NSArray<NSString *> *ignoredLines;
/// Host, window and screen geometry and the coordinate conversion used.
@property (nonatomic, copy) NSArray<NSString *> *geometryLines;
@property (nonatomic) NSUInteger viewsVisited;
@property (nonatomic) BOOL walkTruncated;
@end

@interface PortalHost : NSObject

/// The view the overlay is added to, or nil with a reason ("Lock Screen container unavailable: ...").
+ (nullable UIView *)hostViewForCoverSheet:(nullable UIViewController *)coverSheet reason:(NSString *_Nullable *_Nullable)reason;
/// Measures the clock / widgets and the obstacles in `host` coordinates,
/// skipping `exclude` (the portal's own overlay).
+ (PortalHostMeasurement *)measureHost:(UIView *)host
                            coverSheet:(nullable UIViewController *)coverSheet
                               exclude:(nullable UIView *)exclude;
/// The part of `view` that can be seen, in `host` coordinates: its bounds clipped by every clipping
/// ancestor and by its window. CGRectNull if nothing of it is on screen.
+ (CGRect)visibleRectOfView:(UIView *)view inHost:(UIView *)host;

@end

NS_ASSUME_NONNULL_END
