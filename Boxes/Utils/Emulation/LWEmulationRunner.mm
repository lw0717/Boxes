//
//  LWEmulationRunner.mm
//  Boxes
//

#import "LWEmulationRunner.h"
#import "LWWQXMachineBackend.h"
#include <atomic>

static const unsigned long long kNoThreadExited = ~0ULL;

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
    // generation anyway so a thread cannot outlive its runner.
    [self stop];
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
    if (_running) return;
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
    if (!_running) return;
    _running = NO;
    _loopGeneration.fetch_add(1);
    [self waitForLoopThreadExit];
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
