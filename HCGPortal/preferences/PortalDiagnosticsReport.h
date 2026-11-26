//
//  PortalDiagnosticsReport.h
//  HCG Portal — Hakmi Capital Group
//
//  The text shown by Settings › HCG Portal › Rendering Diagnostics and copied by
//  Copy Diagnostics (0.1.0~beta5). It combines what THIS Settings process can see
//  (installed package, kill switch file, preferences, device) with what SpringBoard
//  last reported (status written by the tweak). A stage is marked ✓ only when the
//  evidence for it was reported; missing evidence is "–", never success.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface PortalDiagnosticsReport : NSObject

/// `liveAnswer`: YES if SpringBoard rewrote its status after this Settings page asked
/// (so the report is current and Portal is running in the current SpringBoard), NO if it
/// did not answer in time, nil if not asked yet.
+ (NSString *)reportWithStatus:(NSDictionary<NSString *, id> *)status liveAnswer:(nullable NSNumber *)liveAnswer;

/// The stage-by-stage verdict lines only (the top of the report).
+ (NSArray<NSString *> *)verdictWithStatus:(NSDictionary<NSString *, id> *)status liveAnswer:(nullable NSNumber *)liveAnswer;

/// Version of the installed package as dpkg records it, or nil.
+ (nullable NSString *)installedVersionOfPackage:(NSString *)package;

/// Results of the in-Settings visual test from this Settings session (set by the visual test page).
+ (void)setVisualTestResults:(nullable NSArray<NSString *> *)lines;

@end

NS_ASSUME_NONNULL_END
