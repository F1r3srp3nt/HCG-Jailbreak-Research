//
//  PortalDiagnosticsReport.m
//  HCG Portal — Hakmi Capital Group
//

#import "PortalDiagnosticsReport.h"

#import <UIKit/UIKit.h>
#include <sys/sysctl.h>

#import "PortalCompanions.h"
#import "PortalPreferences.h"

static NSArray<NSString *> *gVisualTest;

static NSString *Str(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
    if ([value isKindOfClass:[NSDate class]]) {
        return [NSDateFormatter localizedStringFromDate:value dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle];
    }
    return @"";
}

static BOOL Has(NSString *s, NSString *token) {
    return s.length && [s rangeOfString:token].location != NSNotFound;
}

@implementation PortalDiagnosticsReport

+ (void)setVisualTestResults:(NSArray<NSString *> *)lines {
    gVisualTest = [lines copy];
}

+ (NSString *)installedVersionOfPackage:(NSString *)package {
    NSString *path = [[PortalCompanions jailbreakRoot] stringByAppendingString:@"/var/lib/dpkg/status"];
    NSString *db = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!db) return nil;
    for (NSString *stanza in [db componentsSeparatedByString:@"\n\n"]) {
        NSString *version = nil, *state = nil;
        BOOL match = NO;
        for (NSString *line in [stanza componentsSeparatedByString:@"\n"]) {
            if ([line isEqualToString:[@"Package: " stringByAppendingString:package]]) match = YES;
            else if ([line hasPrefix:@"Version: "]) version = [line substringFromIndex:9];
            else if ([line hasPrefix:@"Status: "]) state = [line substringFromIndex:8];
        }
        if (match) return state.length ? [NSString stringWithFormat:@"%@ (%@)", version ?: @"?", state] : version;
    }
    return nil;
}

static NSString *DeviceModel(void) {
    char buf[64] = {0};
    size_t len = sizeof buf - 1;
    if (sysctlbyname("hw.machine", buf, &len, NULL, 0) != 0) return @"unknown";
    return [NSString stringWithUTF8String:buf];
}

+ (NSArray<NSString *> *)verdictWithStatus:(NSDictionary<NSString *, id> *)status liveAnswer:(NSNumber *)liveAnswer {
    NSDictionary *render = [status[PortalStatusKeyRender] isKindOfClass:[NSDictionary class]] ? status[PortalStatusKeyRender] : @{};
    NSString *installed = [self installedVersionOfPackage:@"com.hakmicapitalgroup.portal"];
    NSString *tweak = Str(status[PortalStatusKeyTweakVersion]);
    NSString *state = Str(status[PortalStatusKeyState]);
    NSString *hooks = Str(status[PortalStatusKeyHooks]);
    NSString *access = Str(status[PortalStatusKeyAccess]);
    NSString *visibility = Str(status[PortalStatusKeyVisibility]);
    NSString *touch = Str(status[PortalStatusKeyTouch]);
    BOOL kill = [[NSFileManager defaultManager] fileExistsAtPath:PortalKillSwitchPath];
    PortalSettings *settings = [PortalPreferences loadSettings];
    NSMutableArray *v = [NSMutableArray array];
    void (^row)(NSString *, NSString *, NSString *) = ^(NSString *mark, NSString *stage, NSString *evidence) {
        [v addObject:[NSString stringWithFormat:@"%@ %@: %@", mark, stage, evidence.length ? evidence : @"no evidence reported"]];
    };
    row(installed ? @"✓" : @"–", @"1 Package installed", installed ?: @"not found in dpkg's database");
    row(@"·", @"2 Settings bundle", [NSString stringWithFormat:@"%s (build %s)", PORTAL_VERSION, PORTAL_BUILD_ID]);
    NSString *live = !liveAnswer ? @"not asked yet"
                     : liveAnswer.boolValue ? @"SpringBoard answered just now: Portal is running in the current SpringBoard"
                                            : @"SpringBoard did NOT answer: Portal is not running in the current SpringBoard (not injected, or the injector is off), or SpringBoard is busy";
    row(liveAnswer.boolValue ? @"✓" : (liveAnswer ? @"✗" : @"–"), @"3 Loaded in SpringBoard", live);
    BOOL versionMatch = tweak.length && [tweak isEqualToString:@PORTAL_VERSION];
    row(versionMatch ? @"✓" : (tweak.length ? @"✗" : @"–"), @"4 Loaded tweak version",
        tweak.length ? (versionMatch ? tweak : [NSString stringWithFormat:@"%@ is running but %s is installed: respring", tweak, PORTAL_VERSION]) : @"");
    row(kill ? @"✗" : @"✓", @"5 Kill switch", kill ? [NSString stringWithFormat:@"ON (%@ exists): Portal does nothing", PortalKillSwitchPath] : @"off");
    row(settings.enabled ? @"✓" : @"✗", @"6 Enable HCG Portal",
        settings.enabled ? (settings.diagnosticOrb ? @"on (Cover Sheet test orb)"
                            : settings.compactOrb ? @"on (full portal, Compact Orb)" : @"on (full portal)")
                         : @"off");
    row([state isEqualToString:PortalEngineStateActive] ? @"✓" : (state.length ? @"✗" : @"–"), @"7 Engine",
        [NSString stringWithFormat:@"%@ %@", state, Str(status[PortalStatusKeyDetail])]);
    row(Has(hooks, @"viewWillAppear") ? @"✓" : (Has(hooks, @"none") ? @"✗" : @"–"), @"8 Hooks",
        [NSString stringWithFormat:@"%@ [%@] calls: %@", hooks, Str(render[@"hookRoute"]), Str(render[@"hookCalls"])]);
    row([access hasPrefix:@"unlocked"] ? @"✓" : (access.length ? @"✗" : @"–"), @"9 iPhone lock state",
        [NSString stringWithFormat:@"%@ [%@]", access, Str(render[@"dataProtection"])]);
    NSString *cover = Str(render[@"coverSheet"]);
    row(Has(cover, @"-> visible") ? @"✓" : (cover.length ? @"✗" : @"–"), @"10 Cover Sheet", cover);
    NSString *overlays = Str(render[@"overlays"]);
    row(Has(overlays, @"attached YES") ? @"✓" : (overlays.length ? @"✗" : @"–"), @"11 Host and attachment",
        [NSString stringWithFormat:@"%@; %@; %@", Str(render[@"host"]), Str(render[@"window"]), overlays]);
    // 0.1.0~beta6: where the placement solver put the full portal (or why nowhere), from the last attempt.
    NSArray *attemptLines = [status[PortalStatusKeyAttempt] isKindOfClass:[NSArray class]] ? status[PortalStatusKeyAttempt] : @[];
    NSString *solver = @"", *testOrb = @"";
    for (id line in attemptLines) {
        NSString *text = Str(line);
        if ([text hasPrefix:@"solver: "]) solver = [text substringFromIndex:8];
        if ([text hasPrefix:@"selected: test orb"]) testOrb = text;
    }
    row(solver.length ? (Has(solver, @"NO SAFE POSITION") ? @"✗" : @"✓") : @"–", @"11b Placement (full portal)",
        solver.length ? [NSString stringWithFormat:@"%@%@", solver, testOrb.length ? @" (test orb mode: the test orb does not use this)" : @""]
                      : @"no attempt yet");
    NSString *frames = Str(render[@"frames"]);
    NSString *vis = Str(render[@"visibility"]);
    BOOL drawn = Has(frames, @"on screen YES") && Has(vis, @"overlay shown") && Has(vis, @"no ancestor");
    row(drawn ? @"✓" : (frames.length ? @"✗" : @"–"), @"12 Frame, visibility, z-order", [NSString stringWithFormat:@"%@; %@", frames, vis]);
    NSString *hit = Str(render[@"hitTest"]);
    row(Has(hit, @"reaches PORTAL") ? @"✓" : (hit.length ? @"✗" : @"–"), @"13 Touch path", hit);
    row(Has(touch, @" taps") && !Has(touch, @"0 taps") ? @"✓" : @"–", @"14 Touches received", touch);
    row(@"·", @"15 Animation", Str(render[@"animation"]));
    row([visibility isEqualToString:@"visible"] ? @"✓" : @"✗", @"16 Shown now",
        [NSString stringWithFormat:@"%@ — %@", visibility.length ? visibility : @"unknown", Str(render[@"refusal"])]);
    row(@"·", @"17 Last rendering attempt", Str(render[@"lastAttempt"]));
    row(@"·", @"18 Last successful presentation", Str(render[@"lastPresented"]));
    return v;
}

+ (NSString *)reportWithStatus:(NSDictionary<NSString *, id> *)status liveAnswer:(NSNumber *)liveAnswer {
    NSMutableString *r = [NSMutableString string];
    NSProcessInfo *pi = [NSProcessInfo processInfo];
    [r appendFormat:@"HCG Portal rendering diagnostics — %@\n", Str([NSDate date])];
    [r appendFormat:@"Device %@, iOS %@ (%@)\n", DeviceModel(), [UIDevice currentDevice].systemVersion, pi.operatingSystemVersionString];
    NSString *jb = [PortalCompanions jailbreakRoot];
    [r appendFormat:@"Jailbreak root %@; ElleKit %@; PreferenceLoader %@\n", jb.length ? jb : @"(none)",
                    [self installedVersionOfPackage:@"ellekit"] ?: @"not found", [self installedVersionOfPackage:@"preferenceloader"] ?: @"not found"];
    [r appendFormat:@"SpringBoard's last report: %@\n\n", status[PortalStatusKeyTimestamp] ? Str(status[PortalStatusKeyTimestamp]) : @"never"];
    [r appendString:@"STAGES\n"];
    for (NSString *line in [self verdictWithStatus:status liveAnswer:liveAnswer]) [r appendFormat:@"%@\n", line];

    // 0.1.0~beta6: the geometry of the last presentation attempt, kept after the Cover Sheet closes.
    NSArray *(^lines)(NSString *) = ^NSArray *(NSString *key) {
        id v = status[key];
        return [v isKindOfClass:[NSArray class]] ? v : @[];
    };
    NSArray *attempt = lines(PortalStatusKeyAttempt), *failed = lines(PortalStatusKeyFailedAttempt);
    NSArray *previous = lines(PortalStatusKeyPreviousAttempt);
    [r appendString:@"\nLAST PRESENTATION ATTEMPT (kept after the Cover Sheet closes)\n"];
    if (!attempt.count) [r appendString:@"(none yet in this SpringBoard launch: unlock, then pull the Cover Sheet down from the top)\n"];
    for (id line in attempt) [r appendFormat:@"%@\n", Str(line)];
    if (failed.count && ![failed isEqualToArray:attempt]) {
        [r appendString:@"\nLAST FAILED ATTEMPT\n"];
        for (id line in failed) [r appendFormat:@"%@\n", Str(line)];
    }
    if (previous.count) {
        [r appendString:@"\nPREVIOUS SPRINGBOARD LAUNCH, LAST (FAILED) ATTEMPT\n"];
        for (id line in previous) [r appendFormat:@"%@\n", Str(line)];
    }

    NSDictionary *render = [status[PortalStatusKeyRender] isKindOfClass:[NSDictionary class]] ? status[PortalStatusKeyRender] : @{};
    [r appendString:@"\nSPRINGBOARD EVIDENCE\n"];
    for (NSString *key in [render.allKeys sortedArrayUsingSelector:@selector(compare:)]) [r appendFormat:@"%@: %@\n", key, Str(render[key])];
    for (NSString *key in @[ PortalStatusKeyScene, PortalStatusKeyLayout, PortalStatusKeyPlan, PortalStatusKeyLauncher,
                             PortalStatusKeyCompanions, PortalStatusKeyLastAction, PortalStatusKeyPhase,
                             PortalStatusKeyPreviousSession, PortalStatusKeyBuildID, PortalStatusKeySystemVersion ]) {
        NSString *v = Str(status[key]);
        if (v.length) [r appendFormat:@"%@: %@\n", key, v];
    }
    NSDictionary *counters = [status[PortalStatusKeyCounters] isKindOfClass:[NSDictionary class]] ? status[PortalStatusKeyCounters] : @{};
    if (counters.count) {
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *k in [counters.allKeys sortedArrayUsingSelector:@selector(compare:)]) [parts addObject:[NSString stringWithFormat:@"%@ %@", k, counters[k]]];
        [r appendFormat:@"counters: %@\n", [parts componentsJoinedByString:@", "]];
    }
    if (gVisualTest.count) {
        [r appendString:@"\nVISUAL TEST IN SETTINGS (this session)\n"];
        for (NSString *line in gVisualTest) [r appendFormat:@"%@\n", line];
    }
    NSArray *journal = [status[PortalStatusKeyJournal] isKindOfClass:[NSArray class]] ? status[PortalStatusKeyJournal] : @[];
    [r appendFormat:@"\nHISTORY (this SpringBoard launch, last %lu events)\n", (unsigned long)journal.count];
    if (!journal.count) [r appendString:@"(none reported)\n"];
    for (id line in journal) [r appendFormat:@"%@\n", Str(line)];
    return r;
}

@end
