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
@property (nonatomic, assign) BOOL loadFails;
@property (nonatomic, assign) BOOL loadAutoFails;
@property (nonatomic, assign) BOOL loadedAuto;
@property (nonatomic, assign) NSUInteger manualSaveCount;
@property (nonatomic, copy, nullable) NSString *lastSavedPath;
@property (nonatomic, copy, nullable) NSString *lastLoadedPath;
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

- (BOOL)saveStateToRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    self.lastSavedPath = [relativeStatePath copy];
    self.manualSaveCount++;
    return YES;
}

- (void)loadStateFromRelativePathImpl:(NSString *)relativeStatePath {
    self.lastLoadedPath = [relativeStatePath copy];
    self.loadedAuto = NO;
}

- (BOOL)loadStateFromRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    if (self.loadFails) {
        if (error) *error = [NSError errorWithDomain:@"Test" code:4 userInfo:nil];
        return NO;
    }
    [self loadStateFromRelativePathImpl:relativeStatePath];
    return YES;
}

- (BOOL)loadAutoStateImplWithError:(NSError **)error {
    if (self.loadAutoFails) {
        if (error) *error = [NSError errorWithDomain:@"Test" code:5 userInfo:nil];
        return NO;
    }
    [self loadAutoStateImpl];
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

- (void)testLoadAutoStateUsesAutoHook {
    [self.backend loadAutoState];
    XCTAssertTrue(self.backend.loadedAuto);
}

- (void)testSaveAndLoadToRelativeSlotPath {
    NSError *error = nil;
    XCTAssertTrue([self.backend saveStateToRelativePath:@"archive1/slot2.sts" error:&error]);
    XCTAssertNil(error);
    XCTAssertEqualObjects(self.backend.lastSavedPath, @"archive1/slot2.sts");

    [self.backend loadStateFromRelativePath:@"archive1/slot2.sts"];
    XCTAssertEqualObjects(self.backend.lastLoadedPath, @"archive1/slot2.sts");
    XCTAssertFalse(self.backend.loadedAuto);
}

- (void)testRelativeSlotPathRejectsEmptyPath {
    NSError *error = nil;
    XCTAssertFalse([self.backend saveStateToRelativePath:@"" error:&error]);
    XCTAssertNotNil(error);
    [self.backend loadStateFromRelativePath:nil];
    XCTAssertNil(self.backend.lastLoadedPath);
    XCTAssertFalse([self.backend loadStateFromRelativePath:nil error:&error]);
    XCTAssertNotNil(error);
}

- (void)testLoadFailureReportsErrorAndDoesNotUpdatePath {
    self.backend.loadFails = YES;
    NSError *error = nil;
    XCTAssertFalse([self.backend loadStateFromRelativePath:@"archive1/slot1.sts" error:&error]);
    XCTAssertNotNil(error);
    XCTAssertNil(self.backend.lastLoadedPath);

    self.backend.loadAutoFails = YES;
    error = nil;
    XCTAssertFalse([self.backend loadAutoStateWithError:&error]);
    XCTAssertNotNil(error);
    XCTAssertFalse(self.backend.loadedAuto);
}

- (void)testHasActiveGamDefaultsToNO {
    XCTAssertFalse(self.backend.hasActiveGam);
}

- (void)testRealBackendsReportAutoSaveFailureMessage {
    // Nonexistent directory and uninitialized cores: every real backend must
    // fail with an AUTO-specific message, never "手动存档写入失败".
    NSString *missingDir = [@"bx_missing_save_dir_" stringByAppendingString:[NSUUID UUID].UUIDString];
    NSArray<NSNumber *> *types = @[@(LWWQXMachineTypeNC1020),
                                   @(LWWQXMachineTypeNC3000),
                                   @(LWWQXMachineTypeBK4980)];
    for (NSNumber *type in types) {
        LWWQXArchive *archive = [[LWWQXArchive alloc] init];
        archive.machine = (LWWQXMachineType)type.integerValue;
        archive.directory = missingDir;
        LWWQXMachineBackend *backend = [LWWQXMachineBackend machineWithArchive:archive];
        NSError *error = nil;
        XCTAssertFalse([backend saveStateAutoWithError:&error], "machine %@", type);
        XCTAssertNotNil(error, "machine %@", type);
        XCTAssertTrue([error.localizedDescription containsString:@"自动存档写入失败"],
                      "machine %@ got: %@", type, error.localizedDescription);
        XCTAssertFalse([error.localizedDescription containsString:@"手动存档写入失败"],
                       "machine %@ got: %@", type, error.localizedDescription);
    }

    // Restore the cores' global session paths to a normal Documents location
    // without touching files (a strict load of a missing file would log core
    // errors into the test output).
    for (NSNumber *type in @[@(LWWQXMachineTypeNC1020), @(LWWQXMachineTypeNC3000)]) {
        LWWQXArchive *archive = [[LWWQXArchive alloc] init];
        archive.machine = (LWWQXMachineType)type.integerValue;
        LWWQXMachineBackend *backend = [LWWQXMachineBackend machineWithArchive:archive];
        [backend syncSessionPathToAuto];
    }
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

- (void)testManualSlotsAreDistinctAndSlotZeroIsLegacy {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    XCTAssertEqual(LWWQXManualStateSlotCount, 3);
    XCTAssertEqualObjects([archive manualStatePathForSlot:0], archive.statesPath);
    NSMutableSet *paths = [NSMutableSet set];
    for (NSUInteger slot = 0; slot < LWWQXManualStateSlotCount; ++slot) {
        [paths addObject:[archive manualStatePathForSlot:slot]];
    }
    XCTAssertEqual(paths.count, LWWQXManualStateSlotCount);
    XCTAssertFalse([paths containsObject:archive.autoStatesPath]);
}

- (void)testSlotExistenceDateDeletionAndPrivatePaths {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.directory = @"snapshot_slot_test";
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *dir = [base stringByAppendingPathComponent:archive.directory];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *slot1 = [base stringByAppendingPathComponent:[archive manualStatePathForSlot:1]];
    NSString *slot1Flash = [archive flashOverlayPathForStatePath:[archive manualStatePathForSlot:1]];
    NSString *slot1FlashAbs = [base stringByAppendingPathComponent:slot1Flash];
    [@"slot1" writeToFile:slot1 atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"flash" writeToFile:slot1FlashAbs atomically:YES encoding:NSUTF8StringEncoding error:nil];

    XCTAssertTrue([archive hasManualStateForSlot:1]);
    XCTAssertFalse([archive hasManualStateForSlot:2]);
    XCTAssertNotNil([archive manualStateDateForSlot:1]);
    XCTAssertNil([archive manualStateDateForSlot:2]);
    NSArray *privatePaths = [archive allSnapshotRelativePaths];
    XCTAssertTrue([privatePaths containsObject:[archive manualStatePathForSlot:1]]);
    XCTAssertTrue([privatePaths containsObject:slot1Flash]);
    XCTAssertTrue([privatePaths containsObject:archive.autoStatesPath]);

    NSString *slot0 = [base stringByAppendingPathComponent:[archive manualStatePathForSlot:0]];
    NSString *slot0Flash = [archive flashOverlayPathForStatePath:[archive manualStatePathForSlot:0]];
    NSString *slot0FlashAbs = [base stringByAppendingPathComponent:slot0Flash];
    [@"slot0" writeToFile:slot0 atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"flash0" writeToFile:slot0FlashAbs atomically:YES encoding:NSUTF8StringEncoding error:nil];

    [archive deleteManualStateForSlot:1];
    XCTAssertFalse([archive hasManualStateForSlot:1]);
    XCTAssertFalse([fm fileExistsAtPath:slot1FlashAbs]);
    // Out-of-range slots resolve to nil and deletion must not touch slot 0.
    XCTAssertNil([archive manualStatePathForSlot:99]);
    XCTAssertFalse([archive hasManualStateForSlot:99]);
    XCTAssertNil([archive manualStateDateForSlot:99]);
    [archive deleteManualStateForSlot:99];
    XCTAssertTrue([archive hasManualStateForSlot:0]);
    XCTAssertTrue([fm fileExistsAtPath:slot0FlashAbs]);

    [fm removeItemAtPath:dir error:nil];
}

- (void)testNC1020NorSidecarsAreCleanedUp {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.machine = LWWQXMachineTypeNC1020;
    archive.directory = @"snapshot_nor_test";
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *dir = [base stringByAppendingPathComponent:archive.directory];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *slot1Nor = [[archive manualStatePathForSlot:1] stringByAppendingString:@".nor"];
    NSString *autoNor = [archive.autoStatesPath stringByAppendingString:@".nor"];
    XCTAssertTrue([[archive allSnapshotRelativePaths] containsObject:slot1Nor]);
    XCTAssertTrue([[archive allSnapshotRelativePaths] containsObject:autoNor]);

    [@"nor" writeToFile:[base stringByAppendingPathComponent:slot1Nor]
             atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"nor" writeToFile:[base stringByAppendingPathComponent:autoNor]
             atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [archive deleteManualStateForSlot:1];
    XCTAssertFalse([fm fileExistsAtPath:[base stringByAppendingPathComponent:slot1Nor]]);
    XCTAssertTrue([fm fileExistsAtPath:[base stringByAppendingPathComponent:autoNor]]);

    [fm removeItemAtPath:dir error:nil];
}

- (void)testOrphanSidecarDetectedAndCleanedUp {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.machine = LWWQXMachineTypeNC3000;
    archive.directory = @"snapshot_orphan_test";
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *dir = [base stringByAppendingPathComponent:archive.directory];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *stateRel = [archive manualStatePathForSlot:1];
    NSString *sidecarRel = [archive flashOverlayPathForStatePath:stateRel];
    XCTAssertFalse([archive hasManualSnapshotDataForSlot:1]);
    XCTAssertFalse([archive hasManualStateForSlot:1]);

    // State file was removed but its .flash sidecar survived: the list must
    // still see data so it can offer deletion, while refusing to load.
    [@"orphan" writeToFile:[base stringByAppendingPathComponent:sidecarRel]
                atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertFalse([archive hasManualStateForSlot:1]);
    XCTAssertTrue([archive hasManualSnapshotDataForSlot:1]);
    XCTAssertFalse([archive hasManualSnapshotDataForSlot:99]);

    [archive deleteManualStateForSlot:1];
    XCTAssertFalse([archive hasManualSnapshotDataForSlot:1]);
    XCTAssertFalse([fm fileExistsAtPath:[base stringByAppendingPathComponent:sidecarRel]]);

    [fm removeItemAtPath:dir error:nil];
}

- (void)testAutoOrphanSidecarDetectedAndCleanedUp {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.machine = LWWQXMachineTypeNC1020;
    archive.directory = @"snapshot_auto_orphan_test";
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *dir = [base stringByAppendingPathComponent:archive.directory];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *autoNorRel = [archive.autoStatesPath stringByAppendingString:@".nor"];
    NSString *manualNorRel = [[archive manualStatePathForSlot:1] stringByAppendingString:@".nor"];
    XCTAssertFalse([archive hasAutoState]);
    XCTAssertFalse([archive hasAutoSnapshotData]);

    // AUTO state was removed but its .nor sidecar survived: the list must see
    // the orphan so the user can delete it without wiping manual slots.
    [@"orphan" writeToFile:[base stringByAppendingPathComponent:autoNorRel]
                atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"manual" writeToFile:[base stringByAppendingPathComponent:manualNorRel]
                atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertFalse([archive hasAutoState]);
    XCTAssertTrue([archive hasAutoSnapshotData]);

    [archive deleteAutoSnapshot];
    XCTAssertFalse([archive hasAutoSnapshotData]);
    XCTAssertFalse([fm fileExistsAtPath:[base stringByAppendingPathComponent:autoNorRel]]);
    XCTAssertTrue([fm fileExistsAtPath:[base stringByAppendingPathComponent:manualNorRel]]);

    [fm removeItemAtPath:dir error:nil];
}

- (void)testRealBackendsRejectCorruptSnapshotsWithoutReportingSuccess {
    NSString *relDir = [@"bx_corrupt_load_" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *dir = [base stringByAppendingPathComponent:relDir];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    for (NSNumber *type in @[@(LWWQXMachineTypeNC1020), @(LWWQXMachineTypeNC3000)]) {
        LWWQXArchive *archive = [[LWWQXArchive alloc] init];
        archive.machine = (LWWQXMachineType)type.integerValue;
        archive.directory = relDir;
        NSString *slot1 = [archive manualStatePathForSlot:1];
        NSString *autoRel = archive.autoStatesPath;

        // Corrupt manual slot 1 (short garbage file).
        [@"bad" writeToFile:[base stringByAppendingPathComponent:slot1]
                 atomically:YES encoding:NSUTF8StringEncoding error:nil];
        // Corrupt AUTO state file.
        [@"also bad" writeToFile:[base stringByAppendingPathComponent:autoRel]
                      atomically:YES encoding:NSUTF8StringEncoding error:nil];

        LWWQXMachineBackend *backend = [LWWQXMachineBackend machineWithArchive:archive];
        NSError *error = nil;
        XCTAssertFalse([backend loadStateFromRelativePath:slot1 error:&error],
                       "machine %@ must not report corrupt manual load as success", type);
        XCTAssertNotNil(error, "machine %@", type);

        error = nil;
        XCTAssertFalse([backend loadAutoStateWithError:&error],
                       "machine %@ must not report corrupt auto load as success", type);
        XCTAssertNotNil(error, "machine %@", type);

        // Missing manual slot must also return NO rather than wiping RAM and returning YES.
        [fm removeItemAtPath:[base stringByAppendingPathComponent:slot1] error:nil];
        error = nil;
        XCTAssertFalse([backend loadStateFromRelativePath:slot1 error:&error], "machine %@", type);
        XCTAssertNotNil(error, "machine %@", type);
    }

    [fm removeItemAtPath:dir error:nil];

    // Restore session paths for NC1020/NC3000 to default AUTO slots.
    for (NSNumber *type in @[@(LWWQXMachineTypeNC1020), @(LWWQXMachineTypeNC3000)]) {
        LWWQXArchive *archive = [[LWWQXArchive alloc] init];
        archive.machine = (LWWQXMachineType)type.integerValue;
        LWWQXMachineBackend *backend = [LWWQXMachineBackend machineWithArchive:archive];
        [backend syncSessionPathToAuto];
    }
}

@end
