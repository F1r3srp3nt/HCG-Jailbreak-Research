//
//  PortalDiagnosticsController.m
//  HCG Portal — Hakmi Capital Group
//
//  Asks SpringBoard to write its status now, waits for the answer, and shows the
//  stage-by-stage report (PortalDiagnosticsReport). Works without SSH; Copy
//  Diagnostics puts the whole report on the clipboard for sending.
//

#import "PortalDiagnosticsController.h"

#import "PortalDiagnosticsReport.h"
#import "PortalPreferences.h"
#import "PortalTheme.h"
#import "PortalVisualTestController.h"

#include <notify.h>

@implementation PortalDiagnosticsController {
    UITextView *_text;
    UILabel *_banner;
    NSDate *_askedAt;
    NSUInteger _generation;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Rendering Diagnostics";
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithRed:0.03 green:0.04 blue:0.09 alpha:1];

    UIButton *(^button)(NSString *, SEL) = ^UIButton *(NSString *title, SEL action) {
        UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
        config.title = title;
        config.baseForegroundColor = PortalTheme.cyan;
        config.baseBackgroundColor = PortalTheme.cyan;
        config.contentInsets = NSDirectionalEdgeInsetsMake(8, 10, 8, 10);
        UIButton *b = [UIButton buttonWithConfiguration:config primaryAction:nil];
        [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
        return b;
    };
    UIButton *refresh = button(@"Refresh", @selector(refresh));
    refresh.accessibilityIdentifier = @"refresh";
    UIButton *copy = button(@"Copy Diagnostics", @selector(copyDiagnostics));
    copy.accessibilityIdentifier = @"copy";
    UIButton *visual = button(@"Visual Test", @selector(openVisualTest));
    visual.accessibilityIdentifier = @"visualTest";
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[ refresh, copy, visual ]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 8;
    buttons.distribution = UIStackViewDistributionFillProportionally;

    _banner = [[UILabel alloc] init];
    _banner.numberOfLines = 0;
    _banner.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _banner.textColor = PortalTheme.textPrimary;

    _text = [[UITextView alloc] init];
    _text.editable = NO;
    _text.selectable = YES;
    _text.backgroundColor = UIColor.clearColor;
    _text.textColor = PortalTheme.textPrimary;
    _text.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _text.accessibilityIdentifier = @"report";

    for (UIView *v in @[ buttons, _banner, _text ]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:v];
    }
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [buttons.topAnchor constraintEqualToAnchor:g.topAnchor constant:10],
        [buttons.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:g.trailingAnchor constant:-12],
        [_banner.topAnchor constraintEqualToAnchor:buttons.bottomAnchor constant:8],
        [_banner.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [_banner.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12],
        [_text.topAnchor constraintEqualToAnchor:_banner.bottomAnchor constant:6],
        [_text.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:6],
        [_text.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-6],
        [_text.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refresh];
}

/// Shows what SpringBoard last reported at once, asks it to report now, and shows the answer
/// (or that there was none) after up to 2 s. "Answered" means its status timestamp moved past the request.
- (void)refresh {
    NSUInteger generation = ++_generation;
    _askedAt = [NSDate date];
    _liveAnswer = nil;
    [self render];
    _banner.text = @"Asking SpringBoard for a fresh report…";
    notify_post(PortalStatusRequestNotification.UTF8String);
    __weak PortalDiagnosticsController *weakSelf = self;
    __block int tries = 0;
    __block void (^poll)(void);
    void (^check)(void) = ^{
        PortalDiagnosticsController *strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_generation) return;
        NSDate *reported = [PortalPreferences readStatus][PortalStatusKeyTimestamp];
        BOOL answered = [reported isKindOfClass:[NSDate class]] && [reported timeIntervalSinceDate:strongSelf->_askedAt] > -0.25;
        if (answered || ++tries >= 10) {
            strongSelf->_liveAnswer = @(answered);
            [strongSelf render];
            poll = nil; // ends the poll's self-reference
        } else {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), poll);
        }
    };
    poll = check;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), check);
}

- (void)render {
    NSDictionary *status = [PortalPreferences readStatus];
    _reportText = [PortalDiagnosticsReport reportWithStatus:status liveAnswer:_liveAnswer];
    _text.text = _reportText;
    if (!_liveAnswer) {
        _banner.text = @"Asking SpringBoard for a fresh report…";
        _banner.textColor = PortalTheme.textSecondary;
    } else if (_liveAnswer.boolValue) {
        _banner.text = @"SpringBoard answered: this is the current state. Lock, unlock, pull the Cover Sheet down, then come back and tap Refresh.";
        _banner.textColor = PortalTheme.cyan;
    } else {
        _banner.text = @"SpringBoard did not answer: HCG Portal is not running in the current SpringBoard. The report below is the last one it wrote (if any).";
        _banner.textColor = PortalTheme.warning;
    }
}

- (void)copyDiagnostics {
    [UIPasteboard generalPasteboard].string = _reportText ?: @"";
    _banner.text = [NSString stringWithFormat:@"Copied %lu characters. Paste them into a message or note to send.", (unsigned long)_reportText.length];
    _banner.textColor = PortalTheme.cyan;
}

- (void)openVisualTest {
    [self.navigationController pushViewController:[[PortalVisualTestController alloc] init] animated:YES];
}

@end
