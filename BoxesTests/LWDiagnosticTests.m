//
//  LWDiagnosticTests.m
//  BoxesTests
//
//  Covers the shared diagnostic log, LCD uniform-frame detection, firmware
//  fingerprints, three-machine diagnostic snapshots and export package safety.
//

#import <XCTest/XCTest.h>
#import "LWDiagnosticLog.h"
#import "LWDiagnosticExporter.h"
#import "LWFileTools.h"
#import "LWWQXArchive.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWWQXBackupManager.h"
#include <stdio.h>

/// Stubs presentation so the async share flow can be tested without invoking
/// the system share sheet.
@interface LWDiagnosticShareHostViewController : UIViewController
@property (nonatomic, strong) NSMutableArray<UIViewController *> *presentedStubs;
@end

@implementation LWDiagnosticShareHostViewController
- (instancetype)init {
    if (self = [super init]) {
        _presentedStubs = [NSMutableArray array];
    }
    return self;
}
- (void)presentViewController:(UIViewController *)viewControllerToPresent
                     animated:(BOOL)flag
                   completion:(void (^)(void))completion {
    [self.presentedStubs addObject:viewControllerToPresent];
    if (completion) completion();
}
@end

@interface LWDiagnosticTests : XCTestCase
@end

@implementation LWDiagnosticTests

- (void)setUp {
    [super setUp];
    [[LWDiagnosticLog sharedLog] flush];
}

- (void)testLogWritesStructuredLinesAndRotatesOversizedFile {
    LWDiagnosticLog *log = [LWDiagnosticLog sharedLog];
    [LWDiagnosticLog logTag:@"UNIT_TEST" message:@"marker=hello"];
    [log flush];

    NSString *content = [NSString stringWithContentsOfFile:log.logFilePath
                                                  encoding:NSUTF8StringEncoding error:nil];
    XCTAssertTrue([content containsString:@"| INFO | UNIT_TEST | marker=hello"],
                  @"diagnostic lines should be structured and written to disk");
    XCTAssertTrue([content containsString:@" | "]);

    // Force a rotation by writing past the size cap, then append a new line.
    NSMutableData *padding = [NSMutableData dataWithLength:LWDiagnosticLogMaxBytes + 1024];
    memset(padding.mutableBytes, 'x', padding.length);
    [padding appendData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [padding writeToFile:log.logFilePath atomically:YES];
    [log rotateIfNeeded];
    [LWDiagnosticLog logTag:@"UNIT_TEST" message:@"marker=afterRotate"];
    [log flush];

    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[log directoryPath]]);
    NSArray *paths = [log logFilePaths];
    XCTAssertTrue([paths containsObject:log.logFilePath]);
    NSString *after = [NSString stringWithContentsOfFile:log.logFilePath
                                                encoding:NSUTF8StringEncoding error:nil];
    XCTAssertTrue([after containsString:@"marker=afterRotate"]);
    XCTAssertLessThan([after lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                      LWDiagnosticLogMaxBytes);
}

- (void)testLCDBufferIsUniformForAllMachines {
    uint8_t bpp1[16];
    memset(bpp1, 0, sizeof(bpp1));
    XCTAssertTrue(LWLCDBufferIsUniform(bpp1, sizeof(bpp1), NO), @"all zero = uniform");
    memset(bpp1, 0xFF, sizeof(bpp1));
    XCTAssertTrue(LWLCDBufferIsUniform(bpp1, sizeof(bpp1), NO), @"all one = uniform");
    bpp1[5] ^= 0x01;
    XCTAssertFalse(LWLCDBufferIsUniform(bpp1, sizeof(bpp1), NO), @"one bit differs");

    uint8_t grey[16];
    memset(grey, 0x00, sizeof(grey));
    XCTAssertTrue(LWLCDBufferIsUniform(grey, sizeof(grey), YES), @"grey level 0 only");
    memset(grey, 0xFF, sizeof(grey));
    XCTAssertTrue(LWLCDBufferIsUniform(grey, sizeof(grey), YES), @"grey level 3 only");
    memset(grey, 0x55, sizeof(grey));
    XCTAssertTrue(LWLCDBufferIsUniform(grey, sizeof(grey), YES), @"grey level 1 only");
    grey[3] = 0x56;
    XCTAssertFalse(LWLCDBufferIsUniform(grey, sizeof(grey), YES));
    XCTAssertFalse(LWLCDBufferIsUniform(NULL, 0, NO));
}

- (void)testFirmwareEntryReportsPresenceSizeAndFingerprint {
    NSDictionary *missing = LWDiagFirmwareEntry(@"rom", @"lw_diag_missing_file.nor");
    XCTAssertFalse([missing[@"exists"] boolValue]);
    XCTAssertEqualObjects(missing[@"size"], @0);
    XCTAssertEqualObjects(missing[@"fingerprint"], @"");

    NSString *rel = @"lw_diag_probe.bin";
    NSString *abs = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:rel];
    NSData *payload = [@"boxes-diagnostic-probe" dataUsingEncoding:NSUTF8StringEncoding];
    [payload writeToFile:abs atomically:YES];
    NSDictionary *present = LWDiagFirmwareEntry(@"rom", rel);
    XCTAssertTrue([present[@"exists"] boolValue]);
    XCTAssertEqualObjects(present[@"size"], @(payload.length));
    XCTAssertGreaterThan([present[@"fingerprint"] length], 12);
    [[NSFileManager defaultManager] removeItemAtPath:abs error:nil];
}

- (void)testDiagnosticSnapshotWorksForAllThreeMachines {
    for (NSNumber *machine in @[@0, @1, @2]) {
        LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"diag_test" directory:@"nc1020"];
        archive.machine = machine.integerValue;
        LWWQXMachineBackend *backend = [LWWQXMachineBackend machineWithArchive:archive];
        NSDictionary *snapshot = [backend diagnosticSnapshot];
        XCTAssertNotNil(snapshot[@"machine"]);
        XCTAssertTrue([snapshot[@"firmware"] isKindOfClass:[NSArray class]]);
        XCTAssertTrue([snapshot[@"lcd"] isKindOfClass:[NSDictionary class]]);
        XCTAssertFalse([backend hasSuspectedBlankLCD]);
    }
}

- (void)testExportPackageIsSmallAndContainsNoRomDumps {
    NSError *error = nil;
    NSURL *zipURL = [LWDiagnosticExporter exportDiagnosticPackageWithError:&error];
    XCTAssertNotNil(zipURL, @"export should succeed: %@", error);
    if (!zipURL) return;

    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:zipURL.path error:nil];
    XCTAssertLessThan([attrs[NSFileSize] unsignedLongLongValue], 1024 * 1024,
                      @"diagnostic package must stay small (no ROM dumps)");

    NSString *extractDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"bx_diag_test_%@", [NSUUID UUID].UUIDString]];
    XCTAssertTrue([LWWQXBackupManager extractZipAtURL:zipURL
                                          toDirectory:[NSURL fileURLWithPath:extractDir]
                                                error:&error],
                  @"extract failed: %@", error.localizedDescription ?: @"(no error)");
    NSArray *files = [[NSFileManager defaultManager] subpathsOfDirectoryAtPath:extractDir error:nil];
    XCTAssertTrue([files containsObject:@"diagnostic_snapshot.json"]);
    XCTAssertTrue([files containsObject:@"boxes_diag.log"]);
    NSArray *firmwareExtensions = @[@"nor", @"nand", @"nand0", @"bin", @"fls", @"gam", @"dat"];
    for (NSString *file in files) {
        NSString *ext = file.pathExtension.lowercaseString;
        XCTAssertFalse([firmwareExtensions containsObject:ext],
                       @"diagnostic package must not include firmware: %@", file);
    }

    [[NSFileManager defaultManager] removeItemAtPath:extractDir error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:zipURL.path error:nil];
}

- (void)testDetailedDiagnosticsCapturesCorePrintfAndPersistsMode {
    BOOL previous = [LWDiagnosticLog detailedDiagnosticsEnabled];
    @try {
        [LWDiagnosticLog setDetailedDiagnosticsEnabled:YES];
        XCTAssertTrue([LWDiagnosticLog detailedDiagnosticsEnabled]);
        XCTAssertTrue([[NSUserDefaults standardUserDefaults] boolForKey:@"LWDetailedDiagnosticsEnabled"]);

        printf("LW_DIAG_CORE_CAPTURE_PROBE\n");
        fflush(stdout);

        XCTestExpectation *drained = [self expectationWithDescription:@"core capture drained"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [[LWDiagnosticLog sharedLog] flush];
            [drained fulfill];
        });
        [self waitForExpectationsWithTimeout:2.0 handler:nil];

        NSString *logText = [NSString stringWithContentsOfFile:[LWDiagnosticLog sharedLog].logFilePath
                                                      encoding:NSUTF8StringEncoding error:nil];
        XCTAssertTrue([logText containsString:@"| INFO | DIAG_MODE | detailed=1"]);
        XCTAssertTrue([logText containsString:@"LW_DIAG_CORE_CAPTURE_PROBE"],
                      @"core printf should be teed into the diagnostic log");
    } @finally {
        // Always restore stdout and the persisted mode, even on assertion failure.
        [LWDiagnosticLog setDetailedDiagnosticsEnabled:previous];
    }
    XCTAssertEqual([LWDiagnosticLog detailedDiagnosticsEnabled], previous);
}

- (void)testExportPackageEmbedsBackendSnapshot {
    NSDictionary *backend = @{
        @"machine": @"NC3000",
        @"probe": @{@"pc": @"0xC010"},
        @"lcd": @{@"blankSuspected": @YES},
    };
    NSError *error = nil;
    NSURL *zipURL = [LWDiagnosticExporter exportDiagnosticPackageWithBackendSnapshot:backend error:&error];
    XCTAssertNotNil(zipURL, @"export should succeed: %@", error);
    if (!zipURL) return;

    NSString *extractDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"bx_diag_backend_%@", [NSUUID UUID].UUIDString]];
    XCTAssertTrue([LWWQXBackupManager extractZipAtURL:zipURL
                                          toDirectory:[NSURL fileURLWithPath:extractDir]
                                                error:&error]);
    NSData *jsonData = [NSData dataWithContentsOfFile:
                        [extractDir stringByAppendingPathComponent:@"diagnostic_snapshot.json"]];
    NSDictionary *snapshot = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:&error];
    XCTAssertEqualObjects(snapshot[@"backend"][@"machine"], @"NC3000");
    XCTAssertEqualObjects(snapshot[@"backend"][@"probe"][@"pc"], @"0xC010");
    XCTAssertTrue([snapshot[@"backend"][@"lcd"][@"blankSuspected"] boolValue]);

    [[NSFileManager defaultManager] removeItemAtPath:extractDir error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:zipURL.path error:nil];
}

- (void)testExportKeepsOnlyLatestDiagnosticPackage {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *diagDir = [[LWDiagnosticLog sharedLog] directoryPath];
    NSError *error = nil;
    NSURL *first = [LWDiagnosticExporter exportDiagnosticPackageWithError:&error];
    XCTAssertNotNil(first, @"first export should succeed: %@", error);
    NSURL *second = [LWDiagnosticExporter exportDiagnosticPackageWithError:&error];
    XCTAssertNotNil(second, @"second export should succeed: %@", error);
    if (!second) return;

    NSMutableArray *packages = [NSMutableArray array];
    for (NSString *name in [fm contentsOfDirectoryAtPath:diagDir error:nil]) {
        if ([name hasPrefix:@"诊断包-"] && [name hasSuffix:@".zip"]) {
            [packages addObject:name];
        }
    }
    XCTAssertEqual(packages.count, 1, @"only the latest diagnostic package should remain");
    XCTAssertEqualObjects(packages.firstObject, second.lastPathComponent);
    XCTAssertFalse([fm fileExistsAtPath:first.path], @"older package should be pruned");
    [fm removeItemAtPath:second.path error:nil];
}

- (void)testShareIgnoresDoubleTapsAndReleasesGuard {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *diagDir = [[LWDiagnosticLog sharedLog] directoryPath];
    UIWindow *originalKeyWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            originalKeyWindow = ((UIWindowScene *)scene).keyWindow;
            break;
        }
    }
    LWDiagnosticShareHostViewController *hostVC = [[LWDiagnosticShareHostViewController alloc] init];
    UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    window.rootViewController = hostVC;
    [window makeKeyAndVisible];
    @try {
        [LWDiagnosticExporter shareDiagnosticPackageFromViewController:hostVC
                                                            sourceView:nil
                                                       backendSnapshot:nil];
        [LWDiagnosticExporter shareDiagnosticPackageFromViewController:hostVC
                                                            sourceView:nil
                                                       backendSnapshot:nil];

        XCTestExpectation *firstDone = [self expectationWithDescription:@"first share presented"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [firstDone fulfill];
        });
        [self waitForExpectationsWithTimeout:3.0 handler:nil];

        XCTAssertEqual(hostVC.presentedStubs.count, 1, @"double tap should present only once");
        XCTAssertTrue([hostVC.presentedStubs.firstObject isKindOfClass:[UIActivityViewController class]]);
        XCTAssertTrue(hostVC.view.userInteractionEnabled);
        NSUInteger packageCount = 0;
        for (NSString *name in [fm contentsOfDirectoryAtPath:diagDir error:nil]) {
            if ([name hasPrefix:@"诊断包-"] && [name hasSuffix:@".zip"]) packageCount++;
        }
        XCTAssertEqual(packageCount, 1, @"only one package should remain");

        // Guard must be released: a subsequent export succeeds.
        [hostVC.presentedStubs removeAllObjects];
        [LWDiagnosticExporter shareDiagnosticPackageFromViewController:hostVC
                                                            sourceView:nil
                                                       backendSnapshot:nil];
        XCTestExpectation *secondDone = [self expectationWithDescription:@"second share presented"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [secondDone fulfill];
        });
        [self waitForExpectationsWithTimeout:3.0 handler:nil];
        XCTAssertEqual(hostVC.presentedStubs.count, 1, @"guard should be released after presentation");
    } @finally {
        for (NSString *name in [fm contentsOfDirectoryAtPath:diagDir error:nil]) {
            if ([name hasPrefix:@"诊断包-"] && [name hasSuffix:@".zip"]) {
                [fm removeItemAtPath:[diagDir stringByAppendingPathComponent:name] error:nil];
            }
        }
        window.hidden = YES;
        [originalKeyWindow makeKeyAndVisible];
    }
}

- (void)testRuntimeProbeDictionaryAndSnapshotFields {
    LWRuntimeProbeData sample = {0};
    sample.pc = 0xC010;
    sample.ticks = 12345;
    sample.lcdAddr = 0x09C0;
    sample.lcdMask = 0x0FFF;
    sample.flags = 1u;
    NSDictionary *dict = LWDiagProbeDictionary(sample);
    XCTAssertEqualObjects(dict[@"pc"], @"0xC010");
    XCTAssertEqualObjects(dict[@"ticks"], @12345);
    XCTAssertEqualObjects(dict[@"lcdAddr"], @"0x09C0");
    XCTAssertEqualObjects(dict[@"lcdMask"], @"0x0FFF");
    XCTAssertTrue([dict[@"sleeping"] boolValue]);
    XCTAssertFalse([dict[@"shutdownRequested"] boolValue]);

    for (NSNumber *machine in @[@0, @1, @2]) {
        LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"diag_probe" directory:@"nc1020"];
        archive.machine = machine.integerValue;
        LWWQXMachineBackend *backend = [LWWQXMachineBackend machineWithArchive:archive];
        NSDictionary *snapshot = [backend diagnosticSnapshot];
        XCTAssertNotNil(snapshot[@"detailedDiagnostics"]);
        XCTAssertTrue([snapshot[@"probe"] isKindOfClass:[NSDictionary class]]);
        NSDictionary *probe = [backend runtimeProbeImpl];
        XCTAssertTrue([probe isKindOfClass:[NSDictionary class]]);
        XCTAssertNotNil(probe[@"pc"]);
    }
}

@end
