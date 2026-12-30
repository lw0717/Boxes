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
    [[LWDiagnosticLog sharedLog] flush];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"bx_diag_%@", [NSUUID UUID].UUIDString]];
    NSURL *stagingURL = [NSURL fileURLWithPath:staging];
    NSError *localError = nil;
    if (![fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:&localError]) {
        if (error) *error = localError ?: LWMakeDiagError(@"无法创建临时诊断目录");
        return nil;
    }

    NSArray<NSString *> *logs = [[LWDiagnosticLog sharedLog] logFilePaths];
    for (NSString *logPath in logs) {
        NSString *dest = [staging stringByAppendingPathComponent:logPath.lastPathComponent];
        if (![fm copyItemAtPath:logPath toPath:dest error:&localError]) {
            [fm removeItemAtPath:staging error:nil];
            if (error) *error = localError;
            return nil;
        }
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

    NSDictionary *snapshot = LWJSONSafe([self snapshotDictionaryWithBackendSnapshot:backendSnapshot]);
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:snapshot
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
    NSString *zipName = [NSString stringWithFormat:@"诊断包-%@-%@.zip",
                         [formatter stringFromDate:NSDate.date], suffix];
    NSString *diagDir = [[LWDiagnosticLog sharedLog] directoryPath];
    NSURL *zipURL = [NSURL fileURLWithPath:[diagDir stringByAppendingPathComponent:zipName]];

    BOOL ok = [LWWQXBackupManager createZipAtURL:zipURL fromDirectory:stagingURL error:&localError];
    [fm removeItemAtPath:staging error:nil];
    if (!ok) {
        if (error) *error = localError ?: LWMakeDiagError(@"诊断包压缩失败");
        return nil;
    }
    return zipURL;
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
    NSError *error = nil;
    NSURL *url = [self exportDiagnosticPackageWithBackendSnapshot:backendSnapshot error:&error];
    // Weak references: the page may be dismissed between the alert action and
    // presentation. Wait for the alert's ~0.25s dismissal animation to finish
    // before checking presentedViewController, otherwise a still-dismissing
    // alert would suppress the share sheet entirely.
    __weak typeof(viewController) weakVC = viewController;
    __weak UIView *weakSourceView = sourceView;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *vc = weakVC;
        if (!vc || !vc.view.window || vc.presentedViewController) return;
        if (!url) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"导出诊断包失败"
                                                                           message:error.localizedDescription ?: @"请稍后重试"
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [vc presentViewController:alert animated:YES completion:nil];
            return;
        }
        NSDictionary *zipAttrs = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
        LWDiagLog(@"DIAG_EXPORT", @"file=%@ bytes=%llu", url.lastPathComponent,
                  [zipAttrs[NSFileSize] unsignedLongLongValue]);
        UIActivityViewController *activity = [[UIActivityViewController alloc]
            initWithActivityItems:@[url] applicationActivities:nil];
        UIView *anchor = weakSourceView ?: vc.view;
        activity.popoverPresentationController.sourceView = anchor;
        activity.popoverPresentationController.sourceRect = anchor.bounds;
        [vc presentViewController:activity animated:YES completion:nil];
    });
}

@end
