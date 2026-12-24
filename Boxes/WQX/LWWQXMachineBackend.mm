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
#import <CoreGraphics/CoreGraphics.h>
#include <string.h>
#include <atomic>

// 1bpp LCD payload for NC1020 / NC3000 normal mode (160x80). BBK4980 is
// 159x96 = 1920 bytes and overrides -lcd1bppBytesImpl.
static const size_t kWQXLCD1bppBytes = 1600;

static size_t LW1bppBytes(LWWQXMachineBackend *backend) {
    size_t n = [backend lcd1bppBytesImpl];
    return n > 0 ? n : kWQXLCD1bppBytes;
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
}
// Codes whose keyup stops the emulation loop right away, so no future slice
// exists to flush a deferred release.  NC1020 power is 0x0F; NC3000 power is
// 0x44 (on NC3000 0x0F is 发音暂停, NOT power).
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

+ (BOOL)isPowerKeyCode:(uint8_t)code machine:(LWWQXMachineType)machine {
    // NC1020 power is 0x0F; on NC3000 0x0F is 发音暂停 and ON/OFF is 0x44.
    // BBK4980 power is keycode 0x00 (KEY_ON_OFF in the gam4980 core).
    if (machine == LWWQXMachineTypeBK4980) return (code == 0x00);
    return machine == LWWQXMachineTypeNC3000 ? (code == 0x44) : (code == 0x0F);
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
        memset(_pendingKeyRelease, 0, sizeof(_pendingKeyRelease));
        _powerOffRequested.store(false);
        [self initializeCoreImpl];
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
        if ([self copyLcdBufferImpl:current greyMode:&grey]) {
            size_t bytes = grey ? LWWQX_LCD_MAX_BYTES : LW1bppBytes(self);
            if (!_lcdSnapshotValid || grey != _lcdSnapshotGrey ||
                memcmp(current, _lcdSnapshot, bytes) != 0) {
                memcpy(_lcdSnapshot, current, bytes);
                _lcdSnapshotGrey = grey;
                _lcdSnapshotValid = YES;
                _lcdDirty.store(true);
            }
        }
    } @finally {
        [_lock unlock];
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
            return NO;
        }
        _lcdSnapshotValid = NO;
        _lcdDirty.store(true);
        [self refreshMachineSleepingStateLocked];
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
            return NO;
        }
        _lcdSnapshotValid = NO;
        _lcdDirty.store(true);
        [self refreshMachineSleepingStateLocked];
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

@end
