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

@end
