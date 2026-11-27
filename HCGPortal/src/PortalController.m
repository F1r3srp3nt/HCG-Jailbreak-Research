//
//  PortalController.m
//  HCG Portal — Hakmi Capital Group
//
//  See PortalController.h. Decisions are made by the pure C core
//  (PortalCore.c): visibility, render plan, layout, menu geometry and the
//  pending protected action. This file gathers the inputs and applies the
//  results.
//
//  Security (0.1.0~beta4): Portal is an extension of the UNLOCKED iPhone.
//    - iOS decides. Portal exists on screen only while every lock-state
//      source iOS offers reports the device unlocked: the keybag
//      (-[UIApplication isProtectedDataAvailable], NO before the first unlock
//      after a reboot), SpringBoard's lock state (Darwin
//      com.apple.springboard.lockstate) and -[SBLockScreenManager isUILocked].
//      Any "locked", or any source that cannot be read, keeps it closed
//      (PortalCore portal_access). Face ID / Touch ID / passcode are never
//      touched, hooked or requested: Portal only reads the outcome.
//    - So on the locked Lock Screen nothing of Portal exists: no view, no
//      control, no accessibility element. It appears on the Cover Sheet only
//      when that is pulled down on an unlocked iPhone.
//    - Locking (lock state, screen off, keybag, Cover Sheet re-appearing)
//      revokes access at once: the overlay is removed and any pending action
//      discarded. Each revocation starts a new access epoch.
//    - Privileged actions re-check at the boundary: on selection, again when
//      the Cover Sheet has closed (portal_pending_resolve with the access
//      session), and again in the launcher right before it calls iOS.
//    - Nothing private is read: no notification content, no credentials, no
//      passcode, no biometric data. Obstacles are measured by frame only.
//    - No device command is ever executed. Devices shows "Not connected".
//

#import "PortalController.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#include <dlfcn.h>
#include <notify.h>
#include <unistd.h>

#import "PortalCompanions.h"
#import "PortalCore.h"
#import "PortalHost.h"
#import "PortalLauncher.h"
#import "PortalLog.h"
#import "PortalOverlayView.h"
#import "PortalPreferences.h"
#import "PortalView.h"

#ifndef PORTAL_BLANKED_NOTIFICATION
#define PORTAL_BLANKED_NOTIFICATION "com.apple.springboard.hasBlankedScreen"
#endif
#ifndef PORTAL_LOCKSTATE_NOTIFICATION
#define PORTAL_LOCKSTATE_NOTIFICATION "com.apple.springboard.lockstate"
#endif

@interface UIImage (PortalAppIcon)
+ (nullable UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)identifier format:(int)format scale:(CGFloat)scale;
@end

@interface NSObject (PortalSpringBoard)
+ (id)sharedInstance;
- (id)coverSheetViewController;
- (BOOL)isVisible;
- (BOOL)isPresented;
- (BOOL)isUILocked;     // SBLockScreenManager (iOS 17.0.3 header: SBLockScreenManager.h)
- (BOOL)isVisibleAndNotDisappearing; // SBCoverSheetPresentationManager (iOS 17.0.3 header)
- (BOOL)isInSecureApp;  // SBCoverSheetPresentationManager (iOS 17.0.3 header)
- (void)setCoverSheetPresented:(BOOL)presented animated:(BOOL)animated withCompletion:(void (^)(void))completion;
@end

static id PortalSharedInstance(NSString *className) {
    Class cls = NSClassFromString(className);
    if (![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    return [cls sharedInstance];
}

static NSString *const kOverlayIdentifier = @"com.hakmicapitalgroup.portal.overlay";

@interface PortalController : NSObject <PortalOverlayDelegate>
+ (instancetype)shared;
- (void)journal:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2);
@end

// MobileKeyBag's device lock state, read only (0.1.0~beta5). Resolved from the already-loaded framework;
// nothing is loaded for it. -1 when unavailable.
typedef int (*PortalMKBLockStateFunction)(CFDictionaryRef options);
static long PortalReadMobileKeyBagState(void) {
#ifdef PORTAL_PREVIEW_HOST
    return -1; // the Simulator's state says nothing about a device
#else
    static PortalMKBLockStateFunction f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = (PortalMKBLockStateFunction)dlsym(RTLD_DEFAULT, "MKBGetDeviceLockState");
        if (!f) {
            void *h = dlopen("/System/Library/PrivateFrameworks/MobileKeyBag.framework/MobileKeyBag", RTLD_NOW | RTLD_NOLOAD);
            if (h) f = (PortalMKBLockStateFunction)dlsym(h, "MKBGetDeviceLockState");
        }
    });
    return f ? (long)f(NULL) : -1;
#endif
}

static NSString *PortalRectString(CGRect r) {
    return [NSString stringWithFormat:@"(%.0f, %.0f, %.0f x %.0f)", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

@implementation PortalController {
    PortalHookInstaller _hookInstaller;
    BOOL _hooksInstalled;
    NSString *_hooksSummary;
    BOOL _blocked;
    BOOL _launched;
    BOOL _faulted;
    BOOL _active;
    NSString *_state;
    NSString *_detail;
    PortalSettings *_settings;

    int _blankToken, _lockToken;
    BOOL _screenOn, _locked;
    BOOL _coverSheetVisibleByHook;
    BOOL _opening;                  // a selected destination is opening (Cover Sheet closing)
    BOOL _flourishPending;          // play the opening animation the first time Portal shows after an unlock
    PortalAccessSession _access;    // iOS unlock state, as last read (closed at start)
    PortalAccess _accessDecision;
    NSString *_accessDetail;
    __weak UIViewController *_coverSheet;
    NSMutableArray *_observerTokens;
    NSTimer *_measureTimer;
    BOOL _relayoutScheduled;
    BOOL _statusScheduled;

    PortalOverlayView *_overlay;
    NSString *_hostSummary;
    PortalHostMeasurement *_measurement;
    PortalLayout _layout;
    PortalRenderPlan _plan;
    PortalVisibility _visibility;

    PortalLauncher *_launcher;
    PortalPending _pending;
    BOOL _updating;                 // update is not re-entrant
    CFTimeInterval _lastRaise;      // last bringSubviewToFront (rate-limited)
    NSUInteger _attachRetries;      // per Lock Screen session
    NSString *_phase;               // last breadcrumb written
    NSString *_previousSession;     // what the previous SpringBoard launch last recorded
    PortalDestinationProbe _probeCache;
    BOOL _probeValid;
    NSArray<PortalAppShortcut *> *_installedApps;
    NSString *_lastAction;
    NSMutableDictionary<NSString *, NSNumber *> *_counters;

    int _previewReduceMotion, _previewLowPower; // -1 = use the system
    int _previewProtectedData;                  // -1 = use the system

    // 0.1.0~beta5 rendering evidence (Settings › HCG Portal › Rendering Diagnostics).
    NSString *_hookRoute;
    NSMutableDictionary<NSString *, NSNumber *> *_hookCalls;
    NSMutableDictionary<NSString *, NSString *> *_hookLast;
    NSMutableArray<NSString *> *_journal;
    NSUInteger _overlaysCreated;
    NSString *_dataProtectionRaw;
    NSString *_coverSheetRaw;
    NSString *_lastAttempt;
    NSString *_lastPresented;
    NSString *_refusal;
    NSString *_lastHostProblem;
    NSDate *_bootstrappedAt;
    CFTimeInterval _grantedAt;
    BOOL _coverSheetVisibleAtGrant;
    BOOL _settling;

    // 0.1.0~beta6: the placement solver's report and the Last Presentation Attempt.
    PortalPlacementReport _report;
    PortalLayout _solverLayout;          // what the full-portal solver chose (also in test orb mode)
    NSArray<NSString *> *_attemptLines;  // the last eligible attempt, kept after the Cover Sheet closes
    NSArray<NSString *> *_failedAttemptLines;
    NSArray<NSString *> *_previousLaunchAttempt;
    NSString *_attemptOutcome;
}

+ (instancetype)shared {
    static PortalController *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[PortalController alloc] init];
    });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _state = PortalEngineStateWaiting;
        _detail = @"";
        _blankToken = _lockToken = NOTIFY_TOKEN_INVALID;
        _screenOn = YES;
        _observerTokens = [NSMutableArray array];
        _counters = [NSMutableDictionary dictionary];
        _lastAction = @"none";
        _hooksSummary = @"not installed (Portal not enabled since this respring)";
        _hostSummary = @"none";
        _previewReduceMotion = _previewLowPower = _previewProtectedData = -1;
        portal_pending_init(&_pending);
        portal_access_session_init(&_access);
        _accessDecision = PORTAL_ACCESS_UNVERIFIED;
        _accessDetail = @"not checked (Portal inactive)";
        _visibility = PORTAL_VIS_DISABLED;
        _hookCalls = [NSMutableDictionary dictionary];
        _hookLast = [NSMutableDictionary dictionary];
        _journal = [NSMutableArray array];
        _hookRoute = @"not looked up (Portal not enabled since this respring)";
        _lastAttempt = @"none";
        _lastPresented = @"never (this SpringBoard launch)";
        _refusal = @"";
    }
    return self;
}

static NSString *PortalClock(NSDate *date) {
    static NSDateFormatter *f;
    if (!f) {
        f = [[NSDateFormatter alloc] init];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"HH:mm:ss.SSS";
    }
    return [f stringFromDate:date ?: [NSDate date]];
}

/// A bounded, timestamped event history for Settings (last 80 events of this SpringBoard launch).
- (void)journal:(NSString *)format, ... {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [_journal addObject:[NSString stringWithFormat:@"%@ %@", PortalClock(nil), message]];
    while (_journal.count > 80) [_journal removeObjectAtIndex:0];
    PortalLogInfo("%{public}@", message);
    [self scheduleStatus];
}

- (void)countHook:(NSString *)name {
    _hookCalls[name] = @(_hookCalls[name].integerValue + 1);
    _hookLast[name] = PortalClock(nil);
}

- (void)count:(NSString *)name {
    _counters[name] = @(_counters[name].integerValue + 1);
}

#pragma mark - Bootstrap

static void PortalPreferencesChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[PortalController shared] preferencesChanged];
    });
}

static void PortalStatusRequested(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[PortalController shared] writeStatusNow];
    });
}

- (void)bootstrapWithHookInstaller:(PortalHookInstaller)installer {
    _hookInstaller = installer;
    _bootstrappedAt = [NSDate date];
    [self journal:@"loaded into %@ (pid %d), HCG Portal %s build %s", [NSProcessInfo processInfo].processName,
                  getpid(), PORTAL_VERSION, PORTAL_BUILD_ID];
    CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(darwin, NULL, PortalStatusRequested,
                                    (__bridge CFStringRef)PortalStatusRequestNotification, NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);

    if ([[NSFileManager defaultManager] fileExistsAtPath:PortalKillSwitchPath]) {
        [self block:PortalEngineStateKillSwitch
             detail:[NSString stringWithFormat:@"%@ exists: HCG Portal does nothing. Delete it and respring to undo.",
                                               PortalKillSwitchPath]];
        return;
    }

    _settings = [PortalPreferences loadSettings];
    PortalDiagnosticLoggingEnabled = _settings.diagnosticLogging;
    _previousSession = [PortalPreferences previousSessionSummary];
    {
        // The previous SpringBoard launch's last attempt, before this launch's status replaces it.
        NSDictionary *old = [PortalPreferences readStatus];
        id failed = old[PortalStatusKeyFailedAttempt], last = old[PortalStatusKeyAttempt];
        _previousLaunchAttempt = [failed isKindOfClass:[NSArray class]] ? failed : [last isKindOfClass:[NSArray class]] ? last : nil;
    }
    [self breadcrumb:@"bootstrap"];

    if (!NSClassFromString(@"CSCoverSheetViewController") || !NSClassFromString(@"SBLockScreenManager")) {
        [self block:PortalEngineStateIncompatible
             detail:@"This iOS version has no CSCoverSheetViewController / SBLockScreenManager. Nothing is shown."];
        return;
    }

    // Crash guard, counted on EVERY SpringBoard launch with Portal installed, enabled or not
    // (0.1.0~beta1/2 counted only while enabled, so a crash in the disabled path never tripped it).
    {
        NSInteger unstable = [PortalPreferences consecutiveUnstableLaunches];
        if (portal_launch_guard_blocks(unstable, PORTAL_MAX_UNSTABLE_LAUNCHES)) {
            [self block:PortalEngineStateAutoDisabled
                 detail:[NSString stringWithFormat:@"%ld SpringBoard launches in a row ended within %.0f s with HCG "
                                                   @"Portal installed. Portal does nothing this launch. Turn Enable off "
                                                   @"and on (or reset), then respring, to try again.",
                                                   (long)unstable, PORTAL_STABLE_AFTER_SECONDS]];
            return;
        }
        [PortalPreferences setConsecutiveUnstableLaunches:unstable + 1];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PORTAL_STABLE_AFTER_SECONDS * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                           [PortalPreferences setConsecutiveUnstableLaunches:0];
                           PortalLogDebug("launch marked stable");
                       });
    }

    CFNotificationCenterAddObserver(darwin, NULL, PortalPreferencesChanged,
                                    (__bridge CFStringRef)PortalPreferencesChangedNotification, NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);

    __weak PortalController *weakSelf = self;
    __block id launchToken =
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
                                                          [[NSNotificationCenter defaultCenter] removeObserver:launchToken];
                                                          launchToken = nil;
                                                          [weakSelf springBoardLaunched];
                                                      }];
    // Late injection: the launch notification was missed. Carry on anyway.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf springBoardLaunched];
    });
    [self setState:_settings.enabled ? PortalEngineStateWaiting : PortalEngineStateDisabled
            detail:_settings.enabled ? @"Waiting for SpringBoard to finish launching." : @""];
    [self writeStatusNow];
}

- (void)block:(NSString *)state detail:(NSString *)detail {
    _blocked = YES;
    [self journal:@"blocked (%@): %@", state, detail];
    [self setState:state detail:detail];
    [self writeStatusNow];
}

- (void)springBoardLaunched {
    if (_launched) return;
    _launched = YES;
    [self journal:@"SpringBoard finished launching; Enable is %@%@", _settings.enabled ? @"on" : @"off",
                  _settings.diagnosticOrb ? @", Cover Sheet test orb on" : @""];
    [self apply];
}

- (void)setState:(NSString *)state detail:(NSString *)detail {
    _state = state;
    _detail = detail ?: @"";
    PortalLogInfo("state %{public}@: %{public}@", state, _detail);
}

#pragma mark - Reconciliation

- (void)preferencesChanged {
    if (_blocked) return;
    @try {
        _settings = [PortalPreferences loadSettings];
        PortalDiagnosticLoggingEnabled = _settings.diagnosticLogging;
        if (!_settings.enabled) _faulted = NO; // Enable off clears a fault; on again retries
        PortalLogDebug("preferences %{public}@", _settings.description);
        [self apply];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"reload: %@", exception.reason]];
    }
}

- (void)apply {
    if (_blocked || !_launched) return;
    @try {
        if (_settings.enabled && !_faulted) {
            if ([self activate]) [self setState:PortalEngineStateActive detail:@""];
            [self journal:@"apply: enabled (%@), state %@", _settings.diagnosticOrb ? @"test orb" : @"full portal", _state];
        } else {
            if (_active) [self journal:@"apply: disabled"];
            [self deactivate];
            if (!_faulted) [self setState:PortalEngineStateDisabled detail:@""];
        }
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"apply: %@", exception.reason]];
        return;
    }
    [self scheduleStatus];
}

- (void)fault:(NSString *)reason {
    PortalLogError("fault: %{public}@", reason);
    [self journal:@"FAULT: %@", reason];
    _faulted = YES;
    @try {
        [self deactivate];
    } @catch (NSException *exception) {
        PortalLogError("deactivate after fault raised %{public}@", exception.reason);
    }
    [self setState:PortalEngineStateFault
            detail:[NSString stringWithFormat:@"%@ — Portal was removed from the Lock Screen. Turn Enable off and on "
                                              @"to retry.",
                                              reason]];
    [self writeStatusNow];
}

- (BOOL)activate {
    if (!_hooksInstalled && _hookInstaller) {
        [self breadcrumb:@"installing hooks"];
        NSString *failure = _hookInstaller();
        [self breadcrumb:failure ? @"hooks unavailable" : @"hooks installed"];
        [self journal:@"hooks: %@ (route: %@)", failure ?: @"installed", _hookRoute];
        if (failure) {
            // Nothing was hooked or attached: SpringBoard and the Lock Screen are untouched.
            [self noteHooks:[NSString stringWithFormat:@"none: %@", failure]];
            [self setState:PortalEngineStateIncompatible
                    detail:[NSString stringWithFormat:@"%@ HCG Portal stays inactive and the Lock Screen is unchanged. "
                                                      @"Turn Enable off and on, or respring, to try again.",
                                                      failure]];
            return NO;
        }
        _hooksInstalled = YES;
    }
    if (!_launcher) _launcher = [[PortalLauncher alloc] init];
    if (!_active) {
        _active = YES;
        [self startSystemObservers];
    }
    _probeValid = NO;
    [self refreshApps];
    [self update];
    return YES;
}

- (void)deactivate {
    if (_pending.awaiting) {
        portal_pending_cancel(&_pending);
        [self count:@"actionsDiscarded"];
        _lastAction = @"Portal turned off: the pending action was discarded";
    }
    _opening = NO;
    _flourishPending = NO;
    _active = NO;
    portal_access_session_apply(&_access, PORTAL_ACCESS_UNVERIFIED); // closed; a new epoch on the next grant
    _accessDecision = PORTAL_ACCESS_UNVERIFIED;
    _accessDetail = @"not checked (Portal inactive)";
    [self stopSystemObservers];
    [_measureTimer invalidate];
    _measureTimer = nil;
    if (_overlay) {
        [self detachOverlay];
        _overlay.delegate = nil;
        _overlay = nil;
        [PortalCompanions postLightingEvent:@"hidden" palette:_settings.appearance.palette intensity:0];
    }
    _hostSummary = @"none";
    _visibility = _blocked ? PORTAL_VIS_KILL_SWITCH : PORTAL_VIS_DISABLED;
}

#pragma mark - System observers

static BOOL PortalReadNotifyState(int token, uint64_t *state) {
    if (token == NOTIFY_TOKEN_INVALID) return NO;
    return notify_get_state(token, state) == NOTIFY_STATUS_OK;
}

- (void)startSystemObservers {
    __weak PortalController *weakSelf = self;
    dispatch_queue_t main = dispatch_get_main_queue();
    if (notify_register_dispatch(PORTAL_BLANKED_NOTIFICATION, &_blankToken, main, ^(int token) {
            [weakSelf blankedChanged];
        }) != NOTIFY_STATUS_OK)
        _blankToken = NOTIFY_TOKEN_INVALID;
    if (notify_register_dispatch(PORTAL_LOCKSTATE_NOTIFICATION, &_lockToken, main, ^(int token) {
            [weakSelf lockStateChanged];
        }) != NOTIFY_STATUS_OK)
        _lockToken = NOTIFY_TOKEN_INVALID;
    uint64_t state = 0;
    _screenOn = PortalReadNotifyState(_blankToken, &state) ? state == 0 : YES; // unreadable: assume lit (access decides)
    state = 0;
    _locked = PortalReadNotifyState(_lockToken, &state) ? state != 0 : YES; // unreadable: locked

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    // The keybag locking or unlocking (public notifications): re-read every source.
    for (NSNotificationName name in @[
             UIApplicationProtectedDataWillBecomeUnavailable, UIApplicationProtectedDataDidBecomeAvailable
         ]) {
        [_observerTokens addObject:[center addObserverForName:name
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification *note) {
                                                       [weakSelf accessSourceChanged:@"protected data"];
                                                   }]];
    }
    for (NSNotificationName name in @[
             UIAccessibilityReduceMotionStatusDidChangeNotification, NSProcessInfoPowerStateDidChangeNotification
         ]) {
        [_observerTokens addObject:[center addObserverForName:name
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification *note) {
                                                       [weakSelf update];
                                                   }]];
    }
}

- (void)stopSystemObservers {
    if (_blankToken != NOTIFY_TOKEN_INVALID) notify_cancel(_blankToken);
    if (_lockToken != NOTIFY_TOKEN_INVALID) notify_cancel(_lockToken);
    _blankToken = _lockToken = NOTIFY_TOKEN_INVALID;
    for (id token in _observerTokens) [[NSNotificationCenter defaultCenter] removeObserver:token];
    [_observerTokens removeAllObjects];
}

- (void)blankedChanged {
    @try {
        uint64_t state = 0;
        _screenOn = PortalReadNotifyState(_blankToken, &state) ? state == 0 : YES;
        if (_screenOn) {
            [self refreshApps]; // an app may have been removed meanwhile
            _probeValid = NO;
        }
        if (!_screenOn) {
            [_overlay collapseAnimated:NO];
            if (_pending.awaiting) {
                // The phone went dark while something was opening: never act later.
                portal_pending_cancel(&_pending);
                _opening = NO;
                [self count:@"actionsDiscarded"];
                _lastAction = @"Screen turned off: the pending action was discarded";
            }
        }
        [self refreshAccess:@"screen"];
        [self update];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"screen state: %@", exception.reason]];
    }
}

- (void)lockStateChanged {
    @try {
        uint64_t state = 0;
        _locked = PortalReadNotifyState(_lockToken, &state) ? state != 0 : YES; // unreadable: locked
        [self refreshAccess:@"lock state"];
        [self update];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"lock state: %@", exception.reason]];
    }
}

- (void)accessSourceChanged:(NSString *)source {
    @try {
        [self refreshAccess:source];
        [self update];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"%@: %@", source, exception.reason]];
    }
}

#pragma mark - Access (the iOS unlock state)

static int PortalSignal(BOOL known, BOOL value) {
    return known ? (value ? PORTAL_SIGNAL_YES : PORTAL_SIGNAL_NO) : PORTAL_SIGNAL_UNKNOWN;
}

/// Reads every lock-state source iOS offers, without changing anything. Only while Portal is
/// active and SpringBoard has finished launching (SpringBoard's singletons are never created
/// by Portal).
- (PortalAccessInput)readAccessInput:(NSString **)detail {
    PortalAccessInput in;
    NSMutableArray<NSString *> *notes = [NSMutableArray array];
    // Data protection: MobileKeyBag's device lock state where it can be read (read only), otherwise
    // -[UIApplication isProtectedDataAvailable]. Both raw values are reported.
    BOOL uiProtectedData = [UIApplication sharedApplication].isProtectedDataAvailable;
    long mkb = PortalReadMobileKeyBagState();
    int dataProtection = mkb >= 0 ? portal_data_protection_signal(mkb) : (uiProtectedData ? PORTAL_SIGNAL_YES : PORTAL_SIGNAL_NO);
#ifdef PORTAL_PREVIEW_HOST
    if (_previewProtectedData >= 0) dataProtection = _previewProtectedData != 0 ? PORTAL_SIGNAL_YES : PORTAL_SIGNAL_NO;
#endif
    _dataProtectionRaw = [NSString stringWithFormat:@"MKBGetDeviceLockState %@; isProtectedDataAvailable %@; decided by %@",
                                                    mkb >= 0 ? [NSString stringWithFormat:@"%ld", mkb] : @"unavailable",
                                                    uiProtectedData ? @"YES" : @"NO", mkb >= 0 ? @"MobileKeyBag" : @"UIApplication"];
    in.protectedDataAvailable = dataProtection;
    if (dataProtection == PORTAL_SIGNAL_NO) [notes addObject:@"protected data unavailable (locked, or not unlocked since restart)"];
    else if (dataProtection == PORTAL_SIGNAL_UNKNOWN)
        [notes addObject:[NSString stringWithFormat:@"data protection state %ld not recognised", mkb]];

    uint64_t state = 0;
    BOOL readable = PortalReadNotifyState(_lockToken, &state);
    in.lockStateLocked = PortalSignal(readable, state != 0);
    if (!readable) [notes addObject:@"lockstate unreadable"];
    else if (state != 0) [notes addObject:@"lockstate locked"];

    id manager = PortalSharedInstance(@"SBLockScreenManager");
    BOOL hasUILocked = [manager respondsToSelector:@selector(isUILocked)];
    BOOL uiLocked = hasUILocked && [manager isUILocked];
    in.uiLocked = PortalSignal(hasUILocked, uiLocked);
    if (!hasUILocked) [notes addObject:@"SBLockScreenManager -isUILocked unavailable"];
    else if (uiLocked) [notes addObject:@"Lock Screen UI locked"];

    id presentation = PortalSharedInstance(@"SBCoverSheetPresentationManager");
    BOOL hasSecureApp = [presentation respondsToSelector:@selector(isInSecureApp)];
    BOOL secureApp = hasSecureApp && [presentation isInSecureApp];
    in.inSecureApp = PortalSignal(hasSecureApp, secureApp);
    if (secureApp) [notes addObject:@"camera over the Lock Screen"];

    uint64_t blank = 0;
    BOOL blankReadable = PortalReadNotifyState(_blankToken, &blank);
    in.screenOn = PortalSignal(blankReadable, blank == 0);
    if (blankReadable && blank != 0) [notes addObject:@"screen off"];

    if (detail) *detail = notes.count ? [notes componentsJoinedByString:@", "] : @"every source reports unlocked";
    return in;
}

/// Re-reads the unlock state and applies it. Revocation is immediate: the overlay leaves the
/// Cover Sheet and anything pending is discarded. Never calls -update (callers do).
- (BOOL)refreshAccess:(NSString *)trigger {
    if (!_active || !_launched) {
        portal_access_session_apply(&_access, PORTAL_ACCESS_UNVERIFIED);
        _accessDecision = PORTAL_ACCESS_UNVERIFIED;
        return NO;
    }
    NSString *detail = nil;
    PortalAccessInput input = [self readAccessInput:&detail];
    PortalAccess decision = portal_access(&input);
    BOOL wasGranted = _access.granted;
    BOOL revoked = portal_access_session_apply(&_access, decision);
    _accessDecision = decision;
    _accessDetail = detail;
    if (revoked) [self accessRevoked:trigger ?: @"update"];
    if (wasGranted != _access.granted)
        [self journal:@"access %s (%@): %@ [%@]", portal_access_name(decision), trigger ?: @"update", detail, _dataProtectionRaw];
    if (!wasGranted && _access.granted) {
        _grantedAt = CACurrentMediaTime();
        _coverSheetVisibleAtGrant = [self coverSheetVisible];
        [self count:@"accessGrants"];
        _flourishPending = YES;
        _probeValid = NO;
        [self refreshApps];
    }
    if (wasGranted != _access.granted) {
        PortalLogInfo("access %{public}s (%{public}@): %{public}@", portal_access_name(decision), trigger ?: @"update", detail);
        [self scheduleStatus];
    }
    return _access.granted;
}

- (void)accessRevoked:(NSString *)trigger {
    [self count:@"accessRevocations"];
    [self journal:@"access revoked (%@): portal removed%@", trigger, _pending.awaiting ? @", pending action discarded" : @""];
    _flourishPending = NO;
    if (_overlay.expanded) [_overlay collapseAnimated:NO];
    [self detachOverlay];
    if (_pending.awaiting) {
        portal_pending_cancel(&_pending);
        [self count:@"actionsDiscarded"];
        _lastAction = [NSString stringWithFormat:@"iPhone locked (%@): the pending action was discarded", trigger];
    }
    _opening = NO;
}

/// Whether something selected at `epoch` may still run: re-reads the sources now.
- (BOOL)accessPermitsEpoch:(unsigned)epoch {
    [self refreshAccess:@"action"];
    return portal_access_permits(&_access, epoch);
}

- (BOOL)reduceMotion {
    return _previewReduceMotion >= 0 ? _previewReduceMotion : UIAccessibilityIsReduceMotionEnabled();
}

- (BOOL)lowPower {
    return _previewLowPower >= 0 ? _previewLowPower : [NSProcessInfo processInfo].lowPowerModeEnabled;
}

#pragma mark - Cover Sheet

- (UIViewController *)currentCoverSheet {
    UIViewController *cs = _coverSheet;
    if (cs) return cs;
    Class manager = NSClassFromString(@"SBLockScreenManager");
    if ([manager respondsToSelector:@selector(sharedInstance)]) {
        id m = [manager sharedInstance];
        if ([m respondsToSelector:@selector(coverSheetViewController)]) {
            id vc = [m coverSheetViewController];
            if ([vc isKindOfClass:[UIViewController class]]) cs = vc;
        }
    }
    _coverSheet = cs;
    return cs;
}

- (BOOL)coverSheetVisible {
    // 0.1.0~beta5: -isVisible (then -isPresented), the interfaces other HCG tweaks rely on.
    // 0.1.0~beta4 used -isVisibleAndNotDisappearing only, never observed on a device; it is now
    // only reported. The flash during the post-unlock dismissal is avoided by a settle delay in -update.
    Class cls = NSClassFromString(@"SBCoverSheetPresentationManager");
    id m = [cls respondsToSelector:@selector(sharedInstance)] ? [cls sharedInstance] : nil;
    NSString *(^yn)(SEL) = ^NSString *(SEL sel) {
        if (![m respondsToSelector:sel]) return @"n/a";
        return ((BOOL(*)(id, SEL))objc_msgSend)(m, sel) ? @"YES" : @"NO";
    };
    UIViewController *cs = [self currentCoverSheet];
    BOOL windowShown = cs.isViewLoaded && cs.view.window && !cs.view.window.hidden;
    BOOL visible;
    NSString *source;
    if ([m respondsToSelector:@selector(isVisible)]) {
        visible = [m isVisible];
        source = @"isVisible";
    } else if ([m respondsToSelector:@selector(isPresented)]) {
        visible = [m isPresented];
        source = @"isPresented";
    } else if (_coverSheetVisibleByHook) {
        visible = YES;
        source = @"viewWillAppear: hook";
    } else {
        visible = windowShown;
        source = @"its window";
    }
    _coverSheetRaw = [NSString stringWithFormat:@"isVisible %@, isPresented %@, isVisibleAndNotDisappearing %@, hook %@, window %@ -> %@ (by %@)",
                                                yn(@selector(isVisible)), yn(@selector(isPresented)),
                                                yn(@selector(isVisibleAndNotDisappearing)), _coverSheetVisibleByHook ? @"appeared" : @"gone",
                                                windowShown ? @"shown" : @"hidden", visible ? @"visible" : @"not visible", source];
    return visible;
}

- (void)adoptCoverSheet:(UIViewController *)coverSheet {
    if (coverSheet) _coverSheet = coverSheet; // weak: never keeps SpringBoard's controller alive
}

/// Attaches the single overlay to the Cover Sheet's main page, once per host. Called only
/// while the Cover Sheet is on screen AND iOS reports the device unlocked (see -update). Returns the host,
/// or nil: then Portal stays hidden and the Lock Screen is left exactly as it is.
- (UIView *)attachIfPossible {
    UIViewController *cs = [self currentCoverSheet];
    NSString *reason = nil;
    UIView *host = [PortalHost hostViewForCoverSheet:cs reason:&reason];
    if (!host) {
        _hostSummary = reason ?: @"Lock Screen container unavailable";
        if (![_hostSummary isEqualToString:_lastHostProblem]) [self journal:@"host refused: %@", _hostSummary];
        _lastHostProblem = _hostSummary;
        [self detachOverlay];
        return nil;
    }
    _lastHostProblem = nil;
    if (!_overlay) {
        _overlaysCreated++;
        [self journal:@"overlay created (#%lu)", (unsigned long)_overlaysCreated];
        _overlay = [[PortalOverlayView alloc] initWithFrame:host.bounds];
        _overlay.accessibilityIdentifier = kOverlayIdentifier;
        _overlay.delegate = self;
        _overlay.hidden = YES;
    }
    if (_overlay.superview != host) {
        [self breadcrumb:@"attaching to the Lock Screen"];
        if (_overlay.superview) [self detachOverlay];
        _overlay.hidden = YES; // shown by -update once measured
        _overlay.frame = host.bounds;
        [host addSubview:_overlay];
        _lastRaise = CACurrentMediaTime();
        [self count:@"attaches"];
        [self journal:@"attached to %@ in %@ (window level %.0f)", reason, NSStringFromClass([host.window class]),
                      (double)host.window.windowLevel];
        [self breadcrumb:@"on the Lock Screen"];
    } else if (host.subviews.lastObject != _overlay) {
        // Something was added above the portal: raise it, at most once a second, so it
        // never fights the Lock Screen's own layout. Too soon: check again shortly (coalesced).
        if (CACurrentMediaTime() - _lastRaise > 1.0) {
            [host bringSubviewToFront:_overlay];
            _lastRaise = CACurrentMediaTime();
            [self count:@"raises"];
        } else {
            [self scheduleRelayout];
        }
    }
    _hostSummary = reason;
    return host;
}

/// Removes the overlay from SpringBoard's view hierarchy and cancels everything that could
/// call back into it. Between Lock Screen sessions Portal leaves nothing inside the Cover Sheet.
- (void)detachOverlay {
    [_measureTimer invalidate];
    _measureTimer = nil;
    if (!_overlay.superview) return;
    [_overlay prepareForDetach];
    _overlay.hidden = YES;
    [_overlay removeFromSuperview];
    [self count:@"detaches"];
    [self journal:@"detached"];
    [self breadcrumb:@"off the Lock Screen"];
}

- (void)breadcrumb:(NSString *)phase {
    if ([phase isEqualToString:_phase]) return;
    _phase = [phase copy];
    [PortalPreferences recordPhase:phase];
}

- (void)coverSheetWillAppear:(id)coverSheet {
    [self countHook:@"viewWillAppear"];
    if (!_active) return;
    [self journal:@"Cover Sheet will appear"];
    @try {
        _coverSheetVisibleByHook = YES;
        _attachRetries = 0;
        [self refreshAccess:@"Cover Sheet appeared"]; // locking brings the Cover Sheet back
        [self adoptCoverSheet:[coverSheet isKindOfClass:[UIViewController class]] ? coverSheet : nil];
        [self update];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"appear: %@", exception.reason]];
    }
}

- (void)coverSheetDidDisappear:(id)coverSheet {
    [self countHook:@"viewDidDisappear"];
    if (!_active) return;
    [self journal:@"Cover Sheet did disappear"];
    @try {
        _coverSheetVisibleByHook = NO;
        [self detachOverlay];         // whatever SpringBoard's own state says, leave the Cover Sheet now
        [self update];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"disappear: %@", exception.reason]];
    }
}

- (void)coverSheetDidLayout:(id)coverSheet {
    [self countHook:@"viewDidLayoutSubviews"];
    if (!_active || _visibility == PORTAL_VIS_SCREEN_OFF) return;
    [self scheduleRelayout];
}

- (void)scheduleRelayout {
    // Lock Screen layout passes (dozens per second during transitions) are coalesced into at
    // most one update every 250 ms, always outside SpringBoard's own layout pass.
    if (_relayoutScheduled || !_active) return;
    _relayoutScheduled = YES;
    __weak PortalController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PortalController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_relayoutScheduled = NO;
        [strongSelf update];
    });
}

#pragma mark - Update (the one place that applies decisions)

- (void)update {
    if (!_active) return;
    if (_updating) { // never re-entered from a callback it triggers
        [self scheduleRelayout];
        return;
    }
    _updating = YES;
    [self count:@"updates"];
    @try {
        PortalAppearance appearance = _settings.appearance;
        _plan = portal_render_plan(&appearance, [self reduceMotion], [self lowPower], _settings.lowPowerPolicy,
                                   _settings.unlockAnimation);
        [self refreshAccess:nil]; // every update re-reads the unlock state first
        BOOL coverSheetVisible = [self coverSheetVisible];

        // Right after an unlock the Lock Screen slides away while iOS already reports unlocked: wait
        // briefly so the portal never flashes on it. Pulled down later, the Cover Sheet attaches at once.
        BOOL settling = _access.granted && _coverSheetVisibleAtGrant && CACurrentMediaTime() - _grantedAt < 0.7;
        _settling = settling;
        if (settling) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self update];
            });
        }
        // Attached only while the Cover Sheet is on screen on an UNLOCKED iPhone; detached otherwise.
        BOOL eligible = _launched && _screenOn && coverSheetVisible && _access.granted && !settling;
        UIView *host = nil;
        if (eligible) {
            host = [self attachIfPossible];
            if (!host && _attachRetries < 6) { // the main page may not be in its window yet
                _attachRetries++;
                [self scheduleRelayout];
            }
        } else {
            [self detachOverlay];
        }
        if (host) {
            _overlay.frame = host.bounds;
            _measurement = [PortalHost measureHost:host coverSheet:[self currentCoverSheet] exclude:_overlay];
            PortalLayoutInput input = _measurement.input;
            PortalPlacement placement = _settings.placement;
            _solverLayout = portal_place(&input, &placement, _settings.compactOrb, &_report);
            _layout = _solverLayout;
            if (_settings.diagnosticOrb) {
                // Test orb (0.1.0~beta6): a fixed 88 pt orb in the measured safe area, from neither the solver nor
                // any earlier layout, so attachment and touch are checked independently of placement.
                _layout = portal_test_orb_layout(&input.bounds, &input.safe);
            }
        }
        _overlay.diagnosticMode = _settings.diagnosticOrb;
        if (eligible) {
            _lastAttempt = [NSString stringWithFormat:@"%@ host %@, layout %s %.0f pt", PortalClock(nil), host ? @"found" : @"none",
                                                      portal_layout_mode_name(_layout.mode), _layout.diameter];
        }

        PortalVisibilityInput v;
        memset(&v, 0, sizeof v);
        v.enabled = _settings.enabled;
        v.killSwitch = 0;
        v.fault = _faulted;
        v.hostAttached = host != nil || !eligible; // when not eligible, report the real reason
        // While settling nothing is attached: report it as not yet on the Cover Sheet, never as shown.
        v.coverSheetVisible = coverSheetVisible && !settling;
        v.screenOn = _screenOn;
        v.accessGranted = _access.granted;
        v.opening = _opening;
        v.layoutMode = _layout.mode;
        v.planDraws = _plan.draw || _settings.diagnosticOrb;
        PortalVisibility previous = _visibility;
        _visibility = portal_visibility(&v);
        BOOL visible = _visibility == PORTAL_VIS_VISIBLE;

        if (previous != _visibility) {
            _refusal = [self refusalReason];
            [self journal:@"visibility %s -> %s%@%@", portal_visibility_name(previous), portal_visibility_name(_visibility),
                          visible ? @"" : @": ", visible ? @"" : _refusal];
        }
        if (_overlay.superview && !_settings.diagnosticOrb) {
            _overlay.animationsAllowed = _plan.animate;
            _overlay.palette = _settings.appearance.palette;
            [_overlay.portalView applyAppearance:_settings.appearance plan:_plan];
            if (visible) {
                PortalLayoutInput input = _measurement.input;
                [_overlay applyLayout:_layout safe:input.safe animated:previous == PORTAL_VIS_VISIBLE];
                // Availability is refreshed while collapsed, so an open menu never rebuilds under a finger.
                if (!_overlay.expanded) [_overlay setMainItems:[self mainItems]];
                if (_flourishPending && previous != PORTAL_VIS_VISIBLE) {
                    // The first appearance after an unlock ("Opening animation on unlock").
                    _flourishPending = NO;
                    if (_plan.unlockAnimation) {
                        [_overlay.portalView playUnlockFlourish];
                        [self count:@"unlockFlourishes"];
                        [PortalCompanions postLightingEvent:@"unlock" palette:_settings.appearance.palette
                                                  intensity:_settings.appearance.intensity];
                    }
                }
            } else if (_overlay.expanded) {
                [_overlay collapseAnimated:NO];
            }
            _overlay.hidden = !visible;
            _overlay.portalView.paused = !visible; // hidden or dark: no animation work at all
        } else if (_overlay.superview) {
            // Cover Sheet test orb: static, no animation, no menu. Nothing is inherited from a full-portal layout:
            // the orb's frame comes from portal_test_orb_layout and the overlay is made fully opaque.
            _overlay.portalView.paused = YES;
            if (visible) {
                PortalLayoutInput input = _measurement.input;
                [_overlay applyLayout:_layout safe:input.safe animated:NO];
                _overlay.alpha = 1;
            }
            _overlay.hidden = !visible;
        }
        if (visible && previous != PORTAL_VIS_VISIBLE && _overlay.superview) {
            CGRect orb = [_overlay convertRect:_overlay.orbFrame toView:nil];
            _lastPresented = [NSString stringWithFormat:@"%@ %@, orb %@ in a %@ window", PortalClock(nil),
                                                        _settings.diagnosticOrb ? @"test orb" : @"full portal", PortalRectString(orb),
                                                        PortalRectString(_overlay.window.bounds)];
            [self journal:@"presented: %@", _lastPresented];
        }
        if (eligible) [self recordAttemptWithHost:host visible:visible];
        if (visible) {
            if (!_measureTimer) {
                // A slow safety net for layout changes the hook does not report
                // (a notification arriving). Only while the portal is on screen.
                __weak PortalController *weakSelf = self;
                _measureTimer = [NSTimer scheduledTimerWithTimeInterval:1.5
                                                                repeats:YES
                                                                  block:^(NSTimer *t) {
                                                                      [weakSelf update];
                                                                  }];
                _measureTimer.tolerance = 0.5;
            }
        } else {
            [_measureTimer invalidate];
            _measureTimer = nil;
        }
        if (previous != _visibility) {
            PortalLogDebug("visibility %s -> %s", portal_visibility_name(previous), portal_visibility_name(_visibility));
            if (!visible && previous == PORTAL_VIS_VISIBLE)
                [PortalCompanions postLightingEvent:@"hidden" palette:_settings.appearance.palette intensity:0];
            [self scheduleStatus];
        }
        if (portal_pending_expire(&_pending, CACurrentMediaTime())) {
            _opening = NO;
            [self count:@"actionsDiscarded"];
            _lastAction = @"The destination did not open in time: the pending action was discarded";
        }
    } @catch (NSException *exception) {
        _updating = NO;
        [self fault:[NSString stringWithFormat:@"update: %@", exception.reason]];
        return;
    }
    _updating = NO;
}

/// Why Portal is not shown, in words, from the current decision.
- (NSString *)refusalReason {
    switch (_visibility) {
        case PORTAL_VIS_VISIBLE: return @"";
        case PORTAL_VIS_DISABLED: return @"Enable HCG Portal is off";
        case PORTAL_VIS_KILL_SWITCH: return @"kill switch file present at launch";
        case PORTAL_VIS_FAULT: return [NSString stringWithFormat:@"fault: %@", _detail ?: @""];
        case PORTAL_VIS_LOCKED:
            return [NSString stringWithFormat:@"iPhone not verified unlocked: %s, %@", portal_access_name(_accessDecision), _accessDetail ?: @""];
        case PORTAL_VIS_NO_HOST: return [NSString stringWithFormat:@"no Cover Sheet container: %@", _hostSummary ?: @""];
        case PORTAL_VIS_SCREEN_OFF: return @"screen off";
        case PORTAL_VIS_NOT_COVER_SHEET:
            if (_settling) return @"just unlocked: waiting 0.7 s for the Lock Screen to finish sliding away";
            return [NSString stringWithFormat:@"Cover Sheet not on screen (%@). Pull it down from the top after unlocking.", _coverSheetRaw ?: @"?"];
        case PORTAL_VIS_OPENING: return @"opening a destination";
        case PORTAL_VIS_NO_ROOM:
            if (_settings.diagnosticOrb)
                return [NSString stringWithFormat:@"the test orb does not fit the safe area %@", [self safeText]];
            return [NSString stringWithFormat:@"no safe position: %@ (obstacles: %@)", [self solverSummary],
                                              _measurement.obstacleSummary ?: @"?"];
        case PORTAL_VIS_LOW_POWER_HIDDEN: return @"Low Power Mode is set to hide the portal";
    }
    return [NSString stringWithFormat:@"%s", portal_visibility_name(_visibility)];
}

/// Evidence for every stage of rendering, read from the live objects. Only while Portal is active
/// (SpringBoard's singletons are never touched otherwise).
- (NSDictionary<NSString *, NSString *> *)renderEvidence {
    NSMutableDictionary<NSString *, NSString *> *e = [NSMutableDictionary dictionary];
    NSProcessInfo *pi = [NSProcessInfo processInfo];
    e[@"process"] = [NSString stringWithFormat:@"%@ pid %d (%@), Portal loaded at %@", pi.processName, getpid(),
                                               [NSBundle mainBundle].bundleIdentifier ?: @"?", _bootstrappedAt ? PortalClock(_bootstrappedAt) : @"?"];
    e[@"tweak"] = [NSString stringWithFormat:@"%s (build %s)", PORTAL_VERSION, PORTAL_BUILD_ID];
    e[@"hookRoute"] = _hookRoute ?: @"";
    NSMutableArray *calls = [NSMutableArray array];
    for (NSString *k in @[ @"viewWillAppear", @"viewDidDisappear", @"viewDidLayoutSubviews" ])
        [calls addObject:[NSString stringWithFormat:@"%@ %ld%@", k, (long)_hookCalls[k].integerValue,
                                                    _hookLast[k] ? [NSString stringWithFormat:@" (last %@)", _hookLast[k]] : @""]];
    e[@"hookCalls"] = [calls componentsJoinedByString:@", "];
    e[@"mode"] = _settings.diagnosticOrb ? @"Cover Sheet test orb (static, no menu)" : @"full portal";
    e[@"lastAttempt"] = _lastAttempt ?: @"none";
    e[@"lastPresented"] = _lastPresented ?: @"never";
    e[@"refusal"] = _visibility == PORTAL_VIS_VISIBLE ? @"none (shown)" : [self refusalReason];
    e[@"overlays"] = [NSString stringWithFormat:@"created %lu, attached %@, attaches %ld, detaches %ld", (unsigned long)_overlaysCreated,
                                                _overlay.superview ? @"YES" : @"NO", (long)_counters[@"attaches"].integerValue,
                                                (long)_counters[@"detaches"].integerValue];
    if (!(_active && _launched)) {
        e[@"note"] = @"Portal inactive: SpringBoard's Lock Screen objects are not consulted.";
        return e;
    }
    [self coverSheetVisible]; // refreshes the raw presentation flags
    e[@"dataProtection"] = _dataProtectionRaw ?: @"not read yet";
    e[@"coverSheet"] = _coverSheetRaw ?: @"not read yet";
    UIView *host = _overlay.superview;
    if (host) {
        UIWindow *w = host.window;
        NSString *scene = @"none";
        if (w.windowScene) {
            UISceneActivationState st = w.windowScene.activationState;
            scene = st == UISceneActivationStateForegroundActive ? @"foreground active"
                    : st == UISceneActivationStateForegroundInactive ? @"foreground inactive"
                    : st == UISceneActivationStateBackground ? @"background" : @"unattached";
        }
        e[@"window"] = [NSString stringWithFormat:@"%@ level %.0f, %@, key %@, scene %@, bounds %@", NSStringFromClass([w class]),
                                                  (double)w.windowLevel, w.hidden ? @"HIDDEN" : @"shown", w.isKeyWindow ? @"YES" : @"no",
                                                  scene, PortalRectString(w.bounds)];
        e[@"host"] = [NSString stringWithFormat:@"%@ frame in window %@", NSStringFromClass([host class]),
                                                PortalRectString([host convertRect:host.bounds toView:nil])];
        CGRect orb = [_overlay convertRect:_overlay.orbFrame toView:nil];
        BOOL onScreen = w && CGRectIntersectsRect(orb, w.bounds);
        e[@"frames"] = [NSString stringWithFormat:@"overlay %@ in host; orb %@ in window; on screen %@", PortalRectString(_overlay.frame),
                                                  PortalRectString(orb), onScreen ? @"YES" : @"NO"];
        // Anything between the orb and the window that hides, fades or clips it.
        NSMutableArray *problems = [NSMutableArray array];
        for (UIView *v = _overlay; v; v = v.superview) {
            if (v.hidden) [problems addObject:[NSString stringWithFormat:@"%@ hidden", NSStringFromClass([v class])]];
            if (v.alpha < 0.98) [problems addObject:[NSString stringWithFormat:@"%@ alpha %.2f", NSStringFromClass([v class]), v.alpha]];
            if (v.clipsToBounds && v != _overlay) {
                CGRect clip = [v convertRect:v.bounds toView:nil];
                if (!CGRectContainsRect(clip, orb))
                    [problems addObject:[NSString stringWithFormat:@"%@ clips the orb to %@", NSStringFromClass([v class]), PortalRectString(clip)]];
            }
            if (v.layer.mask) [problems addObject:[NSString stringWithFormat:@"%@ has a mask", NSStringFromClass([v class])]];
        }
        e[@"visibility"] = [NSString stringWithFormat:@"overlay %@ alpha %.2f; orb %@; %@", _overlay.hidden ? @"HIDDEN" : @"shown",
                                                      _overlay.alpha, _overlay.layout.mode == PORTAL_LAYOUT_HIDDEN ? @"hidden by layout" : @"laid out",
                                                      problems.count ? [problems componentsJoinedByString:@"; "] : @"no ancestor hides, fades or clips it"];
        // What a finger at the orb's centre would reach.
        CGPoint centre = CGPointMake(CGRectGetMidX(orb), CGRectGetMidY(orb));
        UIView *hit = onScreen ? [w hitTest:centre withEvent:nil] : nil;
        BOOL reaches = NO;
        for (UIView *v = hit; v; v = v.superview)
            if (v == _overlay) reaches = YES;
        NSMutableArray *chain = [NSMutableArray array];
        for (UIView *v = hit; v && chain.count < 6; v = v.superview) [chain addObject:NSStringFromClass([v class])];
        e[@"hitTest"] = [NSString stringWithFormat:@"a touch at the orb's centre reaches %@ (%@)", reaches ? @"PORTAL" : @"something else",
                                                   chain.count ? [chain componentsJoinedByString:@" < "] : @"nothing"];
        PortalView *pv = _overlay.portalView;
        e[@"animation"] = [NSString stringWithFormat:@"%@, %ld running animations, particles %@, menu %@", pv.isPaused ? @"paused" : @"running",
                                                     (long)pv.runningAnimationCount, pv.emitterActive ? @"on" : @"off",
                                                     _overlay.expanded ? @"open" : @"closed"];
        if (_settings.diagnosticOrb) e[@"testOrb"] = [NSString stringWithFormat:@"%ld taps", (long)_overlay.diagnosticTaps];
    } else {
        e[@"host"] = _hostSummary ?: @"none";
    }
    return e;
}

#pragma mark - Last Presentation Attempt (0.1.0~beta6)

static NSString *PortalRectText(double x, double y, double w, double h) {
    return [NSString stringWithFormat:@"(%.0f, %.0f, %.0f x %.0f)", x, y, w, h];
}

- (NSString *)safeText {
    PortalLayoutInput input = _measurement.input;
    return PortalRectText(input.safe.x, input.safe.y, input.safe.w, input.safe.h);
}

- (NSString *)obstacleName:(int)index {
    if (index < 0) return @"the bottom reserve (flashlight, camera, home indicator)";
    NSArray *names = _measurement.obstacleNames;
    NSString *name = index < (int)names.count ? names[index] : @"?";
    PortalRect r = _measurement.input.obstacles[index < PORTAL_MAX_OBSTACLES ? index : 0];
    return [NSString stringWithFormat:@"#%d %@ %@", index, name, PortalRectText(r.x, r.y, r.w, r.h)];
}

/// One line per candidate the solver tried.
- (NSArray<NSString *> *)candidateLines {
    NSMutableArray *lines = [NSMutableArray array];
    for (int i = 0; i < _report.candidateCount && i < PORTAL_MAX_CANDIDATES; i++) {
        PortalCandidate c = _report.candidates[i];
        NSString *head = [NSString stringWithFormat:@"%s %s %.0f pt", portal_layout_mode_name(c.mode), portal_column_name(c.column), c.diameter];
        if (c.result == PORTAL_CANDIDATE_ACCEPTED) {
            [lines addObject:[NSString stringWithFormat:@"%@ at (%.0f, %.0f): ACCEPTED", head, c.cx, c.cy]];
        } else if (c.result == PORTAL_CANDIDATE_NO_GAP) {
            [lines addObject:[NSString stringWithFormat:@"%@, column x %.0f: rejected, tallest free gap %.0f pt, %@ %@", head, c.cx,
                                                        c.largestGap, c.largestGap > 0 ? @"ended by" : @"closed by",
                                                        [self obstacleName:c.blocker]]];
        } else {
            [lines addObject:[NSString stringWithFormat:@"%@: rejected, %s (free region %.0f pt high, %.0f pt wide)", head,
                                                        portal_candidate_result_name(c.result), _report.regionBottom - _report.regionTop,
                                                        _report.regionRight - _report.regionLeft]];
        }
    }
    return lines;
}

/// Why the solver found nothing, in one sentence.
- (NSString *)solverSummary {
    if (_report.candidateCount == 0) return @"the safe area is too small for any portal";
    double tallest = 0;
    int blocker = -1;
    for (int i = 0; i < _report.candidateCount; i++)
        if (_report.candidates[i].largestGap >= tallest) {
            tallest = _report.candidates[i].largestGap;
            blocker = _report.candidates[i].blocker;
        }
    return [NSString stringWithFormat:@"no column has %.0f pt free between the clock (y %.0f) and the bottom reserve (y %.0f); the tallest "
                                      @"gap is %.0f pt, ended by %@",
                                      PORTAL_COMPACT_SIZE, _report.regionTop,
                                      _report.regionBottom, tallest, [self obstacleName:blocker]];
}

/// Rebuilds the Last Presentation Attempt from the live objects after an eligible update. Kept when the
/// Cover Sheet closes; the last attempt that did not present is kept separately.
- (void)recordAttemptWithHost:(UIView *)host visible:(BOOL)visible {
    NSMutableArray<NSString *> *l = [NSMutableArray array];
    NSString *mode = _settings.diagnosticOrb ? @"Cover Sheet TEST ORB (fixed 88 pt, independent of the placement solver)"
                     : _settings.compactOrb ? @"FULL PORTAL, Compact Orb on" : @"FULL PORTAL";
    [l addObject:[NSString stringWithFormat:@"%@ mode: %@", PortalClock(nil), mode]];
    NSString *outcome = visible ? [NSString stringWithFormat:@"PRESENTED (%s, %.0f pt)", portal_layout_mode_name(_layout.mode), _layout.diameter]
                                : [NSString stringWithFormat:@"NOT SHOWN: %@", [self refusalReason]];
    [l addObject:[@"result: " stringByAppendingString:outcome]];
    if (!host) {
        [l addObject:[NSString stringWithFormat:@"host: none: %@", _hostSummary ?: @"?"]];
    } else {
        PortalHostMeasurement *m = _measurement;
        PortalLayoutInput in = m.input;
        for (NSString *g in m.geometryLines) [l addObject:[@"geometry: " stringByAppendingString:g]];
        [l addObject:[NSString stringWithFormat:@"clock: anchor y %.0f (%@)", _report.anchor,
                                                _report.anchorEstimated ? @"ESTIMATED: no clock view measured" : m.anchorSource]];
        for (NSString *c in m.clockLines) [l addObject:[@"  clock: " stringByAppendingString:c]];
        [l addObject:[NSString stringWithFormat:@"obstacles: %d measured; %d below the clock used, %d above it ignored, %d invalid",
                                                in.obstacleCount, _report.obstaclesUsed, _report.obstaclesAboveAnchor, _report.obstaclesInvalid]];
        for (int i = 0; i < in.obstacleCount; i++) [l addObject:[@"  " stringByAppendingString:[self obstacleName:i]]];
        for (NSString *g in m.ignoredLines) [l addObject:[@"  ignored: " stringByAppendingString:g]];
        [l addObject:[NSString stringWithFormat:@"free region: y %.0f to %.0f, x %.0f to %.0f (safe area %@)", _report.regionTop,
                                                _report.regionBottom, _report.regionLeft, _report.regionRight, [self safeText]]];
        [l addObject:@"candidates (full-portal solver, in order):"];
        for (NSString *c in [self candidateLines]) [l addObject:[@"  " stringByAppendingString:c]];
        if (_solverLayout.mode == PORTAL_LAYOUT_HIDDEN) {
            [l addObject:[@"solver: NO SAFE POSITION: " stringByAppendingString:[self solverSummary]]];
        } else {
            double r = _solverLayout.diameter / 2;
            [l addObject:[NSString stringWithFormat:@"solver: %s %.0f pt, rect %@ in host", portal_layout_mode_name(_solverLayout.mode),
                                                    _solverLayout.diameter,
                                                    PortalRectText(_solverLayout.cx - r, _solverLayout.cy - r, _solverLayout.diameter, _solverLayout.diameter)]];
        }
        if (_layout.mode != PORTAL_LAYOUT_HIDDEN) {
            double r = _layout.diameter / 2;
            CGRect sel = CGRectMake(_layout.cx - r, _layout.cy - r, _layout.diameter, _layout.diameter);
            [l addObject:[NSString stringWithFormat:@"selected: %@%@ in host, %@ in window", _settings.diagnosticOrb ? @"test orb " : @"",
                                                    PortalRectString(sel), PortalRectString([host convertRect:sel toView:nil])]];
        } else {
            [l addObject:@"selected: none (hidden)"];
        }
        // What is actually on screen now.
        UIWindow *w = host.window;
        CGRect orbInOverlay = _overlay.orbFrame;
        CGRect orbInWindow = [_overlay convertRect:orbInOverlay toView:nil];
        [l addObject:[NSString stringWithFormat:@"overlay: %@, frame %@ in host, %@ in window, hidden %@, alpha %.2f",
                                                _overlay.superview == host ? @"attached to the host" : @"NOT attached to the host",
                                                PortalRectString(_overlay.frame), PortalRectString([_overlay convertRect:_overlay.bounds toView:nil]),
                                                _overlay.hidden ? @"YES" : @"no", _overlay.alpha]];
        [l addObject:[NSString stringWithFormat:@"orb: frame %@ in window, hidden %@, alpha %.2f, %@", PortalRectString(orbInWindow),
                                                _overlay.orbHidden ? @"YES" : @"no", _overlay.orbAlpha,
                                                _settings.diagnosticOrb ? @"test orb drawing" : (_overlay.portalView.hidden ? @"renderer HIDDEN" : @"renderer shown")]];
        // The part of the orb that can be seen: clipped by every clipping ancestor and the window.
        CGRect seen = CGRectNull;
        if (w && !CGRectIsEmpty(orbInOverlay)) {
            seen = orbInWindow;
            for (UIView *a = _overlay; a && a != w; a = a.superview)
                if (a.clipsToBounds || a.layer.masksToBounds) seen = CGRectIntersection(seen, [a convertRect:a.bounds toView:nil]);
            seen = CGRectIntersection(seen, w.bounds);
        }
        double area = orbInWindow.size.width * orbInWindow.size.height;
        double seenArea = CGRectIsNull(seen) ? 0 : seen.size.width * seen.size.height;
        BOOL drawn = visible && !_overlay.hidden && _overlay.alpha >= 0.02 && !_overlay.orbHidden && _overlay.orbAlpha >= 0.02;
        [l addObject:[NSString stringWithFormat:@"on screen: %@ (%.0f %% of the orb inside the screen and every clip)%@",
                                                drawn && seenArea > 0 ? @"YES" : @"NO", area > 0 ? 100.0 * seenArea / area : 0.0,
                                                drawn ? @"" : @"; not drawn now"]];
        if (drawn && seenArea > 0) {
            CGPoint centre = CGPointMake(CGRectGetMidX(orbInWindow), CGRectGetMidY(orbInWindow));
            UIView *hit = [w hitTest:centre withEvent:nil];
            BOOL reaches = NO;
            for (UIView *v = hit; v; v = v.superview)
                if (v == _overlay) reaches = YES;
            [l addObject:[NSString stringWithFormat:@"touch at the orb's centre reaches: %@ (%@)", reaches ? @"PORTAL" : @"SOMETHING ELSE",
                                                    hit ? NSStringFromClass([hit class]) : @"nothing"]];
        }
    }
    _attemptLines = l;
    if (!visible) _failedAttemptLines = l;
    if (![outcome isEqualToString:_attemptOutcome ?: @""]) {
        _attemptOutcome = outcome;
        [self journal:@"attempt (%@): %@", _settings.diagnosticOrb ? @"test orb" : @"full portal", outcome];
        [self scheduleStatus];
    }
}

#pragma mark - Destinations

- (PortalDestinationProbe)probe {
    // File and class checks are cached; refreshed on enable, screen on and when the menu opens.
    if (_probeValid) return _probeCache;
    PortalDestinationProbe p;
    memset(&p, 0, sizeof p);
    p.launcherAvailable = _launcher.available;
    p.nexusInstalled = [PortalCompanions nexusInstalled];
    p.nexusOpenInterface = [PortalCompanions nexusOpenInterfaceAvailable];
    p.animationCenterInstalled = [PortalCompanions animationCenterInstalled];
    p.appCount = (int)_installedApps.count;
    _probeCache = p;
    _probeValid = YES;
    return p;
}

- (void)refreshApps {
    NSMutableArray *apps = [NSMutableArray array];
    for (PortalAppShortcut *app in _settings.apps)
        if ([_launcher isApplicationInstalled:app.bundleIdentifier]) [apps addObject:app];
    _installedApps = apps;
    _probeValid = NO;
}

static NSString *PortalStatusText(PortalAvailability a) {
    switch (a) {
        case PORTAL_AVAIL_AVAILABLE: return @"";
        case PORTAL_AVAIL_NOT_INSTALLED: return @"Not installed";
        case PORTAL_AVAIL_NEEDS_INTERFACE: return @"Update needed";
        case PORTAL_AVAIL_NOT_CONNECTED: return @"Not connected";
        case PORTAL_AVAIL_NO_APPS: return @"None chosen";
        case PORTAL_AVAIL_LAUNCHER_UNAVAILABLE: return @"Unavailable";
    }
    return @"Unavailable";
}

- (NSArray<PortalMenuItem *> *)mainItems {
    PortalDestinationProbe probe = [self probe];
    NSArray *spec = @[
        @[ @(PORTAL_DEST_NEXUS), @"circle.hexagongrid.fill" ], @[ @(PORTAL_DEST_BACKGROUNDS), @"photo.on.rectangle.angled" ],
        @[ @(PORTAL_DEST_DEVICES), @"dot.radiowaves.left.and.right" ], @[ @(PORTAL_DEST_APPS), @"square.grid.2x2.fill" ]
    ];
    NSMutableArray *items = [NSMutableArray array];
    for (NSArray *s in spec) {
        int dest = [s[0] intValue];
        PortalMenuItem *item = [PortalMenuItem itemWithTitle:[PortalCompanions titleForDestination:dest]
                                                      symbol:s[1]
                                                 destination:dest
                                                        item:-1];
        item.availability = portal_destination_availability(dest, &probe);
        item.statusText = PortalStatusText(item.availability);
        [items addObject:item];
    }
    return items;
}

- (NSArray<PortalMenuItem *> *)appItems {
    PortalDestinationProbe probe = [self probe];
    NSMutableArray *items = [NSMutableArray array];
    for (NSUInteger i = 0; i < _installedApps.count && i < PORTAL_MENU_MAX_ITEMS; i++) {
        PortalAppShortcut *app = _installedApps[i];
        PortalMenuItem *item = [PortalMenuItem itemWithTitle:app.name symbol:@"app.fill" destination:PORTAL_DEST_APP_ITEM item:(int)i];
        if ([UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)])
            item.image = [UIImage _applicationIconImageForBundleIdentifier:app.bundleIdentifier format:0 scale:UIScreen.mainScreen.scale];
        item.availability = portal_destination_availability(PORTAL_DEST_APP_ITEM, &probe);
        item.statusText = PortalStatusText(item.availability);
        [items addObject:item];
    }
    return items;
}

#pragma mark PortalOverlayDelegate

- (void)portalOverlayWillExpand:(PortalOverlayView *)overlay {
    // Companions may have been installed or removed since the last probe: check again so the
    // menu that is about to open shows the current availability.
    _probeValid = NO;
    [overlay setMainItems:[self mainItems]];
}

- (void)portalOverlayDiagnosticTap:(PortalOverlayView *)overlay {
    [self count:@"testOrbTaps"];
    [self journal:@"test orb tapped (%ld)", (long)overlay.diagnosticTaps];
}

- (void)portalOverlayDidExpand:(PortalOverlayView *)overlay {
    [self count:@"expansions"];
    [self journal:@"menu opened"];
    [PortalCompanions postLightingEvent:@"expanded" palette:_settings.appearance.palette intensity:_settings.appearance.intensity];
}

- (void)portalOverlayDidCollapse:(PortalOverlayView *)overlay {
    [self count:@"collapses"];
    if (overlay.superview) [self journal:@"menu closed"];
    [PortalCompanions postLightingEvent:@"collapsed" palette:_settings.appearance.palette intensity:_settings.appearance.intensity];
}

- (void)portalOverlay:(PortalOverlayView *)overlay didSelectItem:(PortalMenuItem *)item {
    @try {
        [self select:item];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"select: %@", exception.reason]];
    }
}

- (void)select:(PortalMenuItem *)item {
    [self journal:@"selected %s%@", portal_destination_id(item.destination),
                  item.item >= 0 ? [NSString stringWithFormat:@" %d", item.item + 1] : @""];
    // Action boundary 1: iOS must report the device unlocked right now. If not, the overlay is
    // already gone (refreshAccess revoked it) and nothing happens.
    if (![self refreshAccess:@"selection"]) {
        [self count:@"selectionsRefused"];
        [self update];
        return;
    }
    if (_pending.awaiting) {
        [_overlay showMessage:@"Opening…"];
        return;
    }
    PortalDestinationProbe probe = [self probe];
    PortalAvailability availability = portal_destination_availability(item.destination, &probe);
    if (availability != PORTAL_AVAIL_AVAILABLE) {
        [self count:@"unavailableTaps"];
        [_overlay showMessage:[PortalCompanions messageForDestination:item.destination availability:availability]];
        return;
    }
    if (item.destination == PORTAL_DEST_APPS) {
        [self refreshApps];
        [_overlay showAppItems:[self appItems]];
        return;
    }
    if (item.destination == PORTAL_DEST_APP_ITEM && (item.item < 0 || item.item >= (int)_installedApps.count)) {
        [_overlay showMessage:@"That app is no longer installed."];
        return;
    }
    if (!portal_destination_performs_action(item.destination)) return;

    unsigned generation =
        portal_pending_begin(&_pending, item.destination, item.item, CACurrentMediaTime(), _access.epoch);
    if (!generation) return;
    [self count:@"actionsRequested"];
    [self breadcrumb:[NSString stringWithFormat:@"selected %s", portal_destination_id(item.destination)]];
    _opening = YES;
    [_overlay collapseAnimated:NO];
    [self update];
    __weak PortalController *weakSelf = self;
    [self closeCoverSheetThen:^(BOOL closed) {
        [weakSelf openingPrepared:generation closed:closed];
    }];
}

/// Closes the Cover Sheet (as a swipe up would) so the destination opens in front, then calls
/// `next` once on the main queue. Without SpringBoard's interface it just continues: opening an
/// app takes the Cover Sheet away itself.
- (void)closeCoverSheetThen:(void (^)(BOOL closed))next {
    __block BOOL called = NO;
    void (^once)(BOOL) = ^(BOOL closed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (called) return;
            called = YES;
            next(closed);
        });
    };
    id manager = PortalSharedInstance(@"SBCoverSheetPresentationManager");
    if ([self coverSheetVisible] && [manager respondsToSelector:@selector(setCoverSheetPresented:animated:withCompletion:)]) {
        @try {
            [manager setCoverSheetPresented:NO
                                   animated:YES
                             withCompletion:^{
                                 once(YES);
                             }];
        } @catch (NSException *exception) {
            PortalLogError("closing the Cover Sheet raised %{public}@", exception.reason);
            once(NO);
        }
    } else {
        once(YES);
    }
}

- (void)openingPrepared:(unsigned)generation closed:(BOOL)closed {
    @try {
        BOOL current = _pending.awaiting && _pending.generation == generation;
        // Action boundary 2: every source is read again now. A relock since the selection (even
        // if unlocked again meanwhile) changed the access epoch and discards the action.
        [self refreshAccess:@"before opening"];
        PortalPendingOutcome o = portal_pending_resolve(&_pending, generation, closed, CACurrentMediaTime(), &_access);
        if (current) _opening = NO;
        if (!o.perform) {
            if (current) {
                [self count:@"actionsDiscarded"];
                _lastAction = !_access.granted ? @"iPhone locked before it opened: nothing was done"
                              : closed         ? @"Locked and unlocked again, or too late: nothing was done"
                                               : @"The Cover Sheet did not close: nothing was done";
            }
            [self update];
            [self scheduleStatus];
            return;
        }
        [self perform:o];
        [self update];
    } @catch (NSException *exception) {
        [self fault:[NSString stringWithFormat:@"opening: %@", exception.reason]];
    }
}

- (void)perform:(PortalPendingOutcome)o {
    [self count:@"actionsPerformed"];
    [self breadcrumb:[NSString stringWithFormat:@"opening %s", portal_destination_id(o.destination)]];
    [PortalCompanions postLightingEvent:@"opened" palette:_settings.appearance.palette intensity:_settings.appearance.intensity];
    __weak PortalController *weakSelf = self;
    unsigned epoch = _access.epoch;
    // Action boundary 3: the launcher asks again right before it calls iOS.
    BOOL (^gate)(void) = ^BOOL {
        PortalController *strongSelf = weakSelf;
        return strongSelf && [strongSelf accessPermitsEpoch:epoch];
    };
    switch (o.destination) {
        case PORTAL_DEST_APP_ITEM: {
            if (o.item < 0 || o.item >= (int)_installedApps.count) {
                _lastAction = @"The chosen app disappeared before it could open";
                break;
            }
            NSString *bundle = _installedApps[o.item].bundleIdentifier;
            int index = o.item + 1;
            _lastAction = [NSString stringWithFormat:@"Opening app %d", index];
            [_launcher openApplication:bundle
                                  gate:gate
                            completion:^(PortalLaunchResult result) {
                                [weakSelf noteAction:[NSString stringWithFormat:@"App %d %@", index, PortalLaunchResultText(result)]];
                            }];
            break;
        }
        case PORTAL_DEST_BACKGROUNDS: {
            _lastAction = @"Opening Settings (HCG Animation Center)";
            [_launcher openApplication:PortalSettingsBundleIdentifier
                                  gate:gate
                            completion:^(PortalLaunchResult result) {
                                [weakSelf noteAction:[NSString stringWithFormat:@"Settings for HCG Animation Center %@",
                                                                                PortalLaunchResultText(result)]];
                            }];
            break;
        }
        case PORTAL_DEST_NEXUS: {
            if (!gate()) {
                _lastAction = @"iPhone locked: HCG Nexus was not opened";
                break;
            }
            _lastAction = @"Opening HCG Nexus";
            [PortalCompanions openNexusPanelWithCompletion:^(BOOL opened, NSString *reason) {
                [weakSelf noteAction:opened ? @"HCG Nexus opened"
                                            : [NSString stringWithFormat:@"HCG Nexus did not open: %@", reason ?: @"no reason"]];
            }];
            break;
        }
        default:
            _lastAction = @"Nothing to do";
            break;
    }
    [self scheduleStatus];
}

- (void)noteAction:(NSString *)action {
    _lastAction = action;
    [self journal:@"%@", action];
    PortalLogInfo("%{public}@", action);
    [self scheduleStatus];
}

#pragma mark - Status

- (NSDictionary *)statusDictionary {
    PortalLayoutInput input = _measurement.input;
    // SpringBoard's Lock Screen objects (SBLockScreenManager, SBCoverSheetPresentationManager)
    // and companions' runtime interfaces are only consulted while Portal is active, which is
    // never before SpringBoard has finished launching. The bootstrap writes this status from
    // the constructor's queue on every launch, enabled or not: it must not create or call
    // SpringBoard singletons there (0.1.0~beta1 did; see CHANGELOG 0.1.0~beta2).
    BOOL live = _active && _launched;
    NSString *scene = live ? [NSString stringWithFormat:@"screen %@, lockstate %@, Cover Sheet %@",
                                                        _screenOn ? @"on" : @"off", _locked ? @"locked" : @"unlocked",
                                                        [self coverSheetVisibleSafe] ? @"visible" : @"hidden"]
                           : @"not observed (Portal inactive)";
    NSDictionary *touches = PortalOverlayTouchDiagnostics();
    NSString *touch = [NSString stringWithFormat:@"%@ down, %@ up, %@ cancelled, %@ taps, %@ activations; last cancelled by %@",
                                                 touches[@"down"], touches[@"up"], touches[@"cancelled"], touches[@"taps"],
                                                 touches[@"activations"], touches[@"lastCanceller"]];
    return @{
        PortalStatusKeyState : _state ?: @"",
        PortalStatusKeyDetail : _detail ?: @"",
        PortalStatusKeyVisibility : @(portal_visibility_name(_visibility)),
        PortalStatusKeyLayout : _measurement ? [NSString stringWithFormat:@"%s, %.0f pt at (%.0f, %.0f); anchor %@ at %.0f; obstacles: %@",
                                                                           portal_layout_mode_name(_layout.mode), _layout.diameter,
                                                                           _layout.cx, _layout.cy, _measurement.anchorSource,
                                                                           input.anchorKnown ? input.anchorBottom : _layout.anchor,
                                                                           _measurement.obstacleSummary]
                                             : @"not measured yet",
        PortalStatusKeyPlan : [NSString stringWithFormat:@"%@%@%@", _plan.draw ? (_plan.animate ? @"animating" : @"static") : @"hidden",
                                                         _plan.particles ? @", particles" : @"",
                                                         _plan.reason == PORTAL_PLAN_REDUCE_MOTION      ? @" (Reduce Motion)"
                                                         : _plan.reason == PORTAL_PLAN_LOW_POWER_STATIC ? @" (Low Power: static)"
                                                         : _plan.reason == PORTAL_PLAN_LOW_POWER_ECONOMY ? @" (Low Power: economy)"
                                                         : _plan.reason == PORTAL_PLAN_LOW_POWER_HIDDEN  ? @" (Low Power: hidden)"
                                                                                                         : @""],
        PortalStatusKeyHost : _hostSummary ?: @"none",
        PortalStatusKeyScene : scene,
        PortalStatusKeyAccess : [NSString stringWithFormat:@"%s: %@", portal_access_name(_accessDecision), _accessDetail ?: @""],
        PortalStatusKeyTouch : touch,
        PortalStatusKeyRender : [self renderEvidence],
        PortalStatusKeyJournal : [_journal copy],
        PortalStatusKeyAttempt : _attemptLines ?: @[],
        PortalStatusKeyFailedAttempt : _failedAttemptLines ?: @[],
        PortalStatusKeyPreviousAttempt : _previousLaunchAttempt ?: @[],
        PortalStatusKeyLauncher : _launcher.route ?: @"not checked",
        PortalStatusKeyCompanions : [PortalCompanions summaryIncludingRuntime:live],
        PortalStatusKeyLastAction : _lastAction ?: @"none",
        PortalStatusKeyCounters : [_counters copy],
        PortalStatusKeyHooks : _hooksSummary ?: @"",
        PortalStatusKeyPreviousSession : _previousSession ?: @"",
        PortalStatusKeyPhase : _phase ?: @"",
        PortalStatusKeyTweakVersion : @PORTAL_VERSION,
        PortalStatusKeyBuildID : @PORTAL_BUILD_ID,
        PortalStatusKeySystemVersion : [NSProcessInfo processInfo].operatingSystemVersionString ?: @"",
        PortalStatusKeyTimestamp : [NSDate date],
    };
}

- (BOOL)coverSheetVisibleSafe {
    if (!_active || !_launched) return NO; // never touch SpringBoard's singletons while inactive
    @try {
        return [self coverSheetVisible];
    } @catch (NSException *exception) {
        return NO;
    }
}

- (void)scheduleStatus {
    if (_statusScheduled) return;
    _statusScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self->_statusScheduled = NO;
        [self writeStatusNow];
    });
}

- (void)writeStatusNow {
    @try {
        [PortalPreferences writeStatus:[self statusDictionary]];
        notify_post(PortalStatusUpdatedNotification.UTF8String);
    } @catch (NSException *exception) {
        PortalLogError("could not write status: %{public}@", exception.reason);
    }
}

#pragma mark - Preview hooks

- (void)noteHooks:(NSString *)summary {
    _hooksSummary = [summary copy];
}

- (void)noteHookRoute:(NSString *)route {
    _hookRoute = [route copy];
}

#ifdef PORTAL_PREVIEW_HOST
- (PortalOverlayView *)previewOverlay {
    return _overlay;
}
- (BOOL)previewMeasureTimerRunning {
    return _measureTimer.isValid;
}
- (void)previewSetReduceMotion:(int)rm lowPower:(int)lp {
    _previewReduceMotion = rm;
    _previewLowPower = lp;
    [self update];
}
- (void)previewSetProtectedData:(int)available {
    _previewProtectedData = available;
    [self accessSourceChanged:@"protected data"];
}
#endif

@end

#pragma mark - C entry points

void PortalControllerBootstrap(PortalHookInstaller installHooks) {
    @autoreleasepool {
#ifndef PORTAL_PREVIEW_HOST
        if (![[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
#endif
        @try {
            [[PortalController shared] bootstrapWithHookInstaller:installHooks];
        } @catch (NSException *exception) {
            PortalLogError("bootstrap raised %{public}@; HCG Portal stays inactive", exception.reason);
        }
    }
}

void PortalControllerNoteHooks(NSString *summary) {
    [[PortalController shared] noteHooks:summary];
}

void PortalControllerNoteHookRoute(NSString *route) {
    [[PortalController shared] noteHookRoute:route];
}

void PortalControllerCoverSheetWillAppear(id coverSheet) {
    [[PortalController shared] coverSheetWillAppear:coverSheet];
}

void PortalControllerCoverSheetDidDisappear(id coverSheet) {
    [[PortalController shared] coverSheetDidDisappear:coverSheet];
}

void PortalControllerCoverSheetDidLayout(id coverSheet) {
    [[PortalController shared] coverSheetDidLayout:coverSheet];
}

#ifdef PORTAL_PREVIEW_HOST
NSDictionary *PortalControllerPreviewStatus(void) {
    return [[PortalController shared] statusDictionary];
}

id PortalControllerPreviewOverlay(void) {
    return [[PortalController shared] previewOverlay];
}

void PortalControllerPreviewReload(void) {
    [[PortalController shared] preferencesChanged];
}

void PortalControllerPreviewSetSystemInputs(int reduceMotion, int lowPower) {
    [[PortalController shared] previewSetReduceMotion:reduceMotion lowPower:lowPower];
}

void PortalControllerPreviewRelayout(void) {
    [[PortalController shared] update];
}

void PortalControllerPreviewInjectFault(void) {
    [[PortalController shared] fault:@"preview-injected exception"];
}

BOOL PortalControllerPreviewMeasureTimerRunning(void) {
    return [[PortalController shared] previewMeasureTimerRunning];
}

void PortalControllerPreviewSetProtectedData(int available) {
    [[PortalController shared] previewSetProtectedData:available];
}
#endif
