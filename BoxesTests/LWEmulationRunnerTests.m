//
//  LWEmulationRunnerTests.m
//  BoxesTests
//
//  Verifies the shared emulation-thread lifecycle without loading any ROM or
//  C++ core: a fake backend drives the real LWEmulationRunner thread logic.
//

#import <XCTest/XCTest.h>
#import "LWEmulationRunner.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXMachineBackend+Subclassing.h"
#include <string.h>

@interface LWRunnerFakeBackend : LWWQXMachineBackend
@property (nonatomic, assign) NSInteger sliceCount;
@property (nonatomic, assign) BOOL flipLcd;
@end

@implementation LWRunnerFakeBackend
- (BOOL)hasAudioImpl { return NO; }
- (BOOL)isMachineSleepingImpl { return NO; }
- (void)initializeCoreImpl {}
- (void)runTimeSliceImpl:(size_t)milliseconds {
    (void)milliseconds;
    @synchronized (self) {
        self.sliceCount++;
        self.flipLcd = !self.flipLcd;
    }
}
- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down { (void)keyCode; (void)down; }
- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    (void)outGreyMode;
    BOOL flip;
    @synchronized (self) {
        flip = self.flipLcd;
    }
    memset(buffer, 0, 1600);
    buffer[0] = flip ? 0xFF : 0x00;
    return YES;
}
- (void)loadStateImpl {}
- (void)saveStateImpl {}
- (void)saveStateAutoImpl {}
- (BOOL)hasSavedStateImpl { return NO; }
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames { (void)out; return frames; }
- (uint32_t)audioSampleRateImpl { return 44100; }
@end

@interface LWEmulationRunnerTests : XCTestCase
@property (nonatomic, strong) NSMutableArray<LWEmulationRunner *> *runners;
@property (nonatomic, assign) NSInteger redrawCount;
@end

@implementation LWEmulationRunnerTests

- (void)setUp {
    [super setUp];
    self.runners = [NSMutableArray array];
    self.redrawCount = 0;
}

- (void)tearDown {
    [LWEmulationRunner stopAllActiveRunners];
    // Drain any main-queue redraw blocks queued by the stopped threads.
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    self.runners = nil;
    [super tearDown];
}

- (LWEmulationRunner *)makeRunnerWithBackend:(LWRunnerFakeBackend *)backend {
    __weak typeof(self) weakSelf = self;
    return [[LWEmulationRunner alloc] initWithBackend:backend redrawBlock:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        @synchronized (strongSelf) {
            strongSelf.redrawCount++;
        }
    }];
}

- (NSInteger)currentRedrawCount {
    @synchronized (self) {
        return self.redrawCount;
    }
}

- (void)testStartStopLifecycleDrivesSlicesAndHalts {
    LWRunnerFakeBackend *backend = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWEmulationRunner *runner = [self makeRunnerWithBackend:backend];
    [self.runners addObject:runner];

    XCTAssertFalse(runner.isRunning);
    [runner start];
    XCTAssertTrue(runner.isRunning);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
    XCTAssertGreaterThan(backend.sliceCount, 0);

    [runner stop];
    XCTAssertFalse(runner.isRunning);
    NSInteger stoppedSlices = backend.sliceCount;
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    XCTAssertEqual(backend.sliceCount, stoppedSlices, @"stopped thread must not run more slices");
}

- (void)testStartingAnotherRunnerStopsTheFirst {
    LWRunnerFakeBackend *backendA = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWRunnerFakeBackend *backendB = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWEmulationRunner *runnerA = [self makeRunnerWithBackend:backendA];
    LWEmulationRunner *runnerB = [self makeRunnerWithBackend:backendB];
    [self.runners addObjectsFromArray:@[runnerA, runnerB]];

    [runnerA start];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    XCTAssertTrue(runnerA.isRunning);

    [runnerB start];
    XCTAssertFalse(runnerA.isRunning, @"global core allows only one live runner");
    XCTAssertTrue(runnerB.isRunning);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    XCTAssertGreaterThan(backendB.sliceCount, 0);
}

- (void)testStopAllActiveRunnersStopsEveryRunner {
    LWRunnerFakeBackend *backendA = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWRunnerFakeBackend *backendB = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWEmulationRunner *runnerA = [self makeRunnerWithBackend:backendA];
    LWEmulationRunner *runnerB = [self makeRunnerWithBackend:backendB];
    [self.runners addObjectsFromArray:@[runnerA, runnerB]];

    [runnerA start];
    [runnerA stop];
    [runnerB start];
    [LWEmulationRunner stopAllActiveRunners];
    XCTAssertFalse(runnerA.isRunning);
    XCTAssertFalse(runnerB.isRunning);
}

- (void)testRedrawBlocksStopAfterStop {
    LWRunnerFakeBackend *backend = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWEmulationRunner *runner = [self makeRunnerWithBackend:backend];
    [self.runners addObject:runner];

    [runner start];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertGreaterThan([self currentRedrawCount], 0, @"dirty LCD should trigger redraws");

    [runner stop];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    NSInteger afterStop = [self currentRedrawCount];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
    XCTAssertEqual([self currentRedrawCount], afterStop, @"stale generation must drop queued redraws");
}

- (void)testStartAndStopAreIdempotent {
    LWRunnerFakeBackend *backend = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWEmulationRunner *runner = [self makeRunnerWithBackend:backend];
    [self.runners addObject:runner];

    [runner start];
    [runner start];
    [runner start];
    XCTAssertTrue(runner.isRunning);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    NSInteger slices = backend.sliceCount;
    XCTAssertGreaterThan(slices, 0);

    [runner stop];
    [runner stop];
    XCTAssertFalse(runner.isRunning);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    XCTAssertEqual(backend.sliceCount, slices, @"repeated stop must not leave a running thread");
}

- (void)testRapidStartStopCyclesDoNotLeakThreads {
    LWRunnerFakeBackend *backend = [[LWRunnerFakeBackend alloc] initWithArchive:nil];
    LWEmulationRunner *runner = [self makeRunnerWithBackend:backend];
    [self.runners addObject:runner];

    for (int i = 0; i < 20; ++i) {
        [runner start];
        XCTAssertTrue(runner.isRunning);
        [runner stop];
        XCTAssertFalse(runner.isRunning);
    }
    NSInteger slices = backend.sliceCount;
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    XCTAssertEqual(backend.sliceCount, slices, @"no thread may keep running after 20 start/stop cycles");
}

@end
