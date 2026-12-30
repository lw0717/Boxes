//
//  LWDiagnosticExporter.h
//  Boxes
//
//  Builds a small diagnostic zip (logs + config + metadata, never ROM dumps)
//  that customers can send directly from the Files app or share sheet.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LWDiagnosticExporter : NSObject

/// Export `<Documents>/diagnostics/诊断包-yyyyMMdd-HHmmss-SSS-xxxx.zip`.
/// The archive contains boxes_diag.log, boxes_diag.prev.log, config.json and
/// diagnostic_snapshot.json only. Only the most recent diagnostic package is
/// kept on disk; older 诊断包-*.zip files are removed after a successful export.
+ (nullable NSURL *)exportDiagnosticPackageWithError:(NSError **)error;
/// Export including the currently running backend's `diagnosticSnapshot`.
+ (nullable NSURL *)exportDiagnosticPackageWithBackendSnapshot:(nullable NSDictionary *)backendSnapshot
                                                         error:(NSError **)error;

/// Snapshot dictionary embedded in the diagnostic zip (also used by tests).
+ (NSDictionary *)snapshotDictionaryWithBackendSnapshot:(nullable NSDictionary *)backendSnapshot;

/// Share the exported zip from `viewController` (iPad popover anchored to
/// `sourceView`). Shows a HUD-free alert on failure.
+ (void)shareDiagnosticPackageFromViewController:(UIViewController *)viewController
                                      sourceView:(nullable UIView *)sourceView;
+ (void)shareDiagnosticPackageFromViewController:(UIViewController *)viewController
                                      sourceView:(nullable UIView *)sourceView
                                 backendSnapshot:(nullable NSDictionary *)backendSnapshot;

@end

NS_ASSUME_NONNULL_END
