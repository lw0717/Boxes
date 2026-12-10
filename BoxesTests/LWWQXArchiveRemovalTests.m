//
//  LWWQXArchiveRemovalTests.m
//  BoxesTests
//
//  Verifies archive deletion: config removal, private save/flash cleanup,
//  preservation of shared ROM-pool firmware, and shared-directory safety.
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXRomPool.h"
#import "LWFileTools.h"

@interface LWWQXArchiveRemovalTests : XCTestCase
@property (nonatomic, copy) NSString *base;
@property (nonatomic, copy) NSString *dirA;
@property (nonatomic, copy) NSString *dirB;
@property (nonatomic, strong) NSMutableArray<NSString *> *poolFilesToClean;
@property (nonatomic, strong) NSDictionary *originalArchives;
@end

@implementation LWWQXArchiveRemovalTests

- (void)setUp {
    [super setUp];
    self.base = [LWFileTools documentDirectoryPath];
    self.dirA = [NSString stringWithFormat:@"rm_test_a_%@", [NSUUID UUID].UUIDString];
    self.dirB = [NSString stringWithFormat:@"rm_test_b_%@", [NSUUID UUID].UUIDString];
    self.poolFilesToClean = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *d in @[self.dirA, self.dirB]) {
        [fm createDirectoryAtPath:[self.base stringByAppendingPathComponent:d]
      withIntermediateDirectories:YES attributes:nil error:nil];
    }
    // Isolate the singleton archive set so save() writes our own config.json.
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    self.originalArchives = [mgr.archives copy];
    [mgr setValue:[NSMutableDictionary dictionary] forKey:@"archives"];
}

- (void)tearDown {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *d in @[self.dirA, self.dirB]) {
        [fm removeItemAtPath:[self.base stringByAppendingPathComponent:d] error:nil];
    }
    NSString *pool = [self.base stringByAppendingPathComponent:[LWWQXRomPool poolDirectoryName]];
    for (NSString *name in self.poolFilesToClean) {
        [fm removeItemAtPath:[pool stringByAppendingPathComponent:name] error:nil];
    }
    [[NSFileManager defaultManager] removeItemAtPath:[self.base stringByAppendingPathComponent:@"config.json"] error:nil];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    [mgr setValue:[self.originalArchives mutableCopy] forKey:@"archives"];
    [super tearDown];
}

- (NSData *)dataWithMarker:(NSString *)marker {
    NSMutableData *data = [NSMutableData dataWithData:[@"REMOVE-TEST" dataUsingEncoding:NSUTF8StringEncoding]];
    [data appendData:[marker dataUsingEncoding:NSUTF8StringEncoding]];
    return [data copy];
}

- (void)testRemoveDeletesConfigAndPrivateFilesButKeepsPoolFirmware {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"todelete" directory:self.dirA];
    // Register a pooled ROM firmware; removal must NOT touch the pool file.
    NSString *poolName = [LWWQXRomPool registerRomData:[self dataWithMarker:@"FW"]
                                           originalName:@"obj_lu.bin"
                                              outCopied:NULL error:nil];
    XCTAssertNotNil(poolName);
    [self.poolFilesToClean addObject:poolName];
    [archive setPoolName:poolName forSlot:LWWQXRomSlotROM];
    [mgr addArchive:archive];

    // Create the private save/flash files that should be deleted.
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *privateRels = @[archive.statesPath, archive.autoStatesPath, archive.norFlashPath, archive.flsPath];
    for (NSString *rel in privateRels) {
        XCTAssertTrue([[self dataWithMarker:rel] writeToFile:[self.base stringByAppendingPathComponent:rel] atomically:YES]);
    }
    NSString *poolPath = [[self.base stringByAppendingPathComponent:[LWWQXRomPool poolDirectoryName]]
                          stringByAppendingPathComponent:poolName];

    XCTAssertTrue([mgr removeArchiveNamed:@"todelete"]);
    XCTAssertNil([mgr archiveWithName:@"todelete"]);
    for (NSString *rel in privateRels) {
        XCTAssertFalse([fm fileExistsAtPath:[self.base stringByAppendingPathComponent:rel]],
                       @"private file %@ should be deleted", rel);
    }
    XCTAssertTrue([fm fileExistsAtPath:poolPath], @"pooled firmware must survive archive deletion");
}

- (void)testRemoveKeepsDirectorySharedByAnotherArchive {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    LWWQXArchive *a1 = [[LWWQXArchive alloc] initWithName:@"one" directory:self.dirA];
    LWWQXArchive *a2 = [[LWWQXArchive alloc] initWithName:@"two" directory:self.dirA];
    [mgr addArchive:a1];
    [mgr addArchive:a2];
    // A private file of a2 that must remain (shared directory).
    NSString *a2state = [self.base stringByAppendingPathComponent:a2.statesPath];
    XCTAssertTrue([[self dataWithMarker:@"A2"] writeToFile:a2state atomically:YES]);

    XCTAssertTrue([mgr removeArchiveNamed:@"one"]);
    XCTAssertNil([mgr archiveWithName:@"one"]);
    XCTAssertNotNil([mgr archiveWithName:@"two"]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:a2state],
                  @"other archive's file in the shared directory must survive");
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self.base stringByAppendingPathComponent:self.dirA]],
                  @"shared directory must not be removed");
}

- (void)testRemoveMissingNameIsNoOp {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    XCTAssertTrue([mgr removeArchiveNamed:@"not-there"]);
}

@end
