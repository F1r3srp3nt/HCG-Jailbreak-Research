//
//  PortalVisualTestController.m
//  HCG Portal — Hakmi Capital Group
//

#import "PortalVisualTestController.h"

#import "PortalCompanions.h"
#import "PortalCore.h"
#import "PortalDiagnosticsReport.h"
#import "PortalOverlayView.h"
#import "PortalPreferences.h"
#import "PortalTheme.h"
#import "PortalView.h"

@interface PortalVisualTestController () <PortalOverlayDelegate>
@end

@implementation PortalVisualTestController {
    UIView *_stage;
    UILabel *_checksLabel;
    UIImageView *_artwork;
    NSTimer *_timer;
    BOOL _laidOut;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Visual Test";
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithRed:0.03 green:0.04 blue:0.10 alpha:1];

    UILabel *intro = [[UILabel alloc] init];
    intro.numberOfLines = 0;
    intro.font = [UIFont systemFontOfSize:13];
    intro.textColor = PortalTheme.textSecondary;
    intro.text = @"The real HCG Portal renderer, running inside Settings (not on the Lock Screen). Tap the portal to open "
                 @"its menu, tap a destination, tap outside to close. Nothing is opened from this test.";

    _stage = [[UIView alloc] init];
    _stage.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.15 alpha:1];
    _stage.layer.cornerRadius = 16;
    _stage.clipsToBounds = YES;
    _stage.accessibilityIdentifier = @"stage";

    _artwork = [[UIImageView alloc] init];
    _artwork.image = [UIImage imageNamed:@"icon" inBundle:[NSBundle bundleForClass:[self class]] compatibleWithTraitCollection:nil];
    _artwork.contentMode = UIViewContentModeScaleAspectFit;
    _artwork.layer.cornerRadius = 8;
    _artwork.clipsToBounds = YES;

    _checksLabel = [[UILabel alloc] init];
    _checksLabel.numberOfLines = 0;
    _checksLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    _checksLabel.textColor = PortalTheme.textPrimary;
    _checksLabel.accessibilityIdentifier = @"checks";

    for (UIView *v in @[ intro, _stage, _artwork, _checksLabel ]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:v];
    }
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [intro.topAnchor constraintEqualToAnchor:g.topAnchor constant:8],
        [intro.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:14],
        [intro.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-14],
        [_stage.topAnchor constraintEqualToAnchor:intro.bottomAnchor constant:10],
        [_stage.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [_stage.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12],
        [_stage.heightAnchor constraintEqualToAnchor:g.heightAnchor multiplier:0.52],
        [_artwork.topAnchor constraintEqualToAnchor:_stage.bottomAnchor constant:10],
        [_artwork.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:14],
        [_artwork.widthAnchor constraintEqualToConstant:36],
        [_artwork.heightAnchor constraintEqualToConstant:36],
        [_checksLabel.topAnchor constraintEqualToAnchor:_stage.bottomAnchor constant:10],
        [_checksLabel.leadingAnchor constraintEqualToAnchor:_artwork.trailingAnchor constant:10],
        [_checksLabel.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12],
    ]];

    _overlay = [[PortalOverlayView alloc] initWithFrame:CGRectZero];
    _overlay.delegate = self;
    _overlay.accessibilityIdentifier = @"visualTestOverlay";
    [_stage addSubview:_overlay];
    NSMutableArray *items = [NSMutableArray array];
    NSArray *symbols = @[ @"circle.hexagongrid.fill", @"photo.on.rectangle.angled", @"dot.radiowaves.left.and.right", @"square.grid.2x2.fill" ];
    for (int d = PORTAL_DEST_NEXUS; d <= PORTAL_DEST_APPS; d++)
        [items addObject:[PortalMenuItem itemWithTitle:[PortalCompanions titleForDestination:d] symbol:symbols[d] destination:d item:-1]];
    [_overlay setMainItems:items];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = _stage.bounds;
    if (b.size.width < 10 || b.size.height < 10) return;
    _overlay.frame = b;
    if (_laidOut && !_overlay.expanded) return; // keep the menu where it is while open
    PortalSettings *settings = [PortalPreferences loadSettings];
    PortalAppearance appearance = settings.appearance;
    PortalRenderPlan plan = portal_render_plan(&appearance, UIAccessibilityIsReduceMotionEnabled(),
                                               [NSProcessInfo processInfo].lowPowerModeEnabled, settings.lowPowerPolicy, 0);
    _overlay.animationsAllowed = plan.animate;
    _overlay.palette = appearance.palette;
    [_overlay.portalView applyAppearance:appearance plan:plan];
    double d = MIN(PORTAL_SIZE_DEFAULT, MIN(b.size.width, b.size.height) * 0.42);
    PortalLayout layout = {PORTAL_LAYOUT_FULL, b.size.width / 2, b.size.height * 0.5, d, MAX(22, d / 2), 0, b.size.height};
    PortalRect safe = {0, 0, b.size.width, b.size.height};
    [_overlay applyLayout:layout safe:safe animated:NO];
    _overlay.portalView.paused = NO;
    _laidOut = YES;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    __weak PortalVisualTestController *weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                             repeats:YES
                                               block:^(NSTimer *t) {
                                                   [weakSelf refreshChecks];
                                               }];
    [self refreshChecks];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
    _overlay.portalView.paused = YES;
    [PortalDiagnosticsReport setVisualTestResults:self.checks];
}

static NSString *Mark(BOOL ok) {
    return ok ? @"✓" : @"–";
}

- (void)refreshChecks {
    PortalView *pv = _overlay.portalView;
    NSUInteger layers = pv.layer.sublayers.count;
    for (CALayer *l in pv.layer.sublayers) layers += l.sublayers.count;
    CGRect orb = _overlay.orbFrame;
    BOOL inside = !CGRectIsEmpty(orb) && CGRectContainsRect(CGRectInset(_overlay.bounds, -1, -1), orb);
    NSDictionary *t = PortalOverlayTouchDiagnostics();
    NSMutableArray *c = [NSMutableArray array];
    [c addObject:[NSString stringWithFormat:@"%@ Renderer: PortalView with %lu layers", Mark(pv != nil && layers > 0), (unsigned long)layers]];
    [c addObject:[NSString stringWithFormat:@"%@ Artwork: icon %@", Mark(_artwork.image != nil), _artwork.image ? @"loaded" : @"missing"]];
    [c addObject:[NSString stringWithFormat:@"%@ Layout: orb (%.0f, %.0f, %.0f x %.0f) inside the stage", Mark(inside), orb.origin.x,
                                            orb.origin.y, orb.size.width, orb.size.height]];
    NSInteger anims = pv.runningAnimationCount;
    [c addObject:[NSString stringWithFormat:@"%@ Animation: %ld running%@", Mark(anims > 0 || !_overlay.animationsAllowed), (long)anims,
                                            _overlay.animationsAllowed ? @"" : @" (static: Reduce Motion or Low Power)"]];
    [c addObject:[NSString stringWithFormat:@"%@ Orb tapped: %ld", Mark(_orbActivations > 0), (long)_orbActivations]];
    [c addObject:[NSString stringWithFormat:@"%@ Menu opened: %ld, closed: %ld", Mark(_menuOpens > 0 && _menuCloses > 0),
                                            (long)_menuOpens, (long)_menuCloses]];
    [c addObject:[NSString stringWithFormat:@"%@ Destination tapped: %ld", Mark(_itemTaps > 0), (long)_itemTaps]];
    [c addObject:[NSString stringWithFormat:@"· Touches here: %@ down, %@ taps, %@ cancelled (last by %@)", t[@"down"], t[@"taps"],
                                            t[@"cancelled"], t[@"lastCanceller"]]];
    _checks = c;
    _checksLabel.text = [c componentsJoinedByString:@"\n"];
    [PortalDiagnosticsReport setVisualTestResults:c];
}

#pragma mark PortalOverlayDelegate

- (void)portalOverlayWillExpand:(PortalOverlayView *)overlay {
    _orbActivations++;
}

- (void)portalOverlayDidExpand:(PortalOverlayView *)overlay {
    _menuOpens++;
    [self refreshChecks];
}

- (void)portalOverlayDidCollapse:(PortalOverlayView *)overlay {
    _menuCloses++;
    [self refreshChecks];
}

- (void)portalOverlay:(PortalOverlayView *)overlay didSelectItem:(PortalMenuItem *)item {
    _itemTaps++;
    [overlay showMessage:[NSString stringWithFormat:@"Test: %@ responds. Nothing is opened from the visual test.", item.title]];
    [self refreshChecks];
}

@end
