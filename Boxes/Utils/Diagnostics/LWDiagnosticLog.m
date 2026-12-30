//
//  LWDiagnosticLog.m
//  Boxes
//

#import "LWDiagnosticLog.h"
#import "LWFileTools.h"
#import <UIKit/UIKit.h>
#include <stdatomic.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

NSUInteger const LWDiagnosticLogMaxBytes = 512 * 1024;

static NSString * const kDiagFileName = @"boxes_diag.log";
static NSString * const kDiagPrevFileName = @"boxes_diag.prev.log";

// Accessed by fatal-signal handlers, so keep it a plain atomic int and use
// only async-signal-safe write() from those handlers.
static _Atomic(int) sDiagFD = -1;

static void LWDiagRawWrite(int fd, const void *bytes, size_t length) {
    if (fd < 0 || !bytes || length == 0) return;
    size_t written = 0;
    while (written < length) {
        ssize_t n = write(fd, bytes + written, length - written);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        written += (size_t)n;
    }
}

static void LWDiagRawWriteCString(int fd, const char *text) {
    if (text) LWDiagRawWrite(fd, text, strlen(text));
}

// Async-signal-safe decimal formatting for the signal number.
static void LWDiagRawWriteInt(int fd, int value) {
    char buf[16];
    int pos = (int)sizeof(buf);
    unsigned int v = (unsigned int)value;
    do {
        buf[--pos] = (char)('0' + (v % 10));
        v /= 10;
    } while (v > 0 && pos > 0);
    LWDiagRawWrite(fd, buf + pos, (size_t)((int)sizeof(buf) - pos));
}

static NSUncaughtExceptionHandler *sPrevExceptionHandler = NULL;
static int const kDiagSignalNumbers[3] = {SIGABRT, SIGSEGV, SIGBUS};
static struct sigaction sPrevSigActions[3];

static struct sigaction *LWDiagPrevActionFor(int sig) {
    for (int i = 0; i < 3; ++i) {
        if (kDiagSignalNumbers[i] == sig) return &sPrevSigActions[i];
    }
    return NULL;
}

static void LWDiagSignalHandler(int sig, siginfo_t *info, void *ucontext) {
    int fd = atomic_load(&sDiagFD);
    LWDiagRawWriteCString(fd, "FATAL | SIGNAL | signal=");
    LWDiagRawWriteInt(fd, sig);
    LWDiagRawWriteCString(fd, "\n");

    // Chain to the previous handler (debugger / crash reporter / XCTest) so
    // installing diagnostics never swallows an existing crash pipeline.
    struct sigaction *prev = LWDiagPrevActionFor(sig);
    struct sigaction copy;
    memset(&copy, 0, sizeof(copy));
    if (prev) copy = *prev;
    if (copy.sa_flags & SA_SIGINFO) {
        if (copy.sa_sigaction) copy.sa_sigaction(sig, info, ucontext);
    } else if (copy.sa_handler == SIG_IGN) {
        return;
    } else if (copy.sa_handler && copy.sa_handler != SIG_DFL) {
        copy.sa_handler(sig);
    }
    if (prev) sigaction(sig, prev, NULL);
    else signal(sig, SIG_DFL);
    raise(sig);
}

static void LWDiagExceptionHandler(NSException *exception) {
    // Write synchronously: the process is about to terminate, so an async
    // dispatch onto the logging queue could be lost.
    NSString *line = [NSString stringWithFormat:@"FATAL | EXCEPTION | name=%@ reason=%@ symbols=%@\n",
                      exception.name, exception.reason,
                      [[exception callStackSymbols] componentsJoinedByString:@"; "]];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    LWDiagRawWrite(atomic_load(&sDiagFD), data.bytes, data.length);
    if (sPrevExceptionHandler) {
        sPrevExceptionHandler(exception);
    } else {
        abort();
    }
}

#pragma mark - Core stdout capture (P2)

static NSString * const kDetailedDiagnosticsDefaultsKey = @"LWDetailedDiagnosticsEnabled";
static const NSUInteger kCoreCaptureMaxLinesPerSecond = 200;
static const NSUInteger kCoreCaptureMaxLineBytes = 512;

static int sOrigStdoutFD = -1;
static int sCapturePipeFD[2] = {-1, -1};
static dispatch_source_t sCaptureSource = nil;
static BOOL sCaptureInstalled = NO;
static NSMutableData *sCoreCapturePending = nil;
static NSUInteger sCoreLinesThisWindow = 0;
static NSUInteger sCoreDroppedThisWindow = 0;
static CFAbsoluteTime sCoreWindowStart = 0;

static void LWCoreCaptureEmitLine(NSString *line) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (sCoreWindowStart == 0 || now - sCoreWindowStart >= 1.0) {
        if (sCoreDroppedThisWindow > 0) {
            [LWDiagnosticLog logTag:@"CORE_THROTTLED"
                            message:[NSString stringWithFormat:@"dropped=%lu",
                                     (unsigned long)sCoreDroppedThisWindow]];
        }
        sCoreWindowStart = now;
        sCoreLinesThisWindow = 0;
        sCoreDroppedThisWindow = 0;
    }
    if (sCoreLinesThisWindow >= kCoreCaptureMaxLinesPerSecond) {
        sCoreDroppedThisWindow++;
        return;
    }
    sCoreLinesThisWindow++;
    [LWDiagnosticLog logTag:@"CORE" message:line];
}

static void LWCoreCaptureDrain(void) {
    uint8_t buf[8192];
    for (;;) {
        ssize_t n = read(sCapturePipeFD[0], buf, sizeof(buf));
        if (n > 0) {
            // Tee back to the original stdout so Xcode console output is kept.
            LWDiagRawWrite(sOrigStdoutFD, buf, (size_t)n);
            if (!sCoreCapturePending) sCoreCapturePending = [NSMutableData data];
            [sCoreCapturePending appendBytes:buf length:(size_t)n];
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        break;
    }
    if (!sCoreCapturePending.length) return;

    const uint8_t *bytes = sCoreCapturePending.bytes;
    NSUInteger length = sCoreCapturePending.length;
    NSUInteger start = 0;
    for (NSUInteger i = 0; i < length; ++i) {
        if (bytes[i] != '\n') continue;
        NSUInteger lineLen = i - start;
        if (lineLen > 0 && bytes[start + lineLen - 1] == '\r') lineLen--;
        if (lineLen > kCoreCaptureMaxLineBytes) lineLen = kCoreCaptureMaxLineBytes;
        NSString *line = [[NSString alloc] initWithBytes:bytes + start
                                                 length:lineLen
                                               encoding:NSUTF8StringEncoding];
        if (line.length) LWCoreCaptureEmitLine(line);
        start = i + 1;
    }
    NSUInteger remaining = length - start;
    if (remaining > 8192) {
        [LWDiagnosticLog logTag:@"CORE_TRUNCATED"
                        message:[NSString stringWithFormat:@"droppedBytes=%lu",
                                 (unsigned long)remaining]];
        remaining = 0;
    }
    if (remaining > 0) {
        sCoreCapturePending = [NSMutableData dataWithBytes:bytes + start length:remaining];
    } else {
        sCoreCapturePending.length = 0;
    }
}

static void LWCoreCaptureInstall(void) {
    if (sCaptureInstalled) return;
    sCaptureInstalled = YES;
    sOrigStdoutFD = dup(STDOUT_FILENO);
    if (pipe(sCapturePipeFD) != 0) {
        sCaptureInstalled = NO;
        return;
    }
    fcntl(sCapturePipeFD[0], F_SETFL, O_NONBLOCK);
    signal(SIGPIPE, SIG_IGN);
    fflush(stdout);
    setvbuf(stdout, NULL, _IONBF, 0);
    dup2(sCapturePipeFD[1], STDOUT_FILENO);
    // stderr is intentionally left untouched so NSLog / XCTest diagnostics
    // keep going to the original console unmodified.

    dispatch_queue_t queue = dispatch_queue_create("com.lw.BoxesCoreCapture", DISPATCH_QUEUE_SERIAL);
    // Keep a strong static reference: ARC would cancel a local source.
    sCaptureSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,
                                            (uintptr_t)sCapturePipeFD[0], 0, queue);
    dispatch_source_set_event_handler(sCaptureSource, ^{
        @autoreleasepool {
            LWCoreCaptureDrain();
        }
    });
    dispatch_resume(sCaptureSource);
}

static void LWDiagCoreCaptureSetEnabled(BOOL enabled) {
    fflush(stdout);
    if (!enabled) {
        if (!sCaptureInstalled) return;
        if (sOrigStdoutFD >= 0) dup2(sOrigStdoutFD, STDOUT_FILENO);
        return;
    }
    LWCoreCaptureInstall();
    if (!sCaptureInstalled) return;
    dup2(sCapturePipeFD[1], STDOUT_FILENO);
}

@interface LWDiagnosticLog () {
    dispatch_queue_t _queue;
    int _fd;
    BOOL _installedHandlers;
}
@end

@implementation LWDiagnosticLog

+ (instancetype)sharedLog {
    static LWDiagnosticLog *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[LWDiagnosticLog alloc] init];
    });
    return instance;
}

- (instancetype)init {
    if (self = [super init]) {
        _queue = dispatch_queue_create("com.lw.BoxesDiagnosticLog", DISPATCH_QUEUE_SERIAL);
        _fd = -1;
        [self openFileLocked];
    }
    return self;
}

- (void)dealloc {
    if (_fd >= 0) close(_fd);
}

- (NSString *)directoryPath {
    NSString *dir = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:@"diagnostics"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return dir;
}

- (NSString *)logFilePath {
    return [[self directoryPath] stringByAppendingPathComponent:kDiagFileName];
}

- (NSString *)prevLogFilePath {
    return [[self directoryPath] stringByAppendingPathComponent:kDiagPrevFileName];
}

- (NSArray<NSString *> *)logFilePaths {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *paths = [NSMutableArray array];
    for (NSString *path in @[[self logFilePath], [self prevLogFilePath]]) {
        if ([fm fileExistsAtPath:path]) [paths addObject:path];
    }
    return [paths copy];
}

- (BOOL)copyLogFilesToDirectory:(NSString *)directory error:(NSError **)error {
    __block BOOL ok = YES;
    __block NSError *copyError = nil;
    dispatch_sync(_queue, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *path in [self logFilePaths]) {
            NSString *dest = [directory stringByAppendingPathComponent:path.lastPathComponent];
            NSError *localError = nil;
            if (![fm copyItemAtPath:path toPath:dest error:&localError]) {
                ok = NO;
                copyError = localError;
                return;
            }
        }
    });
    if (!ok && error) *error = copyError;
    return ok;
}

- (void)openFileLocked {
    const char *path = [[self logFilePath] fileSystemRepresentation];
    int newFD = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (newFD < 0) return;
    // Swap to the new descriptor before closing the old one so crash handlers
    // reading sDiagFD never observe an empty (-1) window during rotation.
    int oldFD = _fd;
    _fd = newFD;
    atomic_store(&sDiagFD, newFD);
    if (oldFD >= 0) close(oldFD);
}

- (void)rotateIfNeededLocked {
    NSString *path = [self logFilePath];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
    if (size < LWDiagnosticLogMaxBytes) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:[self prevLogFilePath] error:nil];
    [fm moveItemAtPath:path toPath:[self prevLogFilePath] error:nil];
    [self openFileLocked];
    [self writeTag:@"DIAG" message:@"rotated previous log to boxes_diag.prev.log"];
}

- (void)writeTag:(NSString *)tag message:(NSString *)message {
    if (_fd < 0) [self openFileLocked];
    time_t now = time(NULL);
    struct tm tmBuf;
    localtime_r(&now, &tmBuf);
    char stamp[32];
    strftime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", &tmBuf);

    NSString *rawTag = tag.length ? tag : @"INFO";
    NSString *safeTag = [[rawTag stringByReplacingOccurrencesOfString:@"\r" withString:@" "]
                                 stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSString *rawMessage = message ?: @"";
    NSString *safeMessage = [[rawMessage stringByReplacingOccurrencesOfString:@"\r" withString:@" "]
                                      stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSString *line = [NSString stringWithFormat:@"%s | INFO | %@ | %@\n", stamp, safeTag, safeMessage];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    LWDiagRawWrite(_fd, data.bytes, data.length);
}

- (void)appendTag:(NSString *)tag message:(NSString *)message {
    dispatch_async(_queue, ^{
        @autoreleasepool {
            [self rotateIfNeededLocked];
            [self writeTag:tag message:message];
        }
    });
}

- (void)rotateIfNeeded {
    dispatch_async(_queue, ^{
        @autoreleasepool {
            [self rotateIfNeededLocked];
        }
    });
}

- (void)flush {
    dispatch_sync(_queue, ^{});
}

- (nullable NSString *)tailStringWithMaxBytes:(NSUInteger)maxBytes {
    NSString *path = [self logFilePath];
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    unsigned long long size = [handle seekToEndOfFile];
    unsigned long long start = size > maxBytes ? size - maxBytes : 0;
    [handle seekToFileOffset:start];
    NSData *data = [handle readDataToEndOfFile];
    [handle closeFile];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

+ (void)logTag:(NSString *)tag message:(NSString *)message {
    [[LWDiagnosticLog sharedLog] appendTag:tag message:message];
}

+ (void)logTag:(NSString *)tag format:(NSString *)format, ... {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [self logTag:tag message:message];
}

+ (void)logEnvironmentWithMachine:(NSString *)machine archive:(nullable NSString *)archiveName {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    UIDevice *device = UIDevice.currentDevice;
    [self logTag:@"ENV"
         format:@"app=%@ build=%@ machine=%@ archive=%@ ios=%@ device=%@",
                info[@"CFBundleShortVersionString"] ?: @"?",
                info[@"CFBundleVersion"] ?: @"?",
                machine ?: @"?",
                archiveName ?: @"(none)",
                device.systemVersion ?: @"?",
                device.model ?: @"?"];
}

+ (void)installCrashHandlers {
    LWDiagnosticLog *log = [LWDiagnosticLog sharedLog];
    dispatch_sync(log->_queue, ^{
        @autoreleasepool {
            if (log->_installedHandlers) return;
            log->_installedHandlers = YES;
            sPrevExceptionHandler = NSGetUncaughtExceptionHandler();
            NSSetUncaughtExceptionHandler(&LWDiagExceptionHandler);
            struct sigaction action;
            memset(&action, 0, sizeof(action));
            action.sa_sigaction = &LWDiagSignalHandler;
            sigemptyset(&action.sa_mask);
            action.sa_flags = SA_SIGINFO;
            for (int i = 0; i < 3; ++i) {
                sigaction(kDiagSignalNumbers[i], &action, &sPrevSigActions[i]);
            }
            LWDiagCoreCaptureSetEnabled([self detailedDiagnosticsEnabled]);
        }
    });
}

+ (BOOL)detailedDiagnosticsEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:kDetailedDiagnosticsDefaultsKey];
}

+ (void)setDetailedDiagnosticsEnabled:(BOOL)enabled {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kDetailedDiagnosticsDefaultsKey];
    [NSUserDefaults.standardUserDefaults synchronize];
    [self installCrashHandlers];
    LWDiagCoreCaptureSetEnabled(enabled);
    LWDiagLog(@"DIAG_MODE", @"detailed=%@", @(enabled));
}

@end

void LWDiagLog(NSString *tag, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
#if DEBUG
    NSLog(@"lw0717: [%@] %@", tag ?: @"INFO", message ?: @"");
#endif
    [LWDiagnosticLog logTag:tag message:message];
}
