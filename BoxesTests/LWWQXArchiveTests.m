//
//  LWWQXArchiveTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"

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

- (void)testLoadStateWarningMessageMentionsFlashOnlyForNC3000AndBK4980 {
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.machine = 0;
    XCTAssertEqualObjects(archive.loadStateWarningMessage, @"当前未保存的进度将会丢失。");
    archive.machine = 1;
    XCTAssertEqualObjects(archive.loadStateWarningMessage,
                          @"当前未保存的进度将会丢失，机器内的闪存内容会一起恢复。");
    archive.machine = 2;
    XCTAssertEqualObjects(archive.loadStateWarningMessage,
                          @"当前未保存的进度将会丢失，机器内的闪存内容会一起恢复。");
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

@end
