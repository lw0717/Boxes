//
//  LWWQXMachineBackend.mm
//  nc1020
//
//  Abstract base: owns the lock and the public template methods, plus the
//  one factory that selects a concrete machine.  No C++ emulator headers are
//  imported here — all core access lives in the two subclasses.
//

#import "LWWQXMachineBackend.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWWQXNC1020Machine.h"
#import "LWWQXNC3000Machine.h"
#import "LWWQXBK4980Machine.h"
#import "LWWQXArchive.h"
#import "LWDiagnosticLog.h"
#import "LWFileTools.h"
#import "LWRuntimeProbe.h"
#import <CommonCrypto/CommonDigest.h>
#import <CoreGraphics/CoreGraphics.h>
#include <string.h>
#include <atomic>

// 1bpp LCD payload for NC1020 / NC3000 normal mode (160x80). BBK4980 is
// 159x96 = 1920 bytes and overrides -lcd1bppBytesImpl.
static const size_t kWQXLCD1bppBytes = 1600;

// Several consecutive 20ms slices of uniform LCD mean a blank/frozen screen.
static const uint64_t kBlankSuspicionSlices = 150;  // ~3 seconds
static const uint64_t kHealthLogIntervalSlices = 100;  // ~2 seconds

static size_t LW1bppBytes(LWWQXMachineBackend *backend) {
    size_t n = [backend lcd1bppBytesImpl];
    return n > 0 ? n : kWQXLCD1bppBytes;
}

BOOL LWLCDBufferIsUniform(const uint8_t *buffer, size_t bytes, BOOL greyMode) {
    if (!buffer || bytes == 0) return NO;
    if (!greyMode) {
        size_t ones = 0;
        for (size_t i = 0; i < bytes; ++i) {
            uint8_t b = buffer[i];
            for (int bit = 0; bit < 8; ++bit) ones += (b >> (7 - bit)) & 1u;
        }
        size_t total = bytes * 8;
        return ones == 0 || ones == total;
    }
    // NC3000 4-grey: 4 pixels per byte, alpha levels {10, 75, 150, 255}.
    size_t counts[4] = {0, 0, 0, 0};
    for (size_t i = 0; i < bytes; ++i) {
        uint8_t b = buffer[i];
        counts[(b >> 6) & 3u]++;
        counts[(b >> 4) & 3u]++;
        counts[(b >> 2) & 3u]++;
        counts[b & 3u]++;
    }
    size_t total = bytes * 4;
    for (int level = 0; level < 4; ++level) {
        if (counts[level] == total) return YES;
    }
    return NO;
}

/// Lightweight firmware fingerprint: first 4 KB SHA-256 (12 hex) + size +
/// mtime. Avoids hashing 69 MB NOR/NAND dumps on every launch.
NSDictionary *LWDiagFirmwareEntry(NSString *slot, NSString *relativePath) {
    NSString *name = relativePath.lastPathComponent ?: @"";
    if (!relativePath.length) {
        return @{@"slot": slot, @"name": name, @"exists": @NO, @"size": @0, @"fingerprint": @""};
    }
    NSString *abs = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:relativePath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:abs error:nil];
    BOOL isDir = NO;
    if (!attrs || ![fm fileExistsAtPath:abs isDirectory:&isDir] || isDir) {
        return @{@"slot": slot, @"name": name, @"exists": @NO, @"size": @0, @"fingerprint": @""};
    }
    unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
    NSTimeInterval mtime = [attrs[NSFileModificationDate] timeIntervalSince1970];
    NSString *fingerprint = @"";
    FILE *f = fopen(abs.fileSystemRepresentation, "rb");
    if (f) {
        uint8_t head[4096] = {0};
        size_t got = fread(head, 1, sizeof(head), f);
        fclose(f);
        if (got > 0) {
            unsigned char digest[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256(head, (CC_LONG)got, digest);
            NSMutableString *hex = [NSMutableString stringWithCapacity:12];
            for (int i = 0; i < 6; ++i) [hex appendFormat:@"%02x", digest[i]];
            fingerprint = [NSString stringWithFormat:@"%llx-%.0f-%@", size, mtime, hex];
        }
    }
    return @{@"slot": slot, @"name": name, @"exists": @YES,
             @"size": @(size), @"fingerprint": fingerprint};
}

static NSString *LWMachineName(LWWQXMachineType machine) {
    switch (machine) {
        case LWWQXMachineTypeNC3000: return @"NC3000";
        case LWWQXMachineTypeBK4980: return @"BBK4980";
        default: return @"NC1020";
    }
}

static NSString *LWDiagErrorText(NSError **error) {
    return (error && *error) ? ((*error).localizedDescription ?: @"") : @"";
}

static NSString * const LWWQXMachineBackendErrorDomain = @"LWWQXMachineBackend";
NSNotificationName const LWWQXBackendDidRequestShutdownNotification = @"LWWQXBackendDidRequestShutdownNotification";

static NSError *LWMakeBackendError(NSString *description) {
    return [NSError errorWithDomain:LWWQXMachineBackendErrorDomain
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: description ?: @"存档写入失败"}];
}

@interface LWWQXMachineBackend () {
    // The cores keep their state in process-global C++ objects, while the
    // simulation thread drives them and the main thread reads LCD/keyboard
    // state.  Serialize every core access here.  Audio is intentionally NOT
    // locked (the core's audio queue has its own mutex).
    NSRecursiveLock *_lock;
    // Written on the main thread by the speed button, read by the simulation
    // thread in runTimeSlice:.
    std::atomic<bool> _speedUp;

    // A key press must be held for at least one COMPLETE CPU slice.  The
    // simulation thread holds _lock for the whole runTimeSlice:, so a tap
    // arriving mid-slice (or during the sleep) can have its keydown and
    // keyup both land before the firmware scans the matrix.  Two-stage
    // pending: 1 = keyup seen, keep holding; 2 = release at end of slice.
    uint8_t _pendingKeyRelease[256];

    // LCD change detection.  After every slice the backend snapshots the raw
    // LCD under the same lock and compares it with the previous snapshot.
    // The flag is cleared only by acknowledgeLcdChangesWithBuffer:greyMode:
    // after the view draws the copied buffer, so a failed tryLock never loses
    // a pending redraw.
    uint8_t _lcdSnapshot[LWWQX_LCD_MAX_BYTES];
    BOOL _lcdSnapshotValid;
    BOOL _lcdSnapshotGrey;
    std::atomic<bool> _lcdDirty;
    // Cached sleep state from the core, read by the UI without taking _lock.
    std::atomic<bool> _machineSleeping;
    // Set when the app itself sends a power key.  NC1020's core sets `slept`
    // on power keydown; that is a real shutdown, not the firmware sleep the
    // overlay is meant to report.  Suppress the UI state while exiting.
    std::atomic<bool> _powerOffRequested;

    // Diagnostics (all three machines, protected by _lock).
    uint64_t _diagSlices;
    uint64_t _diagCopyOK;
    uint64_t _diagCopyFail;
    uint64_t _diagConsecutiveCopyFail;
    uint64_t _diagBlankStreak;
    uint64_t _diagLastHealthLogSlice;
    BOOL _diagEverValidFrame;
    std::atomic<bool> _diagBlankSuspected;
    NSDictionary *_diagResumeSummary;
    NSDictionary *_diagLastProbe;
    // Cached subclass diagnosticContext (static firmware table + extras),
    // computed once per initializeCore so the core lock never does file I/O.
    NSDictionary *_diagContextCache;
}
// Codes whose keyup stops the emulation loop right away, so no future slice
// exists to flush a deferred release (see +powerKeyCodeForMachine:).
- (BOOL)isPowerKeyCode:(uint8_t)code;
- (void)refreshMachineSleepingStateLocked;
@property (nonatomic, strong, readwrite) LWWQXArchive *archive;
@end

@implementation LWWQXMachineBackend

+ (instancetype)machineWithArchive:(LWWQXArchive *)archive {
    // The only `machine` branch in the whole app.
    if (archive.machine == LWWQXMachineTypeBK4980) {
        return [[LWWQXBK4980Machine alloc] initWithArchive:archive];
    }
    if (archive.machine == LWWQXMachineTypeNC3000) {
        return [[LWWQXNC3000Machine alloc] initWithArchive:archive];
    }
    return [[LWWQXNC1020Machine alloc] initWithArchive:archive];
}

+ (uint8_t)powerKeyCodeForMachine:(LWWQXMachineType)machine {
    // NC1020 power is 0x0F; on NC3000 0x0F is 发音暂停 and ON/OFF is 0x44.
    // BBK4980 power is keycode 0x00 (KEY_ON_OFF in the gam4980 core).
    if (machine == LWWQXMachineTypeBK4980) return 0x00;
    if (machine == LWWQXMachineTypeNC3000) return 0x44;
    return 0x0F;
}

+ (BOOL)isPowerKeyCode:(uint8_t)code machine:(LWWQXMachineType)machine {
    return code == [LWWQXMachineBackend powerKeyCodeForMachine:machine];
}

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        self.archive = archive;
        _lock = [[NSRecursiveLock alloc] init];
        _lock.name = @"LWWQXMachineBackend.coreLock";
        _speedUp.store(archive.speedUp ? true : false);
        memset(_lcdSnapshot, 0, sizeof(_lcdSnapshot));
        _lcdSnapshotValid = NO;
        _lcdSnapshotGrey = NO;
        _lcdDirty.store(false);
        _machineSleeping.store(false);
        _powerOffRequested.store(false);
        _diagSlices = 0;
        _diagCopyOK = 0;
        _diagCopyFail = 0;
        _diagConsecutiveCopyFail = 0;
        _diagBlankStreak = 0;
        _diagLastHealthLogSlice = 0;
        _diagEverValidFrame = NO;
        _diagBlankSuspected.store(false);
        _diagResumeSummary = nil;
        _diagLastProbe = nil;
        _diagContextCache = nil;
    }
    return self;
}

// MARK: - Public template methods

- (BOOL)hasAudio {
    return [self hasAudioImpl];
}

- (CGSize)lcdPixelSize {
    return [self lcdPixelSizeImpl];
}

- (BOOL)coreInitialized {
    return YES;
}

// Refresh the cached sleep flag after core work that can change it.  Callers
// must hold _lock; a transition also marks the LCD dirty so the loop schedules
// a redraw even when the emulated screen pixels did not change.
- (void)refreshMachineSleepingStateLocked {
    BOOL sleeping = (!_powerOffRequested.load() && [self isMachineSleepingImpl]) ? YES : NO;
    if (_machineSleeping.exchange(sleeping) != sleeping) {
        _lcdDirty.store(true);
    }
}

- (BOOL)isMachineSleeping {
    return _machineSleeping.load() ? YES : NO;
}

- (BOOL)speedUp {
    return _speedUp.load();
}

- (void)setSpeedUp:(BOOL)speedUp {
    _speedUp.store(speedUp ? true : false);
}

- (BOOL)isSpeedUp {
    return self.speedUp;
}

- (BOOL)isPowerKeyCode:(uint8_t)code {
    return [LWWQXMachineBackend isPowerKeyCode:code machine:self.archive.machine];
}

// Release every key that is still logically held, immediately.  Used before
// saving state (so a held key is not serialised into the save file) and when
// the core is reset/reloaded (so stale pending flags cannot fire later).
- (void)flushPendingKeyReleases {
    for (unsigned code = 0; code < 256; ++code) {
        if (_pendingKeyRelease[code] != 0) {
            _pendingKeyRelease[code] = 0;
            [self setKeyImpl:(uint8_t)code down:NO];
        }
    }
}

- (void)initializeCore {
    [_lock lock];
    @try {
        [LWDiagnosticLog installCrashHandlers];
        [LWDiagnosticLog logEnvironmentWithMachine:LWMachineName(self.archive.machine)
                                           archive:self.archive.name];
        _diagSlices = 0;
        _diagCopyOK = 0;
        _diagCopyFail = 0;
        _diagConsecutiveCopyFail = 0;
        _diagBlankStreak = 0;
        _diagLastHealthLogSlice = 0;
        _diagEverValidFrame = NO;
        _diagBlankSuspected.store(false);
        _diagResumeSummary = nil;
        _diagLastProbe = nil;
        _diagContextCache = nil;

        NSDictionary *context = [self diagnosticContextCached];
        NSArray *firmware = context[@"firmware"] ?: @[];
        for (NSDictionary *entry in firmware) {
            LWDiagLog(@"FIRMWARE", @"machine=%@ slot=%@ name=%@ exists=%@ size=%@ fingerprint=%@",
                      LWMachineName(self.archive.machine),
                      entry[@"slot"] ?: @"?", entry[@"name"] ?: @"",
                      entry[@"exists"] ?: @NO, entry[@"size"] ?: @0,
                      entry[@"fingerprint"] ?: @"");
        }
        if ([context[@"extras"] isKindOfClass:[NSDictionary class]]) {
            LWDiagLog(@"INIT_EXTRAS", @"machine=%@ %@",
                      LWMachineName(self.archive.machine), context[@"extras"]);
        }

        CFTimeInterval started = CFAbsoluteTimeGetCurrent();
        memset(_pendingKeyRelease, 0, sizeof(_pendingKeyRelease));
        _powerOffRequested.store(false);
        [self initializeCoreImpl];
        CFTimeInterval elapsedMs = (CFAbsoluteTimeGetCurrent() - started) * 1000.0;
        LWDiagLog(@"INIT_DONE", @"machine=%@ archive=%@ coreInitialized=%@ elapsedMs=%.1f",
                  LWMachineName(self.archive.machine), self.archive.name ?: @"(none)",
                  @([self coreInitialized]), elapsedMs);
        // The core was reset: force the next slice/view read to treat the LCD
        // as new even if it happens to match the pre-reset snapshot.
        _lcdSnapshotValid = NO;
        _lcdDirty.store(true);
        [self refreshMachineSleepingStateLocked];
    } @finally {
        [_lock unlock];
    }
}

- (void)runTimeSlice:(size_t)milliseconds {
    [_lock lock];
    @try {
        [self runTimeSliceImpl:milliseconds];
        [self refreshMachineSleepingStateLocked];
        // Promote stage-1 releases to stage-2, then flush stage-2.  A key
        // released this slice is still held down during the whole next
        // slice, guaranteeing at least one scan sees the press.
        for (unsigned code = 0; code < 256; ++code) {
            uint8_t stage = _pendingKeyRelease[code];
            if (stage == 2) {
                _pendingKeyRelease[code] = 0;
                [self setKeyImpl:(uint8_t)code down:NO];
            } else if (stage == 1) {
                _pendingKeyRelease[code] = 2;
            }
        }

        // Detect LCD changes while still holding the core lock, so the view
        // never sees a half-updated buffer.  One extra raw copy per 20ms slice
        // is cheap compared with the CoreGraphics draw it can avoid.
        uint8_t current[LWWQX_LCD_MAX_BYTES];
        BOOL grey = NO;
        BOOL copied = [self copyLcdBufferImpl:current greyMode:&grey];
        size_t bytes = grey ? LWWQX_LCD_MAX_BYTES : LW1bppBytes(self);
        if (copied) {
            if (!_lcdSnapshotValid || grey != _lcdSnapshotGrey ||
                memcmp(current, _lcdSnapshot, bytes) != 0) {
                memcpy(_lcdSnapshot, current, bytes);
                _lcdSnapshotGrey = grey;
                _lcdSnapshotValid = YES;
                _lcdDirty.store(true);
            }
        }
        [self recordDiagnosticLCDFrameCopied:copied buffer:current bytes:bytes grey:grey];
    } @finally {
        [_lock unlock];
    }
}

- (void)recordDiagnosticLCDFrameCopied:(BOOL)copied
                                buffer:(const uint8_t *)buffer
                                 bytes:(size_t)bytes
                                 grey:(BOOL)grey {
    _diagSlices++;
    if (copied) {
        _diagCopyOK++;
        _diagConsecutiveCopyFail = 0;
        if (LWLCDBufferIsUniform(buffer, bytes, grey)) {
            _diagBlankStreak++;
        } else {
            _diagBlankStreak = 0;
            _diagEverValidFrame = YES;
        }
    } else {
        _diagCopyFail++;
        _diagConsecutiveCopyFail++;
        _diagBlankStreak = 0;
    }

    BOOL sleeping = [self isMachineSleeping];
    BOOL blankSuspected = !sleeping && !_diagEverValidFrame &&
        (_diagBlankStreak >= kBlankSuspicionSlices ||
         _diagConsecutiveCopyFail >= kBlankSuspicionSlices);

    BOOL detailed = [LWDiagnosticLog detailedDiagnosticsEnabled];
    uint64_t interval = detailed ? 10 : kHealthLogIntervalSlices;
    if (_diagSlices - _diagLastHealthLogSlice >= interval || blankSuspected) {
        _diagLastHealthLogSlice = _diagSlices;
        LWDiagLog(@"LCD_HEALTH",
                  @"machine=%@ slices=%llu copyOK=%llu copyFail=%llu consecutiveFail=%llu uniformStreak=%llu sleeping=%@ everValid=%@ grey=%@ bytes=%zu",
                  LWMachineName(self.archive.machine),
                  (unsigned long long)_diagSlices, (unsigned long long)_diagCopyOK,
                  (unsigned long long)_diagCopyFail,
                  (unsigned long long)_diagConsecutiveCopyFail,
                  (unsigned long long)_diagBlankStreak,
                  @(sleeping), @(_diagEverValidFrame), @(grey), bytes);
        if (detailed) {
            NSDictionary *probe = [self runtimeProbeImpl];
            if (probe.count) {
                _diagLastProbe = probe;
                LWDiagLog(@"RUNTIME_PROBE", @"machine=%@ %@",
                          LWMachineName(self.archive.machine), probe);
            }
        }
    }
    if (blankSuspected && !_diagBlankSuspected.load()) {
        _diagBlankSuspected.store(true);
        NSDictionary *firmware = [self diagnosticContextCached][@"firmware"] ?: @[];
        LWDiagLog(@"LCD_BLANK_SUSPECTED",
                  @"machine=%@ archive=%@ firmware=%@ resumed=%@ slices=%llu uniformStreak=%llu consecutiveFail=%llu",
                  LWMachineName(self.archive.machine), self.archive.name ?: @"(none)",
                  firmware, _diagResumeSummary ?: @"(none)",
                  (unsigned long long)_diagSlices,
                  (unsigned long long)_diagBlankStreak,
                  (unsigned long long)_diagConsecutiveCopyFail);
    }
}

- (void)setKey:(uint8_t)keyCode down:(BOOL)down {
    [_lock lock];
    @try {
        if (down && [self isPowerKeyCode:keyCode]) {
            _powerOffRequested.store(true);
        }
        if (down) {
            _pendingKeyRelease[keyCode] = 0;
            [self setKeyImpl:keyCode down:YES];
        } else if ([self isPowerKeyCode:keyCode]) {
            // Power key keyup stops the emulation loop; no slice will follow
            // to flush a deferred release, so clear immediately.
            _pendingKeyRelease[keyCode] = 0;
            [self setKeyImpl:keyCode down:NO];
        } else {
            _pendingKeyRelease[keyCode] = 1;
        }
        // Wake is handled inside the core's SetKey; refresh immediately so the
        // overlay disappears on the next draw instead of waiting for a slice.
        [self refreshMachineSleepingStateLocked];
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)copyLcdBuffer:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    if (outGreyMode) *outGreyMode = NO;
    // Main thread / drawRect: tryLock skips a frame rather than stalling UI
    // while the simulation thread holds the lock (~20 ms).  A pure read must
    // not consume the dirty flag; the caller acknowledges it after drawing.
    if (![_lock tryLock]) return NO;
    @try {
        return [self copyLcdBufferImpl:buffer greyMode:outGreyMode];
    } @finally {
        [_lock unlock];
    }
}

- (void)acknowledgeLcdChangesWithBuffer:(const uint8_t *)buffer greyMode:(BOOL)greyMode {
    [self acknowledgeLcdChangesWithBuffer:buffer
                                 greyMode:greyMode
                          machineSleeping:[self isMachineSleeping]];
}

- (void)acknowledgeLcdChangesWithBuffer:(const uint8_t *)buffer
                              greyMode:(BOOL)greyMode
                       machineSleeping:(BOOL)machineSleeping {
    if (!buffer) return;
    // Never block the main thread here.  If the lock is busy, leave the flag
    // set and the next slice will schedule another redraw.
    if (![_lock tryLock]) return;
    @try {
        uint8_t current[LWWQX_LCD_MAX_BYTES];
        BOOL currentGrey = NO;
        if (![self copyLcdBufferImpl:current greyMode:&currentGrey]) return;
        size_t bytes = currentGrey ? LWWQX_LCD_MAX_BYTES : LW1bppBytes(self);
        // Clear only if nothing changed after the caller's copy; otherwise a
        // newer change would be swallowed by this acknowledgement.  Sleep is
        // part of the displayed state even though it is outside the LCD bytes.
        // Compare against the cached value shown by the UI: during power-off
        // the raw core may report sleep while _powerOffRequested suppresses it.
        BOOL currentSleeping = [self isMachineSleeping] ? YES : NO;
        if (currentGrey == greyMode &&
            currentSleeping == machineSleeping &&
            memcmp(current, buffer, bytes) == 0) {
            _lcdDirty.store(false);
        }
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)hasLcdChanges {
    return _lcdDirty.load() ? YES : NO;
}

- (void)loadState {
    [_lock lock];
    @try {
        // A loaded state carries the key-matrix snapshot; forget any pending
        // UI releases so they cannot clear keys that the state just restored.
        memset(_pendingKeyRelease, 0, sizeof(_pendingKeyRelease));
        [self loadStateImpl];
        // Restored RAM may change the LCD without a slice running yet.
        _lcdSnapshotValid = NO;
        _lcdDirty.store(true);
        [self refreshMachineSleepingStateLocked];
    } @finally {
        [_lock unlock];
    }
}

- (void)loadAutoState {
    NSError *error = nil;
    if (![self loadAutoStateWithError:&error]) {
        NSLog(@"lw0717: auto load failed: %@", error);
    }
}

- (BOOL)loadAutoStateWithError:(NSError **)error {
    [_lock lock];
    @try {
        memset(_pendingKeyRelease, 0, sizeof(_pendingKeyRelease));
        if (![self loadAutoStateImplWithError:error]) {
            if (error && !*error) *error = LWMakeBackendError(@"自动存档读取失败");
            LWDiagLog(@"STATE_LOAD", @"machine=%@ slot=AUTO ok=0 error=%@",
                      LWMachineName(self.archive.machine), LWDiagErrorText(error));
            return NO;
        }
        _lcdSnapshotValid = NO;
        _lcdDirty.store(true);
        [self refreshMachineSleepingStateLocked];
        LWDiagLog(@"STATE_LOAD", @"machine=%@ slot=AUTO ok=1", LWMachineName(self.archive.machine));
        return YES;
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)saveStateWithError:(NSError **)error {
    [_lock lock];
    @try {
        // Commit any held key to the core BEFORE serialising, otherwise the
        // save file captures a pressed matrix and the key stays stuck on load.
        [self flushPendingKeyReleases];
        BOOL ok = [self saveStateImplWithError:error];
        if (!ok && error && !*error) *error = LWMakeBackendError(@"手动存档写入失败");
        LWDiagLog(@"STATE_SAVE", @"machine=%@ slot=MANUAL ok=%@ error=%@",
                  LWMachineName(self.archive.machine), @(ok),
                  ok ? @"" : LWDiagErrorText(error));
        return ok;
    } @finally {
        [_lock unlock];
    }
}

- (void)saveState {
    NSError *error = nil;
    if (![self saveStateWithError:&error]) {
        NSLog(@"lw0717: saveState failed: %@", error);
    }
}

- (BOOL)saveStateToRelativePath:(NSString *)relativeStatePath error:(NSError **)error {
    if (!relativeStatePath.length) {
        if (error) *error = LWMakeBackendError(@"存档路径为空");
        return NO;
    }
    [_lock lock];
    @try {
        [self flushPendingKeyReleases];
        BOOL ok = [self saveStateToRelativePathImpl:relativeStatePath error:error];
        if (!ok && error && !*error) *error = LWMakeBackendError(@"手动存档写入失败");
        LWDiagLog(@"STATE_SAVE", @"machine=%@ slot=%@ ok=%@ error=%@",
                  LWMachineName(self.archive.machine), relativeStatePath, @(ok),
                  ok ? @"" : LWDiagErrorText(error));
        return ok;
    } @finally {
        [_lock unlock];
    }
}

- (void)loadStateFromRelativePath:(NSString *)relativeStatePath {
    NSError *error = nil;
    if (![self loadStateFromRelativePath:relativeStatePath error:&error]) {
        NSLog(@"lw0717: load from %@ failed: %@", relativeStatePath, error);
    }
}

- (BOOL)loadStateFromRelativePath:(NSString *)relativeStatePath error:(NSError **)error {
    if (!relativeStatePath.length) {
        if (error) *error = LWMakeBackendError(@"存档路径为空");
        return NO;
    }
    [_lock lock];
    @try {
        memset(_pendingKeyRelease, 0, sizeof(_pendingKeyRelease));
        if (![self loadStateFromRelativePathImpl:relativeStatePath error:error]) {
            if (error && !*error) *error = LWMakeBackendError(@"手动存档读取失败");
            LWDiagLog(@"STATE_LOAD", @"machine=%@ slot=%@ ok=0 error=%@",
                      LWMachineName(self.archive.machine), relativeStatePath,
                      LWDiagErrorText(error));
            return NO;
        }
        _lcdSnapshotValid = NO;
        _lcdDirty.store(true);
        [self refreshMachineSleepingStateLocked];
        LWDiagLog(@"STATE_LOAD", @"machine=%@ slot=%@ ok=1",
                  LWMachineName(self.archive.machine), relativeStatePath);
        return YES;
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)hasActiveGam {
    return NO;
}

- (BOOL)saveStateAutoWithError:(NSError **)error {
    [_lock lock];
    @try {
        [self flushPendingKeyReleases];
        BOOL ok = [self saveStateAutoImplWithError:error];
        if (!ok && error && !*error) *error = LWMakeBackendError(@"自动存档写入失败");
        LWDiagLog(@"STATE_SAVE", @"machine=%@ slot=AUTO ok=%@ error=%@",
                  LWMachineName(self.archive.machine), @(ok),
                  ok ? @"" : LWDiagErrorText(error));
        return ok;
    } @finally {
        [_lock unlock];
    }
}

- (void)saveStateAuto {
    NSError *error = nil;
    if (![self saveStateAutoWithError:&error]) {
        NSLog(@"lw0717: auto save failed: %@", error);
    }
}

- (BOOL)hasSavedState {
    return [self hasSavedStateImpl];
}

- (BOOL)hasAutoState {
    return [self.archive hasAutoState];
}

- (size_t)readAudio:(int16_t *)out frames:(size_t)frames {
    return [self readAudioImpl:out frames:frames];
}

- (uint32_t)audioSampleRate {
    return [self audioSampleRateImpl];
}

// MARK: - Default subclass hooks (fail loudly if a subclass forgets to override)

static void LWWQXMissingOverride(id object, SEL selector) {
    [NSException raise:NSInvalidArgumentException
                format:@"%@ must override %@", NSStringFromClass([object class]),
                       NSStringFromSelector(selector)];
}

- (BOOL)hasAudioImpl {
    LWWQXMissingOverride(self, _cmd);
    return NO;
}
// Test backends and machines without a sleep concept can leave this unset.
- (BOOL)isMachineSleepingImpl {
    return NO;
}
- (size_t)lcd1bppBytesImpl {
    return kWQXLCD1bppBytes;
}
- (CGSize)lcdPixelSizeImpl {
    return CGSizeMake(160, 80);
}
- (void)initializeCoreImpl { LWWQXMissingOverride(self, _cmd); }
- (void)runTimeSliceImpl:(size_t)milliseconds { LWWQXMissingOverride(self, _cmd); }
- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down { LWWQXMissingOverride(self, _cmd); }
- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    LWWQXMissingOverride(self, _cmd);
    return NO;
}
- (void)loadStateImpl { LWWQXMissingOverride(self, _cmd); }
- (void)saveStateImpl { LWWQXMissingOverride(self, _cmd); }
- (void)saveStateAutoImpl { LWWQXMissingOverride(self, _cmd); }
- (BOOL)hasSavedStateImpl {
    LWWQXMissingOverride(self, _cmd);
    return NO;
}
- (BOOL)saveStateImplWithError:(NSError **)error {
    (void)error;
    [self saveStateImpl];
    return YES;
}
// Simple/test backends that do not implement multi-slot paths keep using their
// single legacy snapshot.
- (BOOL)saveStateToRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    (void)relativeStatePath;
    return [self saveStateImplWithError:error];
}
- (void)loadStateFromRelativePathImpl:(NSString *)relativeStatePath {
    (void)relativeStatePath;
    [self loadStateImpl];
}
- (BOOL)loadStateFromRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    (void)error;
    [self loadStateFromRelativePathImpl:relativeStatePath];
    return YES;
}
- (BOOL)saveStateAutoImplWithError:(NSError **)error {
    (void)error;
    [self saveStateAutoImpl];
    return YES;
}
- (void)loadAutoStateImpl {
    [self loadStateImpl];
}
- (BOOL)loadAutoStateImplWithError:(NSError **)error {
    (void)error;
    [self loadAutoStateImpl];
    return YES;
}
- (void)syncSessionPathToAuto {}
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    LWWQXMissingOverride(self, _cmd);
    return 0;
}
- (uint32_t)audioSampleRateImpl {
    LWWQXMissingOverride(self, _cmd);
    return 0;
}

#pragma mark - Diagnostics

NSDictionary *LWDiagProbeDictionary(LWRuntimeProbeData p) {
    return @{
        @"pc": [NSString stringWithFormat:@"0x%04X", p.pc],
        @"ticks": @(p.ticks),
        @"lcdAddr": [NSString stringWithFormat:@"0x%04X", p.lcdAddr],
        @"lcdMask": [NSString stringWithFormat:@"0x%04X", p.lcdMask],
        @"sleeping": @((p.flags & 1u) != 0),
        @"shutdownRequested": @((p.flags & 2u) != 0),
    };
}

- (NSDictionary *)diagnosticContext {
    return @{};
}

- (NSDictionary *)diagnosticContextCached {
    if (!_diagContextCache) {
        _diagContextCache = [self diagnosticContext] ?: @{};
    }
    return _diagContextCache;
}

- (void)recordResumeCandidate:(NSString *)relativeStatePath
                    stateSize:(unsigned long long)stateSize
                      stateOK:(BOOL)stateOK
                  sidecarName:(nullable NSString *)sidecarName
                  sidecarSize:(unsigned long long)sidecarSize
                    sidecarOK:(BOOL)sidecarOK
                       loaded:(BOOL)loaded {
    NSDictionary *entry = @{
        @"slot": relativeStatePath ?: @"",
        @"stateSize": @(stateSize),
        @"stateOK": @(stateOK),
        @"sidecar": sidecarName ?: @"",
        @"sidecarSize": @(sidecarSize),
        @"sidecarOK": @(sidecarOK),
        @"loaded": @(loaded),
    };
    _diagResumeSummary = entry;
    LWDiagLog(@"BOOT_RESUME_CANDIDATE",
              @"machine=%@ slot=%@ stateSize=%llu stateOK=%@ sidecar=%@ sidecarSize=%llu sidecarOK=%@ loaded=%@",
              LWMachineName(self.archive.machine), relativeStatePath ?: @"", stateSize,
              @(stateOK), sidecarName ?: @"", sidecarSize, @(sidecarOK), @(loaded));
}

- (nullable NSDictionary *)runtimeProbeImpl {
    return nil;
}

- (BOOL)hasSuspectedBlankLCD {
    return _diagBlankSuspected.load();
}

- (NSDictionary *)diagnosticSnapshot {
    // Ensure the static firmware table is cached outside the core lock; on the
    // normal path initializeCore already populated it.
    NSDictionary *context = [self diagnosticContextCached];
    // Diagnostic counters are written on the simulation thread under _lock;
    // read them under the same lock to avoid torn 64-bit reads.
    [_lock lock];
    @try {
        return @{
            @"machine": LWMachineName(self.archive.machine),
            @"archive": self.archive.name ?: @"",
            @"coreInitialized": @([self coreInitialized]),
            @"detailedDiagnostics": @([LWDiagnosticLog detailedDiagnosticsEnabled]),
            @"probe": _diagLastProbe ?: @{},
            @"firmware": context[@"firmware"] ?: @[],
            @"extras": context[@"extras"] ?: @{},
            @"resume": _diagResumeSummary ?: @{},
            @"lcd": @{
                @"slices": @(_diagSlices),
                @"copyOK": @(_diagCopyOK),
                @"copyFail": @(_diagCopyFail),
                @"consecutiveFail": @(_diagConsecutiveCopyFail),
                @"uniformStreak": @(_diagBlankStreak),
                @"everValidFrame": @(_diagEverValidFrame),
                @"blankSuspected": @(_diagBlankSuspected.load()),
                @"sleeping": @([self isMachineSleeping]),
            },
        };
    } @finally {
        [_lock unlock];
    }
}

@end
