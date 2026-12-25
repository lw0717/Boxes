//
//  LWWQXBackupManagerTests.m
//  BoxesTests
//
//  Round-trips the stored (uncompressed) zip container used by backup/restore
//  without touching the app's real Documents directory.
//

#import <XCTest/XCTest.h>
#import "../Boxes/Utils/Backup/LWWQXBackupManager.h"

@interface LWWQXBackupManagerTests : XCTestCase
@property (nonatomic, copy) NSString *scratch;
@end

@implementation LWWQXBackupManagerTests

- (void)setUp {
    [super setUp];
    self.scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"bx_backup_test_%@", [NSUUID UUID].UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:self.scratch
                              withIntermediateDirectories:YES attributes:nil error:nil];
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtPath:self.scratch error:nil];
    [super tearDown];
}

- (NSURL *)path:(NSString *)relative under:(NSString *)base {
    return [NSURL fileURLWithPath:[base stringByAppendingPathComponent:relative]];
}

- (void)testZipRoundTrip {
    NSString *source = [self.scratch stringByAppendingPathComponent:@"source"];
    NSString *output = [self.scratch stringByAppendingPathComponent:@"output"];
    NSURL *sourceURL = [NSURL fileURLWithPath:source];
    [[NSFileManager defaultManager] createDirectoryAtPath:[source stringByAppendingPathComponent:@"rom_pool"]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *config = [@"{\"demo\":\"ok\"}" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *rom = [NSMutableData dataWithData:[@"ROM-MARKER" dataUsingEncoding:NSUTF8StringEncoding]];
    XCTAssertTrue([config writeToURL:[self path:@"config.json" under:source] atomically:YES]);
    XCTAssertTrue([rom writeToURL:[self path:@"rom_pool/abc.bin" under:source] atomically:YES]);

    NSURL *zip = [self path:@"backup.zip" under:self.scratch];
    NSError *error = nil;
    XCTAssertTrue([LWWQXBackupManager createZipAtURL:zip fromDirectory:sourceURL error:&error], @"%@", error);
    XCTAssertTrue([LWWQXBackupManager extractZipAtURL:zip toDirectory:[NSURL fileURLWithPath:output] error:&error], @"%@", error);

    XCTAssertEqualObjects([NSData dataWithContentsOfURL:[self path:@"config.json" under:output]], config);
    XCTAssertEqualObjects([NSData dataWithContentsOfURL:[self path:@"rom_pool/abc.bin" under:output]], rom);
}

- (void)testHiddenFilesSkippedButPoolSlotSidecarsKept {
    NSString *source = [self.scratch stringByAppendingPathComponent:@"hidden_source"];
    NSString *output = [self.scratch stringByAppendingPathComponent:@"hidden_output"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[source stringByAppendingPathComponent:@"rom_pool"]
       withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *marker = [@"x" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *config = [@"{\"demo\":\"ok\"}" dataUsingEncoding:NSUTF8StringEncoding];
    for (NSString *relative in @[@"config.json", @"rom_pool/abc.bin",
                                 @"rom_pool/.deadbeef.slot", @"rom_pool/game.tmp",
                                 @".DS_Store", @"rom_pool/.DS_Store",
                                 @"rom_pool/archive_nc1020_auto.sts.tmp",
                                 @"rom_pool/archive_nc1020_auto.sts.nor.tmp"]) {
        NSData *payload = [relative isEqualToString:@"config.json"] ? config : marker;
        XCTAssertTrue([payload writeToURL:[self path:relative under:source] atomically:YES]);
    }

    NSError *error = nil;
    NSURL *zip = [self path:@"hidden.zip" under:self.scratch];
    XCTAssertTrue([LWWQXBackupManager createZipAtURL:zip fromDirectory:[NSURL fileURLWithPath:source]
                                               error:&error], @"%@", error);
    XCTAssertTrue([LWWQXBackupManager extractZipAtURL:zip toDirectory:[NSURL fileURLWithPath:output]
                                                error:&error], @"%@", error);

    for (NSString *relative in @[@"config.json", @"rom_pool/abc.bin",
                                 @"rom_pool/.deadbeef.slot", @"rom_pool/game.tmp"]) {
        XCTAssertTrue([fm fileExistsAtPath:[output stringByAppendingPathComponent:relative]],
                      @"%@ must survive backup/restore", relative);
    }
    for (NSString *relative in @[@".DS_Store", @"rom_pool/.DS_Store",
                                 @"rom_pool/archive_nc1020_auto.sts.tmp",
                                 @"rom_pool/archive_nc1020_auto.sts.nor.tmp"]) {
        XCTAssertFalse([fm fileExistsAtPath:[output stringByAppendingPathComponent:relative]],
                       @"%@ must be filtered out of backup", relative);
    }
}

- (void)testRejectsBackupWithoutConfig {
    NSString *source = [self.scratch stringByAppendingPathComponent:@"noconfig"];
    [[NSFileManager defaultManager] createDirectoryAtPath:source withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *marker = [@"data" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([marker writeToURL:[self path:@"stray.bin" under:source] atomically:YES]);

    NSURL *zip = [self path:@"bad.zip" under:self.scratch];
    NSError *error = nil;
    XCTAssertTrue([LWWQXBackupManager createZipAtURL:zip fromDirectory:[NSURL fileURLWithPath:source] error:&error]);
    XCTAssertFalse([LWWQXBackupManager extractZipAtURL:zip
                                           toDirectory:[NSURL fileURLWithPath:[self.scratch stringByAppendingPathComponent:@"bad_out"]]
                                                 error:&error]);
}

- (void)testRejectsCorruptZip {
    NSURL *zip = [self path:@"corrupt.zip" under:self.scratch];
    XCTAssertTrue([[@"not a zip file at all" dataUsingEncoding:NSUTF8StringEncoding]
                   writeToURL:zip atomically:YES]);
    NSError *error = nil;
    XCTAssertFalse([LWWQXBackupManager extractZipAtURL:zip
                                           toDirectory:[NSURL fileURLWithPath:[self.scratch stringByAppendingPathComponent:@"corrupt_out"]]
                                                 error:&error]);
    XCTAssertNotNil(error);
}

- (void)testRejectsTruncatedZip {
    NSString *source = [self.scratch stringByAppendingPathComponent:@"trunc_source"];
    [[NSFileManager defaultManager] createDirectoryAtPath:source
                              withIntermediateDirectories:YES attributes:nil error:nil];
    XCTAssertTrue([[@"{\"demo\":\"ok\"}" dataUsingEncoding:NSUTF8StringEncoding]
                   writeToURL:[self path:@"config.json" under:source] atomically:YES]);

    NSURL *zip = [self path:@"truncated.zip" under:self.scratch];
    NSError *error = nil;
    XCTAssertTrue([LWWQXBackupManager createZipAtURL:zip fromDirectory:[NSURL fileURLWithPath:source] error:&error]);
    NSData *full = [NSData dataWithContentsOfURL:zip];
    XCTAssertGreaterThan(full.length, 16);
    XCTAssertTrue([[full subdataWithRange:NSMakeRange(0, full.length - 16)] writeToURL:zip atomically:YES]);

    XCTAssertFalse([LWWQXBackupManager extractZipAtURL:zip
                                           toDirectory:[NSURL fileURLWithPath:[self.scratch stringByAppendingPathComponent:@"trunc_out"]]
                                                 error:&error]);
    XCTAssertNotNil(error);
}

#pragma mark - Hand-crafted stored zip for security checks

static void LWTestAppendU16(NSMutableData *data, uint16_t value) {
    uint8_t b[2] = {(uint8_t)(value & 0xff), (uint8_t)(value >> 8)};
    [data appendBytes:b length:2];
}

static void LWTestAppendU32(NSMutableData *data, uint32_t value) {
    uint8_t b[4] = {(uint8_t)(value & 0xff), (uint8_t)((value >> 8) & 0xff),
                    (uint8_t)((value >> 16) & 0xff), (uint8_t)((value >> 24) & 0xff)};
    [data appendBytes:b length:4];
}

static uint32_t LWTestCRC32(NSData *data) {
    const uint8_t *bytes = data.bytes;
    uint32_t crc = 0xFFFFFFFFu;
    for (NSUInteger i = 0; i < data.length; ++i) {
        crc ^= bytes[i];
        for (int k = 0; k < 8; ++k) {
            crc = (crc & 1) ? (0xEDB88320u ^ (crc >> 1)) : (crc >> 1);
        }
    }
    return crc ^ 0xFFFFFFFFu;
}

- (NSData *)storedZipWithName:(NSString *)name
                         data:(NSData *)data
                       method:(uint16_t)method
                  overrideCRC:(nullable NSNumber *)overrideCRC {
    NSData *nameData = [name dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t crc = overrideCRC ? overrideCRC.unsignedIntValue : LWTestCRC32(data);
    uint32_t size = (uint32_t)data.length;
    NSMutableData *zip = [NSMutableData data];

    LWTestAppendU32(zip, 0x04034b50);
    LWTestAppendU16(zip, 20);
    LWTestAppendU16(zip, 0x0800);
    LWTestAppendU16(zip, method);
    LWTestAppendU16(zip, 0);
    LWTestAppendU16(zip, 0x21);
    LWTestAppendU32(zip, crc);
    LWTestAppendU32(zip, size);
    LWTestAppendU32(zip, size);
    LWTestAppendU16(zip, (uint16_t)nameData.length);
    LWTestAppendU16(zip, 0);
    [zip appendData:nameData];
    [zip appendData:data];

    uint32_t centralOffset = (uint32_t)zip.length;
    LWTestAppendU32(zip, 0x02014b50);
    LWTestAppendU16(zip, 20);
    LWTestAppendU16(zip, 20);
    LWTestAppendU16(zip, 0x0800);
    LWTestAppendU16(zip, method);
    LWTestAppendU16(zip, 0);
    LWTestAppendU16(zip, 0x21);
    LWTestAppendU32(zip, crc);
    LWTestAppendU32(zip, size);
    LWTestAppendU32(zip, size);
    LWTestAppendU16(zip, (uint16_t)nameData.length);
    LWTestAppendU16(zip, 0);
    LWTestAppendU16(zip, 0);
    LWTestAppendU16(zip, 0);
    LWTestAppendU16(zip, 0);
    LWTestAppendU32(zip, 0);
    LWTestAppendU32(zip, 0);
    [zip appendData:nameData];

    uint32_t centralSize = (uint32_t)zip.length - centralOffset;
    LWTestAppendU32(zip, 0x06054b50);
    LWTestAppendU16(zip, 0);
    LWTestAppendU16(zip, 0);
    LWTestAppendU16(zip, 1);
    LWTestAppendU16(zip, 1);
    LWTestAppendU32(zip, centralSize);
    LWTestAppendU32(zip, centralOffset);
    LWTestAppendU16(zip, 0);
    return zip;
}

- (void)testRejectsPathTraversalEntry {
    NSData *config = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *zipData = [self storedZipWithName:@"../evil.bin" data:config method:0 overrideCRC:nil];
    NSURL *zip = [self path:@"traversal.zip" under:self.scratch];
    XCTAssertTrue([zipData writeToURL:zip atomically:YES]);

    NSError *error = nil;
    XCTAssertFalse([LWWQXBackupManager extractZipAtURL:zip
                                           toDirectory:[NSURL fileURLWithPath:[self.scratch stringByAppendingPathComponent:@"traversal_out"]]
                                                 error:&error]);
    XCTAssertNotNil(error);
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self.scratch stringByAppendingPathComponent:@"evil.bin"]]);
}

- (void)testRejectsCrcMismatch {
    NSData *config = [@"{\"demo\":\"ok\"}" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *zipData = [self storedZipWithName:@"config.json"
                                         data:config
                                       method:0
                                  overrideCRC:@(0xDEADBEEFu)];
    NSURL *zip = [self path:@"badcrc.zip" under:self.scratch];
    XCTAssertTrue([zipData writeToURL:zip atomically:YES]);

    NSError *error = nil;
    XCTAssertFalse([LWWQXBackupManager extractZipAtURL:zip
                                           toDirectory:[NSURL fileURLWithPath:[self.scratch stringByAppendingPathComponent:@"badcrc_out"]]
                                                 error:&error]);
    XCTAssertNotNil(error);
}

- (void)testRejectsDeflatedEntry {
    NSData *config = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *zipData = [self storedZipWithName:@"config.json" data:config method:8 overrideCRC:nil];
    NSURL *zip = [self path:@"deflated.zip" under:self.scratch];
    XCTAssertTrue([zipData writeToURL:zip atomically:YES]);

    NSError *error = nil;
    XCTAssertFalse([LWWQXBackupManager extractZipAtURL:zip
                                           toDirectory:[NSURL fileURLWithPath:[self.scratch stringByAppendingPathComponent:@"deflated_out"]]
                                                 error:&error]);
    XCTAssertNotNil(error);
}

@end
