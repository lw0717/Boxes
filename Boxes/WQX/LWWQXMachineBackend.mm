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

@interface LWWQXMachineBackend () {
    // The cores keep their state in process-global C++ objects, while the
    // simulation thread drives them and the main thread reads LCD/keyboard
    // state.  Serialize every core access here.  Audio is intentionally NOT
    // locked (the core's audio queue has its own mutex).
    NSRecursiveLock *_lock;
}
@property (nonatomic, strong, readwrite) LWWQXArchive *archive;
@end

@implementation LWWQXMachineBackend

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
    }
    return self;
}

// MARK: - Public template methods

- (BOOL)hasAudio {
    return [self hasAudioImpl];
}

- (void)initializeCore {
    [_lock lock];
    @try {
        [self initializeCoreImpl];
    } @finally {
        [_lock unlock];
    }
}

- (void)runTimeSlice:(size_t)milliseconds {
    [_lock lock];
    @try {
        [self runTimeSliceImpl:milliseconds];
    } @finally {
        [_lock unlock];
    }
}

- (void)setKey:(uint8_t)keyCode down:(BOOL)down {
    [_lock lock];
    @try {
        [self setKeyImpl:keyCode down:down];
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
        [self loadStateImpl];
    } @finally {
        [_lock unlock];
    }
}

- (void)saveState {
    [_lock lock];
    @try {
        [self saveStateImpl];
    } @finally {
        [_lock unlock];
    }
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
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    LWWQXMissingOverride(self, _cmd);
    return 0;
}
- (uint32_t)audioSampleRateImpl {
    LWWQXMissingOverride(self, _cmd);
    return 0;
}

@end
