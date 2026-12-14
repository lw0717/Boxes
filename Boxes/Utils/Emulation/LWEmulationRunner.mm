//
//  LWEmulationRunner.mm
//  Boxes
//

#import "LWEmulationRunner.h"
#import "LWWQXMachineBackend.h"
#include <atomic>

NSNotificationName const LWEmulatorResumeNotification = @"LWEmulatorResumeNotification";
NSNotificationName const LWEmulatorSuspendNotification = @"LWEmulatorSuspendNotification";

static const unsigned long long kNoThreadExited = ~0ULL;

// The NC1020/NC3000 C++ cores are process-global.  Only one runner may drive
// them at a time.  A weak table tracks live runners; a global lock serialises
// start/stop across all instances so two simultaneous starts cannot both slip
// past the "stop the others" step and end up running concurrently.
static NSHashTable<LWEmulationRunner *> *sLiveRunners;
static NSLock *sRunnerArbitrationLock;

static void LWInitRunnerRegistry(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sLiveRunners = [NSHashTable weakObjectsHashTable];
        sRunnerArbitrationLock = [[NSLock alloc] init];
    });
}

@implementation LWEmulationRunner {
    LWWQXMachineBackend *_backend;
    void (^_redrawBlock)(void);

    NSThread *_thread;
    NSCondition *_exitCondition;
    // Main-thread-only bookkeeping.
    unsigned long long _threadGeneration;
    unsigned long long _threadExitedGeneration;
    BOOL _threadLaunched;
    BOOL _running;
    // Monotonic generation, bumped on every stop.  The loop thread reads the
    // atomic value so a rapid stop->start cannot leave a stale slice running
    // in parallel with the new thread.
    std::atomic<unsigned long long> _loopGeneration;
}

- (instancetype)initWithBackend:(LWWQXMachineBackend *)backend
                    redrawBlock:(void (^)(void))redrawBlock {
    if (self = [super init]) {
        _backend = backend;
        _redrawBlock = [redrawBlock copy];
        _exitCondition = [[NSCondition alloc] init];
        _threadGeneration = 0;
        _threadExitedGeneration = kNoThreadExited;
        _threadLaunched = NO;
        _running = NO;
        _loopGeneration.store(0);
    }
    return self;
}

- (void)dealloc {
    // Normally the owning view controller stops us first, but invalidate the
    // generation anyway so a thread cannot outlive its runner.  A runner that
    // never started has nothing to stop and no registry entry to remove.
    LWInitRunnerRegistry();
    [sRunnerArbitrationLock lock];
    [self stopNoArbitration];
    [sRunnerArbitrationLock unlock];
}

- (BOOL)isRunning {
    return _running;
}

- (void)waitForLoopThreadExit {
    if (!_threadLaunched) return;
    unsigned long long expected = _threadGeneration;
    [_exitCondition lock];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while ((_threadExitedGeneration == kNoThreadExited || _threadExitedGeneration < expected) &&
           [_exitCondition waitUntilDate:deadline]) {}
    BOOL exited = (_threadExitedGeneration != kNoThreadExited && _threadExitedGeneration >= expected);
    [_exitCondition unlock];
    if (!exited) NSLog(@"lw0717: simulation thread did not exit before restart");
    _threadLaunched = NO;
    _thread = nil;
}

- (void)start {
    LWInitRunnerRegistry();
    [sRunnerArbitrationLock lock];
    @try {
        if (_running) return;
        // Only one runner may drive the process-global emulator core.  Stop any
        // other live runner (e.g. a simulator page left on the nav stack) and
        // wait for its thread to exit before taking ownership.
        for (LWEmulationRunner *other in [sLiveRunners allObjects]) {
            if (other != self) [other stopNoArbitration];
        }
        [self startNoArbitration];
        [sLiveRunners addObject:self];
    } @finally {
        [sRunnerArbitrationLock unlock];
    }
}

// Caller holds sRunnerArbitrationLock.
- (void)startNoArbitration {
    [self waitForLoopThreadExit];
    _running = YES;

    unsigned long long generation = _loopGeneration.load();
    _threadGeneration = generation;
    _thread = [[NSThread alloc] initWithTarget:self
                                      selector:@selector(loopCallback:)
                                        object:@(generation)];
    // start/stop are main-thread calls and waitForLoopThreadExit briefly
    // blocks the main thread (User-interactive QoS).  Match the simulation
    // thread to that QoS so Xcode does not flag a priority inversion while
    // it waits for the slice to finish.
    _thread.qualityOfService = NSQualityOfServiceUserInteractive;
    [_thread start];
    _threadLaunched = YES;
}

- (void)stop {
    LWInitRunnerRegistry();
    [sRunnerArbitrationLock lock];
    @try {
        [self stopNoArbitration];
    } @finally {
        [sRunnerArbitrationLock unlock];
    }
}

// Caller holds sRunnerArbitrationLock (or is dealloc, where no other runner can
// be arbitrating against us).
- (void)stopNoArbitration {
    if (!_running) return;
    _running = NO;
    _loopGeneration.fetch_add(1);
    [self waitForLoopThreadExit];
    [sLiveRunners removeObject:self];
}

+ (void)stopAllActiveRunners {
    LWInitRunnerRegistry();
    [sRunnerArbitrationLock lock];
    @try {
        for (LWEmulationRunner *runner in [sLiveRunners allObjects]) {
            [runner stopNoArbitration];
        }
    } @finally {
        [sRunnerArbitrationLock unlock];
    }
}

- (void)loopCallback:(NSNumber *)generationArg {
    @autoreleasepool {
        unsigned long long generation = [generationArg unsignedLongLongValue];
        while (_loopGeneration.load() == generation) {
            [_backend runTimeSlice:20];
            if ([_backend hasLcdChanges] && _redrawBlock) {
                // Never block the simulation thread on the main thread.  The
                // generation check drops redraws queued by a stale thread.
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_loopGeneration.load() == generation) {
                        void (^block)(void) = self->_redrawBlock;
                        if (block) block();
                    }
                });
            }
            [NSThread sleepForTimeInterval:0.02];
        }

        [_exitCondition lock];
        // A stale thread may exit after a wait timeout.  Never let it rewind
        // the recorded exit generation of a newer thread.
        if (_threadExitedGeneration == kNoThreadExited || generation > _threadExitedGeneration) {
            _threadExitedGeneration = generation;
        }
        [_exitCondition signal];
        [_exitCondition unlock];
    }
}

@end
