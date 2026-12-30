//
//  LWDiagnosticExporter.m
//  Boxes
//

#import "LWDiagnosticExporter.h"
#import "LWDiagnosticLog.h"
#import "LWFileTools.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXBackupManager.h"
#import "LWWQXRomPool.h"
#import "MBProgressHUD+LW.h"
#include <stdatomic.h>

static _Atomic(int) sShareInFlight = 0;
static NSString * const kDiagPackagePrefix = @"诊断包-";
static NSString * const kDiagPackageSuffix = @".zip";

static NSError *LWMakeDiagError(NSString *description) {
    return [NSError errorWithDomain:@"LWDiagnosticExporter" code:1
                       userInfo:@{NSLocalizedDescriptionKey: description}];
}

/// LWWQXRomPool poolEntries can contain NSSet (slot attribution); convert to
/// JSON-safe primitives so snapshot serialization never throws.
static id LWJSONSafe(id value) {
    if (!value) return [NSNull null];
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:[value count]];
        for (id key in value) {
            NSString *k = [key isKindOfClass:[NSString class]] ? key : [key description];
            out[k] = LWJSONSafe(value[key]);
        }
        return out;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:[value count]];
        for (id item in value) [out addObject:LWJSONSafe(item)];
        return out;
    }
    if ([value isKindOfClass:[NSSet class]]) {
        NSArray *sorted = [[value allObjects] sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
            return [[a description] compare:[b description]];
        }];
        return LWJSONSafe(sorted);
    }
    if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSNull class]]) {
        return value;
    }
    return [value description];
}

@implementation LWDiagnosticExporter

+ (NSDictionary *)snapshotDictionaryWithBackendSnapshot:(nullable NSDictionary *)backendSnapshot {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [LWFileTools documentDirectoryPath];
    NSDictionary *archives = LWWQXArchiveManager.sharedInstance.archives ?: @{};
    NSMutableArray *archiveSummaries = [NSMutableArray arrayWithCapacity:archives.count];

    for (NSString *name in archives) {
        LWWQXArchive *archive = archives[name];
        if (![archive isKindOfClass:[LWWQXArchive class]]) continue;
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        info[@"name"] = name;
        info[@"machine"] = @(archive.machine);
        info[@"directory"] = archive.directory ?: @"";
        info[@"romPoolRefs"] = archive.romPoolRefs ?: @{};
        info[@"romPool"] = archive.romPoolName ?: @"";
        NSMutableArray *files = [NSMutableArray array];
        NSArray<NSString *> *paths = @[
            archive.romPath ?: @"", archive.nandPath ?: @"", archive.nand0Path ?: @"",
            archive.dspFirmwarePath ?: @"", archive.flsPath ?: @"",
            archive.norFlashPath ?: @"", archive.statesPath ?: @"",
            archive.autoStatesPath ?: @"", archive.bk8Path ?: @"",
            archive.bkEPath ?: @"", archive.gamPath ?: @"",
        ];
        for (NSString *rel in paths) {
            if (!rel.length) continue;
            NSString *abs = [base stringByAppendingPathComponent:rel];
            NSDictionary *attrs = [fm attributesOfItemAtPath:abs error:nil];
            [files addObject:@{
                @"path": rel,
                @"exists": @(attrs != nil),
                @"size": @([attrs[NSFileSize] unsignedLongLongValue]),
            }];
        }
        info[@"files"] = files;
        [archiveSummaries addObject:info];
    }

    NSDictionary *appInfo = NSBundle.mainBundle.infoDictionary ?: @{};
    UIDevice *device = UIDevice.currentDevice;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    return @{
        @"exportedAt": [formatter stringFromDate:NSDate.date] ?: @"",
        @"app": appInfo[@"CFBundleShortVersionString"] ?: @"",
        @"build": appInfo[@"CFBundleVersion"] ?: @"",
        @"ios": device.systemVersion ?: @"",
        @"device": device.model ?: @"",
        @"archives": archiveSummaries,
        @"romPool": [LWWQXRomPool poolEntries] ?: @[],
        @"backend": backendSnapshot ?: @{},
    };
}

+ (nullable NSURL *)exportDiagnosticPackageWithError:(NSError **)error {
    return [self exportDiagnosticPackageWithBackendSnapshot:nil error:error];
}

+ (nullable NSURL *)exportDiagnosticPackageWithBackendSnapshot:(nullable NSDictionary *)backendSnapshot
                                                         error:(NSError **)error {
    // Build the snapshot on the caller's (main) thread: archives and ROM pool
    // dictionaries are mutable without a lock, so only the file/zip work below
    // is safe to move off-main.
    return [self exportDiagnosticPackageWithSnapshot:
            [self snapshotDictionaryWithBackendSnapshot:backendSnapshot] error:error];
}

+ (nullable NSURL *)exportDiagnosticPackageWithSnapshot:(NSDictionary *)snapshot
                                                   error:(NSError **)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"bx_diag_%@", [NSUUID UUID].UUIDString]];
    NSURL *stagingURL = [NSURL fileURLWithPath:staging];
    NSError *localError = nil;
    if (![fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:&localError]) {
        if (error) *error = localError ?: LWMakeDiagError(@"无法创建临时诊断目录");
        return nil;
    }

    // Flush and copy under the log's serial queue so a concurrent rotation
    // cannot move/delete boxes_diag.log or boxes_diag.prev.log mid-copy.
    if (![[LWDiagnosticLog sharedLog] copyLogFilesToDirectory:staging error:&localError]) {
        [fm removeItemAtPath:staging error:nil];
        if (error) *error = localError ?: LWMakeDiagError(@"日志文件拷贝失败");
        return nil;
    }

    NSString *configPath = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:@"config.json"];
    NSString *configDest = [staging stringByAppendingPathComponent:@"config.json"];
    if ([fm fileExistsAtPath:configPath]) {
        if (![fm copyItemAtPath:configPath toPath:configDest error:&localError]) {
            [fm removeItemAtPath:staging error:nil];
            if (error) *error = localError;
            return nil;
        }
    } else {
        // LWWQXBackupManager's extractZipAtURL requires config.json; include an
        // explicit empty object so the diagnostic zip is always extractable.
        if (![[@"{}" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:configDest
                                                                options:NSDataWritingAtomic
                                                                  error:&localError]) {
            [fm removeItemAtPath:staging error:nil];
            if (error) *error = localError;
            return nil;
        }
    }

    NSDictionary *jsonSafeSnapshot = LWJSONSafe(snapshot);
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:jsonSafeSnapshot
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:&localError];
    if (!jsonData) {
        [fm removeItemAtPath:staging error:nil];
        if (error) *error = localError ?: LWMakeDiagError(@"诊断快照序列化失败");
        return nil;
    }
    NSString *snapshotPath = [staging stringByAppendingPathComponent:@"diagnostic_snapshot.json"];
    if (![jsonData writeToFile:snapshotPath options:NSDataWritingAtomic error:&localError]) {
        [fm removeItemAtPath:staging error:nil];
        if (error) *error = localError;
        return nil;
    }

    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    NSString *suffix = [[[NSUUID UUID].UUIDString substringToIndex:4] lowercaseString];
    NSString *zipName = [NSString stringWithFormat:@"%@%@-%@%@",
                         kDiagPackagePrefix, [formatter stringFromDate:NSDate.date],
                         suffix, kDiagPackageSuffix];
    NSString *diagDir = [[LWDiagnosticLog sharedLog] directoryPath];
    NSURL *zipURL = [NSURL fileURLWithPath:[diagDir stringByAppendingPathComponent:zipName]];

    BOOL ok = [LWWQXBackupManager createZipAtURL:zipURL fromDirectory:stagingURL error:&localError];
    [fm removeItemAtPath:staging error:nil];
    if (!ok) {
        if (error) *error = localError ?: LWMakeDiagError(@"诊断包压缩失败");
        return nil;
    }
    [self pruneOldDiagnosticPackagesKeepingCurrent:zipURL];
    return zipURL;
}

/// Keep only the newest diagnostic zip (the one just exported). Runs only after
/// a successful export so a failure never deletes the customer's existing package;
/// never touches boxes_diag*.log or any other file in the diagnostics directory.
+ (void)pruneOldDiagnosticPackagesKeepingCurrent:(NSURL *)currentURL {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *diagDir = currentURL.path.stringByDeletingLastPathComponent;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:diagDir error:nil];
    NSString *keepPath = currentURL.path.stringByStandardizingPath;
    for (NSString *name in names) {
        if (![name hasPrefix:kDiagPackagePrefix] || ![name hasSuffix:kDiagPackageSuffix]) continue;
        NSString *path = [[diagDir stringByAppendingPathComponent:name] stringByStandardizingPath];
        if ([path isEqualToString:keepPath]) continue;
        [fm removeItemAtPath:path error:nil];
    }
}

+ (void)shareDiagnosticPackageFromViewController:(UIViewController *)viewController
                                      sourceView:(nullable UIView *)sourceView {
    [self shareDiagnosticPackageFromViewController:viewController
                                        sourceView:sourceView
                                   backendSnapshot:nil];
}

+ (void)shareDiagnosticPackageFromViewController:(UIViewController *)viewController
                                      sourceView:(nullable UIView *)sourceView
                                 backendSnapshot:(nullable NSDictionary *)backendSnapshot {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self shareDiagnosticPackageFromViewController:viewController
                                                sourceView:sourceView
                                           backendSnapshot:backendSnapshot];
        });
        return;
    }
    // Guard against double-taps while the zip is being built (including rapid
    // taps on the "导出诊断日志" alert action before it finishes dismissing).
    if (atomic_exchange(&sShareInFlight, 1) != 0) return;
    UIViewController *vc = viewController;
    if (!vc || !vc.view.window) {
        atomic_store(&sShareInFlight, 0);
        return;
    }
    UIView *anchor = sourceView ?: vc.view;
    // Host the HUD on the window so it stays visible when triggered from a
    // UIAlertController action (whose presentation layer sits above vc.view).
    UIView *hudHost = vc.view.window;
    __weak UIView *weakHUDHost = hudHost;
    __weak typeof(vc) weakVC = vc;
    __weak UIView *weakAnchor = anchor;
    BOOL scheduled = NO;
    @try {
        [MBProgressHUD lw_showLoading:@"正在生成诊断包" toView:hudHost];
        vc.view.userInteractionEnabled = NO;
        // Snapshot must be built on the main thread: archives and ROM pool
        // dictionaries are mutable without a lock.
        NSDictionary *snapshot = [self snapshotDictionaryWithBackendSnapshot:backendSnapshot];

        // Only file copying and zip compression run off-main so the HUD can
        // render before the synchronous zip builder blocks a runloop.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            NSURL *url = [self exportDiagnosticPackageWithSnapshot:snapshot error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                UIView *host = weakHUDHost;
                if (host) [MBProgressHUD lw_closeLoadingView:host];
                // Weak references: the page may be dismissed between the alert action and
                // presentation. Wait for the HUD / alert's ~0.25s dismissal animation to finish
                // before checking presentedViewController, otherwise a still-dismissing
                // overlay would suppress the share sheet entirely.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    UIViewController *activeVC = weakVC;
                    // Re-enable touches in the same block that releases the guard, so a
                    // tap is never silently dropped while sShareInFlight is still set.
                    if (activeVC) activeVC.view.userInteractionEnabled = YES;
                    if (!activeVC || !activeVC.view.window) {
                        atomic_store(&sShareInFlight, 0);
                        return;
                    }
                    NSString *failureMessage = error.localizedDescription ?: @"请稍后重试";
                    if (activeVC.presentedViewController) {
                        // Wait one more beat and keep the guard held so a new export
                        // cannot race with the delayed result presentation.
                        __weak typeof(activeVC) weakActive = activeVC;
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{
                            UIViewController *retryVC = weakActive;
                            if (retryVC && retryVC.view.window && !retryVC.presentedViewController) {
                                [self presentDiagnosticResultFromViewController:retryVC
                                                                            url:url
                                                                failureMessage:failureMessage
                                                                     sourceView:weakAnchor];
                            }
                            if (retryVC) retryVC.view.userInteractionEnabled = YES;
                            atomic_store(&sShareInFlight, 0);
                        });
                        return;
                    }
                    atomic_store(&sShareInFlight, 0);
                    [self presentDiagnosticResultFromViewController:activeVC
                                                                url:url
                                                    failureMessage:failureMessage
                                                         sourceView:weakAnchor];
                });
            });
        });
        scheduled = YES;
    } @finally {
        if (!scheduled) {
            [MBProgressHUD lw_closeLoadingView:hudHost];
            vc.view.userInteractionEnabled = YES;
            atomic_store(&sShareInFlight, 0);
        }
    }
}

+ (void)presentDiagnosticResultFromViewController:(UIViewController *)viewController
                                              url:(nullable NSURL *)url
                                  failureMessage:(NSString *)failureMessage
                                       sourceView:(nullable UIView *)sourceView {
    if (!url) {
        [self presentExportFailureFromViewController:viewController message:failureMessage];
        return;
    }
    NSDictionary *zipAttrs = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
    LWDiagLog(@"DIAG_EXPORT", @"file=%@ bytes=%llu", url.lastPathComponent,
              [zipAttrs[NSFileSize] unsignedLongLongValue]);
    UIActivityViewController *activity = [[UIActivityViewController alloc]
        initWithActivityItems:@[url] applicationActivities:nil];
    UIView *source = sourceView ?: viewController.view;
    if (activity.popoverPresentationController) {
        activity.popoverPresentationController.sourceView = source;
        activity.popoverPresentationController.sourceRect = source.bounds;
    }
    [viewController presentViewController:activity animated:YES completion:nil];
}

+ (void)presentExportFailureFromViewController:(UIViewController *)viewController message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"导出诊断包失败"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [viewController presentViewController:alert animated:YES completion:nil];
}

@end
