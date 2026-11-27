//
//  PortalHost.m
//  HCG Portal — Hakmi Capital Group
//

#import "PortalHost.h"

@interface NSObject (PortalCoverSheet)
- (id)mainPageContentViewController;
- (id)dateView;
- (id)dateViewController;
- (id)complicationContainerViewController;
@end

@implementation PortalHostMeasurement
@end

// 0.1.0~beta6: raised from 2500 / 18 (iOS 17's Cover Sheet is deeper); the count visited and whether the
// walk was cut short are reported.
static const NSUInteger kMaxViewsVisited = 6000;
static const NSUInteger kMaxDepth = 40;
static const NSUInteger kMaxReportLines = 40;

static BOOL PortalViewIsShown(UIView *view) {
    for (UIView *v = view; v; v = v.superview) {
        if (v.hidden || v.alpha < 0.02) return NO;
        if ([v isKindOfClass:[UIWindow class]]) break;
    }
    return view.window != nil && view.bounds.size.width > 1 && view.bounds.size.height > 1;
}

@implementation PortalHost

+ (UIView *)hostViewForCoverSheet:(UIViewController *)coverSheet reason:(NSString **)reason {
    // Only the Lock Screen's main page is an acceptable container. There is deliberately
    // no fallback (0.1.0~beta1/2 fell back to the Cover Sheet's own root view): if the
    // expected container is unavailable, Portal stays hidden and the Lock Screen is untouched.
    if (!coverSheet) {
        if (reason) *reason = @"Lock Screen container unavailable: no Cover Sheet view controller";
        return nil;
    }
    if (![coverSheet respondsToSelector:@selector(mainPageContentViewController)]) {
        if (reason) *reason = @"Lock Screen container unavailable: no mainPageContentViewController on this iOS";
        return nil;
    }
    id main = [coverSheet mainPageContentViewController];
    if (![main isKindOfClass:[UIViewController class]]) {
        if (reason) *reason = @"Lock Screen container unavailable: no main page controller";
        return nil;
    }
    Class expected = NSClassFromString(@"CSMainPageContentViewController");
    if (expected && ![main isKindOfClass:expected]) {
        if (reason) *reason = [NSString stringWithFormat:@"Lock Screen container unavailable: unexpected %@", NSStringFromClass([main class])];
        return nil;
    }
    if (![main isViewLoaded]) {
        if (reason) *reason = @"Lock Screen container unavailable: main page not loaded";
        return nil;
    }
    UIView *view = [main view];
    if (!view.window || view.window.hidden || view.bounds.size.width < 1 || view.bounds.size.height < 1) {
        if (reason) *reason = @"Lock Screen container unavailable: main page not on screen";
        return nil;
    }
    if (reason) *reason = [NSString stringWithFormat:@"%@.view", NSStringFromClass([main class])];
    return view;
}

static BOOL NameHas(NSString *name, NSArray<NSString *> *tokens) {
    for (NSString *t in tokens)
        if ([name rangeOfString:t].location != NSNotFound) return YES;
    return NO;
}

static UIView *ViewOf(id object) {
    if ([object isKindOfClass:[UIView class]]) return object;
    if ([object isKindOfClass:[UIViewController class]] && [object isViewLoaded]) return [object view];
    return nil;
}

static NSString *RectText(CGRect r) {
    if (CGRectIsNull(r)) return @"(none)";
    return [NSString stringWithFormat:@"(%.0f, %.0f, %.0f x %.0f)", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static NSString *InsetsText(UIEdgeInsets i) {
    return [NSString stringWithFormat:@"{%.0f, %.0f, %.0f, %.0f}", i.top, i.left, i.bottom, i.right];
}

+ (CGRect)visibleRectOfView:(UIView *)view inHost:(UIView *)host {
    UIWindow *window = view.window;
    if (!window || !host.window || host.window != window) return CGRectNull;
    CGRect r = view.bounds;
    UIView *current = view;
    for (UIView *a = view.superview; a; a = a.superview) {
        r = [current convertRect:r toView:a];
        current = a;
        if (a.clipsToBounds || a.layer.masksToBounds) {
            r = CGRectIntersection(r, a.bounds);
            if (CGRectIsNull(r) || CGRectIsEmpty(r)) return CGRectNull;
        }
        if (a == window) break;
    }
    if (current != window) r = [current convertRect:r toView:window];
    r = CGRectIntersection(r, window.bounds); // the window is the screen here
    if (CGRectIsNull(r) || CGRectIsEmpty(r)) return CGRectNull;
    r = [host convertRect:r fromView:window];
    r = CGRectIntersection(r, host.bounds);
    if (CGRectIsNull(r) || r.size.width <= 1 || r.size.height <= 1) return CGRectNull;
    return r;
}

/// Something is drawn by this view itself (not only by its subviews).
static BOOL HasOwnContent(UIView *v) {
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text.length > 0 || ((UILabel *)v).attributedText.length > 0;
    if ([v isKindOfClass:[UIImageView class]]) return ((UIImageView *)v).image != nil;
    if ([v isKindOfClass:[UIControl class]] || [v isKindOfClass:[UIVisualEffectView class]]) return YES;
    if (v.layer.contents != nil) return YES;
    if (v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor) > 0.02) return YES;
    return NO;
}

+ (PortalHostMeasurement *)measureHost:(UIView *)host coverSheet:(UIViewController *)coverSheet exclude:(UIView *)exclude {
    __block PortalLayoutInput in; // the obstacle block below adds to it
    memset(&in, 0, sizeof in);
    CGRect b = host.bounds;
    in.bounds = (PortalRect){b.origin.x, b.origin.y, b.size.width, b.size.height};
    UIWindow *window = host.window;
    UIEdgeInsets insets = window ? window.safeAreaInsets : host.safeAreaInsets;
    CGRect safe = UIEdgeInsetsInsetRect(b, insets);
    NSMutableArray<NSString *> *geometry = [NSMutableArray array];
    // The host may be offset inside the window: express the window's safe area in host coordinates.
    if (window) {
        CGRect windowSafe = UIEdgeInsetsInsetRect(window.bounds, window.safeAreaInsets);
        CGRect converted = [host convertRect:windowSafe fromView:window];
        safe = CGRectIntersection(converted, b);
        if (CGRectIsNull(safe) || CGRectIsEmpty(safe)) safe = b;
        CGRect hostInWindow = [host convertRect:b toView:window];
        [geometry addObject:[NSString stringWithFormat:@"host %@ bounds %@, frame in window %@%@", NSStringFromClass([host class]),
                                                       RectText(b), RectText(hostInWindow),
                                                       CGAffineTransformIsIdentity(host.transform) ? @"" : @", transformed"]];
        [geometry addObject:[NSString stringWithFormat:@"window %@ bounds %@, screen %@, safe insets %@ (host's own %@)",
                                                       NSStringFromClass([window class]), RectText(window.bounds),
                                                       RectText(window.screen.bounds), InsetsText(window.safeAreaInsets),
                                                       InsetsText(host.safeAreaInsets)]];
        [geometry addObject:[NSString stringWithFormat:@"safe area: window %@ -> host %@, used %@", RectText(windowSafe),
                                                       RectText(converted), RectText(safe)]];
    } else {
        [geometry addObject:[NSString stringWithFormat:@"host %@ bounds %@, not in a window", NSStringFromClass([host class]), RectText(b)]];
    }
    in.safe = (PortalRect){safe.origin.x, safe.origin.y, safe.size.width, safe.size.height};

    NSMutableArray<NSString *> *clockLines = [NSMutableArray array];
    NSMutableArray<NSString *> *anchorClasses = [NSMutableArray array];
    __block double anchor = -1;
    void (^considerAnchor)(UIView *, NSString *) = ^(UIView *v, NSString *label) {
        if (!v) return;
        if (!PortalViewIsShown(v)) {
            [clockLines addObject:[NSString stringWithFormat:@"%@ %@: hidden or transparent, not used", label, NSStringFromClass([v class])]];
            return;
        }
        CGRect r = [PortalHost visibleRectOfView:v inHost:host];
        if (CGRectIsNull(r)) {
            [clockLines addObject:[NSString stringWithFormat:@"%@ %@: not on screen, not used", label, NSStringFromClass([v class])]];
            return;
        }
        PortalRect pr = {r.origin.x, r.origin.y, r.size.width, r.size.height};
        if (portal_obstacle_is_container(&pr, &in.bounds)) {
            [clockLines addObject:[NSString stringWithFormat:@"%@ %@ %@: page-sized, not used as the clock", label, NSStringFromClass([v class]), RectText(r)]];
            return;
        }
        if (CGRectGetMinY(r) > CGRectGetMidY(b)) {
            [clockLines addObject:[NSString stringWithFormat:@"%@ %@ %@: in the lower half, not used", label, NSStringFromClass([v class]), RectText(r)]];
            return;
        }
        double bottom = CGRectGetMaxY(r);
        BOOL used = bottom > anchor && bottom < CGRectGetMaxY(b);
        if (used) anchor = bottom;
        if (clockLines.count < 12)
            [clockLines addObject:[NSString stringWithFormat:@"%@ %@ %@%@", label, NSStringFromClass([v class]), RectText(r), used ? @" (anchor)" : @""]];
        if (used && ![anchorClasses containsObject:NSStringFromClass([v class])]) [anchorClasses addObject:NSStringFromClass([v class])];
    };
    if ([coverSheet respondsToSelector:@selector(dateView)]) considerAnchor(ViewOf([coverSheet dateView]), @"dateView");
    if ([coverSheet respondsToSelector:@selector(complicationContainerViewController)]) {
        UIView *v = ViewOf([coverSheet complicationContainerViewController]);
        // The container can span the page; only its visible content matters.
        UIView *content = nil;
        for (UIView *sub in v.subviews)
            if (PortalViewIsShown(sub)) content = content ? v : sub;
        considerAnchor(content ?: v, @"widgets");
    }

    NSArray *anchorTokens = @[ @"DateView", @"ProminentDisplay", @"ProminentTime", @"ComplicationContainer" ];
    NSArray *obstacleTokens = @[
        @"NotificationListCell", @"NotificationShortLook", @"AdjunctItemView", @"MediaControls", @"PlatterView",
        @"QuickActionsButton", @"QuickActionsView", @"ActivityItem", @"CallToActionLabel", @"PageControl",
        @"TeachableMoments"
    ];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *ignoredCounts = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *ignored = [NSMutableArray array];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    __block NSUInteger dropped = 0;
    void (^ignore)(NSString *, CGRect, NSString *) = ^(NSString *name, CGRect r, NSString *reason) {
        ignoredCounts[reason] = @(ignoredCounts[reason].integerValue + 1);
        if (ignored.count < kMaxReportLines)
            [ignored addObject:[NSString stringWithFormat:@"%@ %@: %@", name, RectText(r), reason]];
    };
    void (^addObstacle)(UIView *, CGRect, NSString *) = ^(UIView *v, CGRect r, NSString *container) {
        NSString *name = NSStringFromClass([v class]);
        if (in.obstacleCount >= PORTAL_MAX_OBSTACLES) {
            dropped++;
            return;
        }
        in.obstacles[in.obstacleCount++] = (PortalRect){r.origin.x, r.origin.y, r.size.width, r.size.height};
        NSString *label = container ? [NSString stringWithFormat:@"%@ in %@", name, container] : name;
        [names addObject:label];
        counts[label] = @(counts[label].integerValue + 1);
    };

    // Walk from the host's window if it has one, so siblings of the page (quick actions) count too.
    // Each entry: the view, its depth, and the matched container it is inside (nil = none).
    UIView *root = window ?: host;
    NSMutableArray<NSArray *> *stack = [NSMutableArray arrayWithObject:@[ root, @0, [NSNull null] ]];
    NSUInteger visited = 0;
    while (stack.count && visited < kMaxViewsVisited) {
        NSArray *entry = stack.lastObject;
        [stack removeLastObject];
        UIView *v = entry[0];
        NSUInteger depth = [entry[1] unsignedIntegerValue];
        id containerEntry = entry[2];
        UIView *container = containerEntry == [NSNull null] ? nil : containerEntry;
        visited++;
        if (v == exclude) continue;
        NSString *name = NSStringFromClass([v class]);
        if (v.hidden || v.alpha < 0.02) {
            // Nothing of it (or inside it) is drawn; recorded when it is a kind Portal watches for.
            if (NameHas(name, obstacleTokens)) ignore(name, [v convertRect:v.bounds toView:host], @"hidden or transparent");
            continue;
        }
        BOOL descend = YES;
        if (v != host && v != root) {
            if (container) {
                // Inside a page-sized container: its visible content is what must not be covered.
                CGRect r = [PortalHost visibleRectOfView:v inHost:host];
                if (CGRectIsNull(r)) {
                    // Nothing of it is on screen. Its subviews can still be, unless it clips them.
                    descend = !(v.clipsToBounds || v.layer.masksToBounds);
                } else {
                    PortalRect pr = {r.origin.x, r.origin.y, r.size.width, r.size.height};
                    if (portal_obstacle_is_container(&pr, &in.bounds)) {
                        // still page-sized: look further in
                    } else if (HasOwnContent(v) || NameHas(name, obstacleTokens)) {
                        addObstacle(v, r, NSStringFromClass([container class]));
                        descend = NO; // its subviews are inside it
                    } else if (v.subviews.count == 0) {
                        ignore(name, r, @"transparent, nothing drawn");
                        descend = NO;
                    }
                }
            } else if (NameHas(name, obstacleTokens)) {
                if (!PortalViewIsShown(v)) {
                    ignore(name, CGRectNull, @"hidden or transparent");
                    descend = NO;
                } else {
                    CGRect r = [PortalHost visibleRectOfView:v inHost:host];
                    if (CGRectIsNull(r)) {
                        ignore(name, [v convertRect:v.bounds toView:host], @"off screen or clipped away");
                        descend = NO;
                    } else {
                        PortalRect pr = {r.origin.x, r.origin.y, r.size.width, r.size.height};
                        if (portal_obstacle_is_container(&pr, &in.bounds)) {
                            ignore(name, r, @"page-sized container: its visible children are measured");
                            if (depth < kMaxDepth)
                                for (UIView *sub in v.subviews) [stack addObject:@[ sub, @(depth + 1), v ]];
                            descend = NO;
                        } else {
                            addObstacle(v, r, nil);
                            descend = NO; // its subviews are inside it
                        }
                    }
                }
            } else if (NameHas(name, anchorTokens)) {
                CGRect r = PortalViewIsShown(v) ? [PortalHost visibleRectOfView:v inHost:host] : CGRectNull;
                PortalRect pr = {r.origin.x, r.origin.y, r.size.width, r.size.height};
                if (!CGRectIsNull(r) && portal_obstacle_is_container(&pr, &in.bounds)) {
                    // A page-sized clock or widget container would push the anchor to the bottom: its
                    // children are considered instead.
                    if (clockLines.count < 12)
                        [clockLines addObject:[NSString stringWithFormat:@"clock %@ %@: page-sized, its children considered", name, RectText(r)]];
                } else {
                    considerAnchor(v, @"clock");
                    descend = NO;
                }
            }
        }
        if (!descend || depth >= kMaxDepth) continue;
        for (UIView *sub in v.subviews) [stack addObject:@[ sub, @(depth + 1), container ?: (id)[NSNull null] ]];
    }
    BOOL truncated = stack.count > 0;
    if (anchor > 0) {
        in.anchorKnown = 1;
        in.anchorBottom = anchor;
    }
    if (dropped) ignoredCounts[@"over the obstacle limit"] = @(dropped);

    PortalHostMeasurement *m = [[PortalHostMeasurement alloc] init];
    m.input = in;
    m.anchorSource = anchorClasses.count ? [anchorClasses componentsJoinedByString:@" + "] : @"estimated";
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *label in [counts.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [parts addObject:[NSString stringWithFormat:@"%@×%@", label, counts[label]]];
    m.obstacleSummary = parts.count ? [parts componentsJoinedByString:@", "] : @"none";
    m.obstacleNames = names;
    m.clockLines = clockLines.count ? clockLines : @[ @"no clock or widget view found" ];
    NSMutableArray *ignoredOut = [ignored mutableCopy];
    for (NSString *reason in [ignoredCounts.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [ignoredOut addObject:[NSString stringWithFormat:@"total %@: %@", reason, ignoredCounts[reason]]];
    m.ignoredLines = ignoredOut;
    [geometry addObject:[NSString stringWithFormat:@"walk: %lu views visited from %@%@", (unsigned long)visited,
                                                   NSStringFromClass([root class]), truncated ? @", CUT SHORT at the limit" : @""]];
    m.geometryLines = geometry;
    m.viewsVisited = visited;
    m.walkTruncated = truncated;
    return m;
}

@end
