//
//  LWWQXArchiveManagerPersistenceTests.m
//  BoxesTests
//
//  Verifies config.json persistence and in-memory rollback on write failure
//  for add / update (including rename) / remove.
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWFileTools.h"

@interface LWWQXArchiveManagerPersistenceTests : XCTestCase
@property (nonatomic, copy) NSString *base;
@property (nonatomic, copy) NSString *testDir;
@property (nonatomic, copy) NSString *configPath;
@property (nonatomic, strong) NSDictionary *originalArchives;
@end

@implementation LWWQXArchiveManagerPersistenceTests

- (void)setUp {
    [super setUp];
    self.base = [LWFileTools documentDirectoryPath];
    self.testDir = [NSString stringWithFormat:@"persist_test_%@", [NSUUID UUID].UUIDString];
    self.configPath = [self.base stringByAppendingPathComponent:@"config.json"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[self.base stringByAppendingPathComponent:self.testDir]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    self.originalArchives = [mgr.archives copy];
    [mgr setValue:[NSMutableDictionary dictionary] forKey:@"archives"];
    [[NSFileManager defaultManager] removeItemAtPath:self.configPath error:nil];
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtPath:self.configPath error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:[self.base stringByAppendingPathComponent:self.testDir] error:nil];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    [mgr setValue:[self.originalArchives mutableCopy] forKey:@"archives"];
    [super tearDown];
}

- (LWWQXArchive *)makeArchiveNamed:(NSString *)name {
    return [[LWWQXArchive alloc] initWithName:name directory:self.testDir];
}

// Make config.json unwritable by putting a directory at that exact path.
- (void)blockConfigWrites {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:self.configPath error:nil];
    XCTAssertTrue([fm createDirectoryAtPath:self.configPath
                  withIntermediateDirectories:NO attributes:nil error:nil]);
}

- (void)testAddArchiveRollsBackWhenConfigWriteFails {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    LWWQXArchive *archive = [self makeArchiveNamed:@"rollback_add"];
    [self blockConfigWrites];

    XCTAssertFalse([mgr addArchive:archive]);
    XCTAssertNil([mgr archiveWithName:@"rollback_add"], @"failed add must not pollute memory");
}

- (void)testUpdateArchiveRenamesKeyAndPersists {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    LWWQXArchive *archive = [self makeArchiveNamed:@"old_name"];
    XCTAssertTrue([mgr addArchive:archive]);

    archive.name = @"new_name";
    XCTAssertTrue([mgr updateArchive:archive oldName:@"old_name"]);
    XCTAssertNil([mgr archiveWithName:@"old_name"]);
    XCTAssertEqual([mgr archiveWithName:@"new_name"], archive);

    [mgr reloadFromDisk];
    XCTAssertNil([mgr archiveWithName:@"old_name"], @"old key must not survive reload");
    XCTAssertNotNil([mgr archiveWithName:@"new_name"]);
}

- (void)testUpdateArchiveRollsBackRenameWhenConfigWriteFails {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    LWWQXArchive *archive = [self makeArchiveNamed:@"keep_me"];
    XCTAssertTrue([mgr addArchive:archive]);

    archive.name = @"renamed";
    [self blockConfigWrites];

    XCTAssertFalse([mgr updateArchive:archive oldName:@"keep_me"]);
    XCTAssertEqual([mgr archiveWithName:@"keep_me"], archive);
    XCTAssertNil([mgr archiveWithName:@"renamed"], @"failed rename must not leave a stale key");
    XCTAssertEqualObjects(archive.name, @"keep_me",
                          @"in-place rename must be rolled back with the dictionary key");
}

- (void)testUpdateArchiveRollsBackReplacementObjectWhenConfigWriteFails {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    LWWQXArchive *original = [self makeArchiveNamed:@"original"];
    XCTAssertTrue([mgr addArchive:original]);

    LWWQXArchive *replacement = [self makeArchiveNamed:@"replacement"];
    [self blockConfigWrites];

    XCTAssertFalse([mgr updateArchive:replacement oldName:@"original"]);
    XCTAssertEqual([mgr archiveWithName:@"original"], original);
    XCTAssertNil([mgr archiveWithName:@"replacement"]);
    XCTAssertEqualObjects(original.name, @"original", @"retained object's name must stay intact");
}

- (void)testRemoveArchiveRollsBackWhenConfigWriteFails {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    LWWQXArchive *archive = [self makeArchiveNamed:@"keep_on_disk"];
    XCTAssertTrue([mgr addArchive:archive]);
    NSString *stateAbs = [self.base stringByAppendingPathComponent:archive.statesPath];
    XCTAssertTrue([[@"STATE" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:stateAbs atomically:YES]);
    [self blockConfigWrites];

    XCTAssertFalse([mgr removeArchiveNamed:@"keep_on_disk"]);
    XCTAssertEqual([mgr archiveWithName:@"keep_on_disk"], archive);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:stateAbs],
                  @"save file must survive a failed config write");
}

@end
