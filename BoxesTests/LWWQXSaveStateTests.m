//
//  LWWQXSaveStateTests.m
//  BoxesTests
//
//  Verifies the error-aware save/flash path used by the snapshot manager and
//  the small archive helpers behind its date display.
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWWQXRomPool.h"
#import "LWFileTools.h"
#include <string.h>

@interface LWWQXSnapshotFakeBackend : LWWQXMachineBackend
@property (nonatomic, assign) BOOL saveFails;
@property (nonatomic, assign) BOOL autoSaveFails;
@property (nonatomic, assign) BOOL flashFails;
@property (nonatomic, assign) BOOL loadedAuto;
@property (nonatomic, assign) NSUInteger manualSaveCount;
@end

@implementation LWWQXSnapshotFakeBackend
- (BOOL)hasAudioImpl { return NO; }
- (BOOL)isMachineSleepingImpl { return NO; }
- (void)initializeCoreImpl {}
- (void)runTimeSliceImpl:(size_t)milliseconds { (void)milliseconds; }
- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down { (void)keyCode; (void)down; }
- (void)loadStateImpl { self.loadedAuto = NO; }
- (void)loadAutoStateImpl { self.loadedAuto = YES; }
- (void)saveStateImpl { self.manualSaveCount++; }
- (void)saveStateAutoImpl {}
- (BOOL)hasSavedStateImpl { return YES; }
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames { (void)out; return frames; }
- (uint32_t)audioSampleRateImpl { return 44100; }
- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    (void)outGreyMode;
    memset(buffer, 0, 1600);
    return YES;
}

- (BOOL)saveStateImplWithError:(NSError **)error {
    if (self.saveFails) {
        if (error) *error = [NSError errorWithDomain:@"Test" code:1 userInfo:nil];
        return NO;
    }
    return [super saveStateImplWithError:error];
}
- (BOOL)saveStateAutoImplWithError:(NSError **)error {
    if (self.autoSaveFails) {
        if (error) *error = [NSError errorWithDomain:@"Test" code:2 userInfo:nil];
        return NO;
    }
    return [super saveStateAutoImplWithError:error];
}
- (BOOL)persistFlashImplWithError:(NSError **)error {
    if (self.flashFails) {
        if (error) *error = [NSError errorWithDomain:@"Test" code:3 userInfo:nil];
        return NO;
    }
    return YES;
}
@end

@interface LWWQXSaveStateTests : XCTestCase
@property (nonatomic, strong) LWWQXSnapshotFakeBackend *backend;
@end

@implementation LWWQXSaveStateTests

- (void)setUp {
    [super setUp];
    self.backend = [[LWWQXSnapshotFakeBackend alloc] initWithArchive:nil];
}

- (void)tearDown {
    self.backend = nil;
    [super tearDown];
}

- (void)testManualSaveReportsFailure {
    self.backend.saveFails = YES;
    NSError *error = nil;
    XCTAssertFalse([self.backend saveStateWithError:&error]);
    XCTAssertNotNil(error);
}

- (void)testManualSaveReportsSuccess {
    NSError *error = nil;
    XCTAssertTrue([self.backend saveStateWithError:&error]);
    XCTAssertNil(error);
    XCTAssertEqual(self.backend.manualSaveCount, 1);
}

- (void)testAutoSaveReportsFailure {
    self.backend.autoSaveFails = YES;
    NSError *error = nil;
    XCTAssertFalse([self.backend saveStateAutoWithError:&error]);
    XCTAssertNotNil(error);
}

- (void)testFlashPersistReportsFailure {
    self.backend.flashFails = YES;
    NSError *error = nil;
    XCTAssertFalse([self.backend persistFlashWithError:&error]);
    XCTAssertNotNil(error);
}

- (void)testLoadAutoStateUsesAutoHook {
    [self.backend loadAutoState];
    XCTAssertTrue(self.backend.loadedAuto);
}

@end

@interface LWWQXArchiveSnapshotPathTests : XCTestCase
@end

@implementation LWWQXArchiveSnapshotPathTests

- (void)testFlashOverlayPathIsStateSidecar {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    XCTAssertEqualObjects([archive flashOverlayPathForStatePath:archive.statesPath],
                          [archive.statesPath stringByAppendingString:@".flash"]);
    XCTAssertEqualObjects([archive flashOverlayPathForStatePath:archive.autoStatesPath],
                          [archive.autoStatesPath stringByAppendingString:@".flash"]);
}

- (void)testMigrationCopyIsIndependent {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"original" directory:@"mig_copy_test"];
    archive.machine = 1;
    LWWQXArchive *snapshot = [archive copyForMigration];
    [snapshot setPoolName:@"pool-name" forSlot:LWWQXRomSlotROM];
    snapshot.name = @"changed";

    XCTAssertNil([archive poolNameForSlot:LWWQXRomSlotROM]);
    XCTAssertEqualObjects(archive.name, @"original");
    XCTAssertEqualObjects([snapshot poolNameForSlot:LWWQXRomSlotROM], @"pool-name");
}

- (void)testStateDatesFollowFiles {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.directory = @"snapshot_date_test";
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *dir = [base stringByAppendingPathComponent:archive.directory];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *manual = [base stringByAppendingPathComponent:archive.statesPath];
    [@"snapshot" writeToFile:manual atomically:YES encoding:NSUTF8StringEncoding error:nil];

    XCTAssertNotNil(archive.manualStateDate);
    XCTAssertNil(archive.autoStateDate);

    [fm removeItemAtPath:manual error:nil];
    [fm removeItemAtPath:dir error:nil];
}

@end
