//
//  PortalStandIns.h
//  HCG Portal — Simulator stand-ins for the SpringBoard classes Portal looks up.
//
//  PREVIEW / TESTS ONLY. Never compiled into the package. Each class has the
//  name and the selectors HCG Portal checks for (iOS 17.0.3 header evidence,
//  docs/SPRINGBOARD_RESEARCH.md), with just enough behaviour to drive Portal's
//  REAL code: a Cover Sheet with a clock, widgets, notifications, a media
//  platter and the flashlight / camera buttons; a Lock Screen manager whose
//  authentication is scripted (hold, succeed, cancel, refuse) and which shows a
//  clearly labelled stand-in for the system authentication sheet; and a test
//  double of the PROPOSED HCGNexusPortalInterface v1 (docs/INTEGRATIONS.md).
//
//  What is NOT real: SpringBoard, the real Lock Screen layout, the real
//  Face ID / passcode UI, touches from a finger, window levels and the device.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PSIAuthMode) {
    PSIAuthHold = 0, // keep the request pending until -resolvePending:
    PSIAuthSucceed,
    PSIAuthCancel,
    PSIAuthRefuse,   // -unlockWithRequest:completion: returns NO, never calls back
};

@interface SBLockScreenUnlockRequest : NSObject
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic) int source;
@property (nonatomic) int intent;
@property (nonatomic) BOOL wantsBiometricPresentation;
@property (nonatomic) BOOL fromContext;
@end

@interface SBDefaultCoverSheetContext : NSObject
- (SBLockScreenUnlockRequest *)createUnlockRequest;
@end

@interface CSMainPageContentViewController : UIViewController
@end

@interface SBFLockScreenDateView : UIView
@end

@interface CSComplicationContainerViewController : UIViewController
@end

@interface NCNotificationListCell : UIView
@end

@interface CSAdjunctItemView : UIView
@end

@interface CSQuickActionsButton : UIControl
@end

/// 0.1.0~beta6, from the beta 5 device evidence (iPhone 11 Pro Max, iOS 17.4): page-sized containers.
/// CSQuickActionsView holds the flashlight and camera buttons; CSTeachableMomentsContainerView holds the
/// "swipe up" hint. Both are transparent and pass touches through except on their content.
@interface CSQuickActionsView : UIView
@end

@interface CSTeachableMomentsContainerView : UIView
@property (nonatomic, readonly) UILabel *hint;
@end

/// The Cover Sheet's scroll view (iOS 17.0.3: CSCoverSheetView's CSScrollView), an ancestor of
/// the main page. Like SpringBoard (-_setupBackgroundContentGestureOnScrollView:,
/// -_setupComplicationGestureOnScrollView:), it carries SpringBoard's own recognizers, which
/// decide by location and know nothing about Portal: a background TAP recognizer and a
/// LONG-PRESS (poster switcher) recognizer, counted here.
@interface CSScrollView : UIScrollView
@property (nonatomic, readonly) UITapGestureRecognizer *backgroundContentGestureRecognizer;
@property (nonatomic, readonly) UILongPressGestureRecognizer *posterSwitcherGestureRecognizer;
@property (nonatomic, readonly) NSInteger backgroundTaps;
@property (nonatomic, readonly) NSInteger longPresses;
@end

@interface CSCoverSheetViewController : UIViewController
@property (nonatomic, readonly) CSScrollView *scrollView;
/// How many times the class's own (original) -viewWillAppear: ran: proves a hook calls the original.
@property (class, nonatomic, readonly) NSUInteger originalWillAppearCalls;
@property (nonatomic, readonly) CSMainPageContentViewController *mainPageContentViewController;
@property (nonatomic, readonly) CSComplicationContainerViewController *complicationContainerViewController;
@property (nonatomic, readonly) SBFLockScreenDateView *dateView;
@property (nonatomic, readonly) SBDefaultCoverSheetContext *coverSheetContext;
@property (nonatomic, readonly) NSArray<NCNotificationListCell *> *notificationCells;
@property (nonatomic, readonly, nullable) CSAdjunctItemView *mediaView;
@property (nonatomic, readonly) CSQuickActionsButton *flashlight;
@property (nonatomic, readonly) CSQuickActionsButton *camera;
@property (nonatomic, readonly) UILabel *caption;
/// SpringBoard rebuilding the Lock Screen's main page: a new controller and view take over its
/// content (Portal's own views are left behind, as SpringBoard would not know about them).
- (void)rebuildMainPage;
/// NO: -mainPageContentViewController returns nil (the expected container is unavailable).
@property (nonatomic) BOOL mainPageAvailable;
- (void)setNotificationCount:(NSUInteger)count;
- (void)setShowsMedia:(BOOL)shows;
@property (nonatomic, readonly) CSQuickActionsView *quickActionsView;
@property (nonatomic, readonly) CSTeachableMomentsContainerView *teachableMomentsView;
/// The beta 5 device configuration: twelve NCNotificationListCell. Three are visible, stacked at the
/// bottom; eight are in a clipping list scrolled out of view; one is transparent (alpha 0).
/// NO restores the normal sample cells.
- (void)setDeviceEvidenceNotifications:(BOOL)on;
@property (nonatomic, readonly) NSArray<NCNotificationListCell *> *deviceEvidenceCells;
@end

@interface SBLockScreenManager : NSObject
/// What Portal calls. Counted: Portal must not call it while inactive (0.1.0~beta1 did, at launch).
+ (instancetype)sharedInstance;
/// The same object for the harness, NOT counted.
+ (instancetype)standIn;
@property (class, nonatomic, readonly) NSUInteger sharedInstanceCalls;
@property (nonatomic, strong, nullable) CSCoverSheetViewController *coverSheetViewController;
@property (nonatomic) PSIAuthMode authMode;
@property (nonatomic) BOOL uiLocked;
/// YES: behaves like an iOS without -isUILocked (-respondsToSelector: says NO): Portal must fail closed.
@property (nonatomic) BOOL uiLockedUnavailable;
@property (nonatomic, readonly) NSUInteger requestCount;
@property (nonatomic, readonly, nullable) SBLockScreenUnlockRequest *lastRequest;
@property (nonatomic, readonly) BOOL hasPendingRequest;
- (BOOL)isUILocked;
- (BOOL)unlockWithRequest:(id)request completion:(void (^)(BOOL success))completion;
/// Completes the held request (YES = authenticated). Returns the completion so tests can replay it.
- (nullable void (^)(BOOL))resolvePending:(BOOL)success;
@end

@interface SBCoverSheetPresentationManager : NSObject
+ (instancetype)sharedInstance; // counted, as above
+ (instancetype)standIn;        // not counted
@property (class, nonatomic, readonly) NSUInteger sharedInstanceCalls;
@property (nonatomic) BOOL visible;
@property (nonatomic) BOOL inSecureApp;          // -isInSecureApp
@property (nonatomic) BOOL holdsDismissal;       // YES: -setCoverSheetPresented:NO… waits for -finishDismissal
@property (nonatomic, readonly) NSUInteger dismissRequests;
@property (nonatomic, copy, nullable) void (^dismissHandler)(void); // the harness hides its window here
- (BOOL)isVisible;
- (BOOL)isInSecureApp;
- (void)setCoverSheetPresented:(BOOL)presented animated:(BOOL)animated withCompletion:(nullable void (^)(void))completion;
/// Completes a held dismissal. Returns NO if none was held.
- (BOOL)finishDismissal;
@end

/// Test double of the PROPOSED Nexus interface (Nexus 0.3.1~beta1 has none).
@interface HCGNexusPortalInterface : NSObject
+ (NSInteger)interfaceVersion;
+ (nullable instancetype)activeInterface;
+ (void)setStandInActive:(BOOL)active;
@property (class, nonatomic, readonly) NSUInteger openCount;
@property (class, nonatomic, readonly, nullable) NSString *lastSource;
- (BOOL)canOpenPanel;
- (void)openPanelFromSource:(NSString *)source completion:(void (^)(BOOL opened, NSString *_Nullable reason))completion;
@end

/// A stand-in for the injector's MSHookMessageEx (ElleKit / Substrate semantics: an
/// inherited method is first added to the class, *original receives the previous IMP).
void PSIHookMessageEx(Class cls, SEL selector, IMP replacement, IMP _Nullable *_Nullable original);

/// Darwin state as SpringBoard publishes it (preview names).
void PSIPostState(const char *name, uint64_t value);

NS_ASSUME_NONNULL_END
