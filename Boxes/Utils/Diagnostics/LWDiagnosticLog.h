//
//  LWDiagnosticLog.h
//  Boxes
//
//  Local, bounded, crash-safe diagnostic log shared by all three emulators.
//  Written under <Documents>/diagnostics/ so it is visible in the Files app
//  (UISupportsDocumentBrowser = YES) without extra permissions.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSUInteger const LWDiagnosticLogMaxBytes;

@interface LWDiagnosticLog : NSObject

+ (instancetype)sharedLog;

/// Append one structured line: `ISO8601 | LEVEL | TAG | message`.
+ (void)logTag:(NSString *)tag message:(NSString *)message;
+ (void)logTag:(NSString *)tag format:(NSString *)format, ... NS_FORMAT_FUNCTION(2, 3);
+ (void)logEnvironmentWithMachine:(NSString *)machine archive:(nullable NSString *)archiveName;

/// Install uncaught-exception and fatal-signal handlers that flush a short
/// line to the diagnostic file before re-raising. Safe to call repeatedly.
+ (void)installCrashHandlers;

/// Detailed diagnostics mode (default NO, persisted in NSUserDefaults).
/// When enabled, core stdout/stderr printf output is teed into the diagnostic
/// log as CORE lines and runtime/LCD probes sample at 200ms.
+ (BOOL)detailedDiagnosticsEnabled;
+ (void)setDetailedDiagnosticsEnabled:(BOOL)enabled;

- (void)appendTag:(NSString *)tag message:(NSString *)message;
/// Rotate the current file to boxes_diag.prev.log when it exceeds MaxBytes.
- (void)rotateIfNeeded;
/// Wait for queued appends/rotations to finish (used by tests and before export).
- (void)flush;
- (NSString *)directoryPath;
- (NSString *)logFilePath;
/// Existing log files in export order (current first, then previous).
- (NSArray<NSString *> *)logFilePaths;
/// Flush pending appends and copy existing log files into `directory` while
/// holding the log's serial queue, so a concurrent rotation cannot move or
/// delete a file mid-copy (used by diagnostic package export).
- (BOOL)copyLogFilesToDirectory:(NSString *)directory error:(NSError **)error;
- (nullable NSString *)tailStringWithMaxBytes:(NSUInteger)maxBytes;

@end

/// Convenience C entry point usable from Objective-C++ / C++ bridges.
FOUNDATION_EXPORT void LWDiagLog(NSString *tag, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);

NS_ASSUME_NONNULL_END
