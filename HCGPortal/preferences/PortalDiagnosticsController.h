//
//  PortalDiagnosticsController.h
//  HCG Portal — Settings › HCG Portal › Rendering Diagnostics (0.1.0~beta5).
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface PortalDiagnosticsController : UIViewController
/// The full text currently shown (what Copy Diagnostics copies).
@property (nonatomic, readonly, copy) NSString *reportText;
/// YES once SpringBoard answered this page's status request, NO if it did not, nil while waiting.
@property (nonatomic, readonly, nullable) NSNumber *liveAnswer;
- (void)refresh;
- (void)copyDiagnostics;
@end

NS_ASSUME_NONNULL_END
