//
//  LWWQXArchiveTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWFileTools.h"

@interface LWWQXArchiveTests : XCTestCase
@end

@implementation LWWQXArchiveTests

- (void)testPartialDictionaryKeepsDefaults {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithDictionary:@{@"name": @"partial"}];
    XCTAssertNotNil(archive);
    XCTAssertEqual(archive.machine, 0);
    XCTAssertEqualObjects(archive.romName, @"obj_lu.bin");
    XCTAssertEqualObjects(archive.nandName, @"nc3000.nand");
    XCTAssertEqualObjects(archive.dspFirmwareName, @"061.dat");
}

- (void)testNonDictionaryReturnsNil {
    XCTAssertNil([[LWWQXArchive alloc] initWithDictionary:(id)@"not-a-dictionary"]);
}

- (void)testWrongTypedFieldsKeepDefaults {
    NSDictionary *dict = @{
        @"name": @42,
        @"directory": [NSNull null],
        @"obj_rom": @7,
        @"machine": @"nc3000",
        @"speed_up": [NSNull null],
        @"muted": @[]
    };
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithDictionary:dict];
    XCTAssertNotNil(archive);
    XCTAssertEqualObjects(archive.directory, @"nc1020");
    XCTAssertEqualObjects(archive.romName, @"obj_lu.bin");
    XCTAssertEqual(archive.machine, 0);
    XCTAssertFalse(archive.speedUp);
    XCTAssertFalse(archive.muted);
}

- (void)testMachineAndOptionalFieldsRoundTrip {
    NSDictionary *dict = @{
        @"name": @"nc3000",
        @"directory": @"archive1",
        @"machine": @1,
        @"nand": @"custom.nand",
        @"nand0": @"custom.nand0",
        @"dsp": @"custom.061.dat",
        @"real_machine_display": @YES
    };
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithDictionary:dict];
    XCTAssertEqual(archive.machine, 1);
    XCTAssertEqualObjects(archive.nandName, @"custom.nand");
    XCTAssertEqualObjects(archive.nand0Name, @"custom.nand0");
    XCTAssertEqualObjects(archive.dspFirmwareName, @"custom.061.dat");
    XCTAssertTrue(archive.realMachineDisplay);

    NSDictionary *out = archive.toDictionary;
    XCTAssertEqualObjects(out[@"machine"], @1);
    XCTAssertEqualObjects(out[@"nand"], @"custom.nand");
    XCTAssertEqualObjects(out[@"real_machine_display"], @YES);
}

- (void)testLoadStateWarningMessageMentionsFlashForAllThreeMachines {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.machine = LWWQXMachineTypeUnknown;
    XCTAssertEqualObjects(archive.loadStateWarningMessage, @"当前未保存的进度将会丢失。");
    for (NSInteger machine = 0; machine <= 2; ++machine) {
        archive.machine = machine;
        XCTAssertEqualObjects(archive.loadStateWarningMessage,
                              @"当前未保存的进度将会丢失，机器内的闪存内容会一起恢复。");
    }
}

- (void)testMachineTypeRawValuesAndDisplayNames {
    XCTAssertEqual(LWWQXMachineTypeNC1020, 0);
    XCTAssertEqual(LWWQXMachineTypeNC3000, 1);
    XCTAssertEqual(LWWQXMachineTypeBK4980, 2);
    XCTAssertEqual(LWWQXMachineTypeUnknown, -1);
    XCTAssertEqualObjects(LWWQXMachineDisplayName(LWWQXMachineTypeNC1020), @"NC1020");
    XCTAssertEqualObjects(LWWQXMachineDisplayName(LWWQXMachineTypeNC3000), @"NC3000");
    XCTAssertEqualObjects(LWWQXMachineDisplayName(LWWQXMachineTypeBK4980), @"4980");
    XCTAssertEqualObjects(LWWQXMachineDisplayName(LWWQXMachineTypeUnknown), @"其他");
}

- (void)testLastOpenedDateRoundTripAndValidation {
    LWWQXArchive *fresh = [[LWWQXArchive alloc] initWithName:@"fresh" directory:@"dir"];
    XCTAssertNil(fresh.lastOpenedDate);
    XCTAssertNil(fresh.toDictionary[@"last_opened_at"]);

    fresh.lastOpenedDate = [NSDate dateWithTimeIntervalSince1970:1700000123.5];
    NSDictionary *dict = fresh.toDictionary;
    XCTAssertEqualObjects(dict[@"last_opened_at"], @1700000123.5);
    LWWQXArchive *restored = [[LWWQXArchive alloc] initWithDictionary:dict];
    XCTAssertEqualWithAccuracy(restored.lastOpenedDate.timeIntervalSince1970, 1700000123.5, 0.001);
    XCTAssertEqualWithAccuracy(restored.copyForMigration.lastOpenedDate.timeIntervalSince1970,
                               1700000123.5, 0.001);

    LWWQXArchive *wrongType = [[LWWQXArchive alloc] initWithDictionary:@{@"name": @"x", @"last_opened_at": @"bad"}];
    XCTAssertNil(wrongType.lastOpenedDate);
    LWWQXArchive *negative = [[LWWQXArchive alloc] initWithDictionary:@{@"name": @"x", @"last_opened_at": @(-5)}];
    XCTAssertNil(negative.lastOpenedDate);
}

- (void)testHasGamFileOnlyForBK4980WithExistingFile {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithDictionary:@{
        @"name": @"gam", @"machine": @2, @"gam": @"probe.gam"
    }];
    XCTAssertFalse(archive.hasGamFile);  // file not on disk yet

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *dir = [base stringByAppendingPathComponent:archive.directory];
    NSString *gamAbs = [base stringByAppendingPathComponent:archive.gamPath];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [@"gam" writeToFile:gamAbs atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertTrue(archive.hasGamFile);

    archive.machine = LWWQXMachineTypeNC1020;
    XCTAssertFalse(archive.hasGamFile);
    archive.machine = LWWQXMachineTypeBK4980;
    archive.gamName = nil;
    XCTAssertFalse(archive.hasGamFile);

    [fm removeItemAtPath:gamAbs error:nil];
    XCTAssertFalse(archive.hasGamFile);
    [fm removeItemAtPath:dir error:nil];
}

@end
