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
#import "LWWQXArchive.h"
#include <string.h>
#include <atomic>

static NSString * const LWSpeedUpDefaultsKey = @"LWSpeedUp";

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
}
// Codes whose keyup stops the emulation loop right away, so no future slice
// exists to flush a deferred release.  NC1020 power is 0x0F; NC3000 power is
// 0x44 (on NC3000 0x0F is 发音暂停, NOT power).
- (BOOL)isPowerKeyCode:(uint8_t)code;
@property (nonatomic, strong, readwrite) LWWQXArchive *archive;
@end

@implementation LWWQXMachineBackend

+ (BOOL)isSpeedUp {
    return [NSUserDefaults.standardUserDefaults boolForKey:LWSpeedUpDefaultsKey];
}

+ (void)setSpeedUp:(BOOL)speedUp {
    [NSUserDefaults.standardUserDefaults setBool:speedUp forKey:LWSpeedUpDefaultsKey];
}

+ (instancetype)machineWithArchive:(LWWQXArchive *)archive {
    // The only `machine` branch in the whole app.
    if (archive.machine == 1) {
        return [[LWWQXNC3000Machine alloc] initWithArchive:archive];
    }
    return [[LWWQXNC1020Machine alloc] initWithArchive:archive];
}

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        self.archive = archive;
        _lock = [[NSRecursiveLock alloc] init];
        _lock.name = @"LWWQXMachineBackend.coreLock";
        _speedUp.store([[self class] isSpeedUp]);
    }
    return self;
}

// MARK: - Public template methods

- (BOOL)hasAudio {
    return [self hasAudioImpl];
}

- (BOOL)speedUp {
    return _speedUp.load();
}

- (void)setSpeedUp:(BOOL)speedUp {
    _speedUp.store(speedUp ? true : false);
    [[self class] setSpeedUp:speedUp];
}

- (BOOL)isSpeedUp {
    return self.speedUp;
}

- (BOOL)isPowerKeyCode:(uint8_t)code {
    return self.archive.machine == 1 ? (code == 0x44) : (code == 0x0F);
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
        [self initializeCoreImpl];
    } @finally {
        [_lock unlock];
    }
}

- (void)runTimeSlice:(size_t)milliseconds {
    [_lock lock];
    @try {
        [self runTimeSliceImpl:milliseconds];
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
    } @finally {
        [_lock unlock];
    }
}

- (void)setKey:(uint8_t)keyCode down:(BOOL)down {
    [_lock lock];
    @try {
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
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)copyLcdBuffer:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    if (outGreyMode) *outGreyMode = NO;
    // Main thread / drawRect: tryLock skips a frame rather than stalling UI
    // while the simulation thread holds the lock (~20 ms).
    if (![_lock tryLock]) return NO;
    @try {
        return [self copyLcdBufferImpl:buffer greyMode:outGreyMode];
    } @finally {
        [_lock unlock];
    }
}

- (void)loadState {
    [_lock lock];
    @try {
        // A loaded state carries the key-matrix snapshot; forget any pending
        // UI releases so they cannot clear keys that the state just restored.
        memset(_pendingKeyRelease, 0, sizeof(_pendingKeyRelease));
        [self loadStateImpl];
    } @finally {
        [_lock unlock];
    }
}

- (void)saveState {
    [_lock lock];
    @try {
        // Commit any held key to the core BEFORE serialising, otherwise the
        // save file captures a pressed matrix and the key stays stuck on load.
        [self flushPendingKeyReleases];
        [self saveStateImpl];
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)hasSavedState {
    return [self hasSavedStateImpl];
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
- (void)initializeCoreImpl { LWWQXMissingOverride(self, _cmd); }
- (void)runTimeSliceImpl:(size_t)milliseconds { LWWQXMissingOverride(self, _cmd); }
- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down { LWWQXMissingOverride(self, _cmd); }
- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    LWWQXMissingOverride(self, _cmd);
    return NO;
}
- (void)loadStateImpl { LWWQXMissingOverride(self, _cmd); }
- (void)saveStateImpl { LWWQXMissingOverride(self, _cmd); }
- (BOOL)hasSavedStateImpl {
    LWWQXMissingOverride(self, _cmd);
    return NO;
}
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    LWWQXMissingOverride(self, _cmd);
    return 0;
}
- (uint32_t)audioSampleRateImpl {
    LWWQXMissingOverride(self, _cmd);
    return 0;
}

@end
