//
//  LWWQXRomPoolTests.m
//  BoxesTests
//
//  Tests for the global ROM pool: content-addressed dedup, per-archive
//  romPath resolution, and one-time migration of legacy private ROM copies.
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXRomPool.h"
#import "LWWQXRomPoolViewController.h"
#import "LWWQXPoolFilePickerViewController.h"
#import "LWFileTools.h"

/// Expose the VC's internal grouped lookup / delete helpers for testing.
@interface LWWQXRomPoolViewController (LWTesting)
- (nullable NSDictionary *)entryAtIndexPath:(NSIndexPath *)indexPath;
- (void)deleteUnreferencedRomNamed:(NSString *)name;
@end

/// Minimal delegate for picker tests that only inspect table rows.
@interface LWWQXPoolFilePickerTestDelegate : NSObject <LWWQXPoolFilePickerDelegate>
@end
@implementation LWWQXPoolFilePickerTestDelegate
- (void)poolFilePicker:(LWWQXPoolFilePickerViewController *)picker didPickPoolName:(NSString *)poolName {}
- (void)poolFilePickerDidRequestSystemFiles:(LWWQXPoolFilePickerViewController *)picker {}
@end

@interface LWWQXRomPoolTests : XCTestCase
@property (nonatomic, copy) NSString *base;
@property (nonatomic, strong) NSMutableArray<NSString *> *poolFilesToClean;
@property (nonatomic, copy) NSString *scratchDirName;
@end

@implementation LWWQXRomPoolTests

- (void)setUp {
    [super setUp];
    self.base = [LWFileTools documentDirectoryPath];
    self.poolFilesToClean = [NSMutableArray array];
    self.scratchDirName = [NSString stringWithFormat:@"rompool_test_%@", [NSUUID UUID].UUIDString];
    NSString *scratch = [self.base stringByAppendingPathComponent:self.scratchDirName];
    [[NSFileManager defaultManager] createDirectoryAtPath:scratch
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
}

- (void)tearDown {
    NSString *pool = [self.base stringByAppendingPathComponent:[LWWQXRomPool poolDirectoryName]];
    for (NSString *name in self.poolFilesToClean) {
        [[NSFileManager defaultManager] removeItemAtPath:[pool stringByAppendingPathComponent:name] error:nil];
        [[NSFileManager defaultManager] removeItemAtPath:
         [pool stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.slot", name]] error:nil];
    }
    NSString *scratch = [self.base stringByAppendingPathComponent:self.scratchDirName];
    [[NSFileManager defaultManager] removeItemAtPath:scratch error:nil];
    [super tearDown];
}

- (NSData *)romDataWithMarker:(NSString *)marker {
    NSMutableData *data = [NSMutableData data];
    [data appendData:[@"WQX-ROM-TEST" dataUsingEncoding:NSUTF8StringEncoding]];
    [data appendData:[marker dataUsingEncoding:NSUTF8StringEncoding]];
    while (data.length < 4096) [data appendData:[@"\0" dataUsingEncoding:NSUTF8StringEncoding]];
    return [data copy];
}

- (void)testRomPathFallsBackToPrivateDirectoryWithoutPoolName {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"legacy" directory:@"legacy_dir"];
    XCTAssertNil(archive.romPoolName);
    XCTAssertEqualObjects(archive.romPath, @"legacy_dir/obj_lu.bin");
}

- (void)testRomPathResolvesIntoPoolWhenPoolNameSet {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"pooled" directory:@"legacy_dir"];
    archive.romPoolName = @"abc123.bin";
    XCTAssertEqualObjects(archive.romPath, @"rom_pool/abc123.bin");
    // romName stays as metadata but no longer drives the resolved path.
    XCTAssertEqualObjects(archive.romName, @"obj_lu.bin");
}

- (void)testPoolNameRoundTripsThroughConfigDictionary {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"pooled" directory:@"d"];
    archive.romPoolName = @"deadbeef.nor";
    archive.machine = 1;
    NSDictionary *dict = archive.toDictionary;
    XCTAssertEqualObjects(dict[@"rom_pool"], @"deadbeef.nor");

    LWWQXArchive *restored = [[LWWQXArchive alloc] initWithDictionary:dict];
    XCTAssertEqualObjects(restored.romPoolName, @"deadbeef.nor");
    XCTAssertEqualObjects(restored.romPath, @"rom_pool/deadbeef.nor");
}

- (void)testLegacyConfigWithoutPoolNameKeepsDefaults {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithDictionary:@{@"name": @"old", @"directory": @"d"}];
    XCTAssertNil(archive.romPoolName);
    XCTAssertFalse([archive.toDictionary.allKeys containsObject:@"rom_pool"]);
}

- (void)testRegisterRomAtPathDeduplicatesByIdentity {
    NSString *source = [self.base stringByAppendingPathComponent:self.scratchDirName];
    source = [source stringByAppendingPathComponent:@"firmware.bin"];
    XCTAssertTrue([[self romDataWithMarker:@"PATH"] writeToFile:source atomically:YES]);

    NSError *error = nil;
    BOOL copiedFirst = NO;
    NSString *first = [LWWQXRomPool registerRomAtPath:source
                                         originalName:@"obj_lu.bin"
                                            outCopied:&copiedFirst
                                                error:&error];
    XCTAssertNotNil(first, @"register failed: %@", error);
    XCTAssertTrue(copiedFirst);
    [self.poolFilesToClean addObject:first];

    BOOL copiedSecond = YES;
    NSString *second = [LWWQXRomPool registerRomAtPath:source
                                          originalName:@"renamed.bin"
                                             outCopied:&copiedSecond
                                                 error:&error];
    XCTAssertEqualObjects(second, first);
    XCTAssertFalse(copiedSecond, @"second registration must be a dedup hit");
}

- (void)testIdenticalRomDeduplicatesToOnePoolFile {
    NSData *rom = [self romDataWithMarker:@"SAME"];
    NSError *error = nil;
    NSString *first = [LWWQXRomPool registerRomData:rom
                                        originalName:@"obj_lu.bin"
                                           outCopied:NULL
                                               error:&error];
    XCTAssertNotNil(first, @"register failed: %@", error);
    [self.poolFilesToClean addObject:first];

    BOOL copiedAgain = YES;
    NSString *second = [LWWQXRomPool registerRomData:rom
                                         originalName:@"renamed_copy.bin"
                                            outCopied:&copiedAgain
                                                error:&error];
    XCTAssertEqualObjects(second, first, @"identical bytes must map to one pool entry");
    XCTAssertFalse(copiedAgain, @"second registration must be a dedup hit");

    NSString *poolPath = [[self.base stringByAppendingPathComponent:[LWWQXRomPool poolDirectoryName]]
                          stringByAppendingPathComponent:first];
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:poolPath]);
    XCTAssertEqualObjects([LWWQXRomPool sha256OfData:rom], first.stringByDeletingPathExtension);
}

- (void)testDifferentRomsKeepSeparatePoolFilesAndExtension {
    NSError *error = nil;
    NSString *a = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"A"]
                                    originalName:@"nc3000.nor"
                                       outCopied:NULL
                                           error:&error];
    NSString *b = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"B"]
                                    originalName:@"nc3000.nor"
                                       outCopied:NULL
                                           error:&error];
    XCTAssertNotNil(a);
    XCTAssertNotNil(b);
    XCTAssertNotEqualObjects(a, b, @"different dumps must not collide");
    XCTAssertEqualObjects(a.pathExtension, @"nor", @"core relies on the .nor suffix");
    [self.poolFilesToClean addObjectsFromArray:@[a, b]];
}

- (void)testMigrationMovesPrivateRomIntoPoolAndIsIdempotent {
    // Arrange: a legacy archive whose ROM still lives in its private dir.
    NSData *rom = [self romDataWithMarker:@"LEGACY"];
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"legacy" directory:self.scratchDirName];
    NSString *privateRom = [self.base stringByAppendingPathComponent:archive.romPath];
    XCTAssertTrue([rom writeToFile:privateRom atomically:YES]);

    NSError *error = nil;
    BOOL changed = [LWWQXRomPool migrateArchivesToPool:@[archive] error:&error];
    XCTAssertTrue(changed, @"migration should report a change: %@", error);
    XCTAssertNotNil(archive.romPoolName);
    [self.poolFilesToClean addObject:archive.romPoolName];

    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:privateRom],
                   @"redundant private ROM must be removed after migration");
    NSString *poolPath = [self.base stringByAppendingPathComponent:archive.romPath];
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:poolPath]);

    // Second pass is a no-op: romPoolName already set.
    BOOL changedAgain = [LWWQXRomPool migrateArchivesToPool:@[archive] error:&error];
    XCTAssertFalse(changedAgain);
}

- (void)testPoolEntriesAnnotateReferences {
    NSError *error = nil;
    NSString *used = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"USED"]
                                       originalName:@"obj_lu.bin"
                                          outCopied:NULL
                                              error:&error];
    NSString *orphan = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"ORPHAN"]
                                         originalName:@"obj_lu.bin"
                                            outCopied:NULL
                                                error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[used, orphan]];

    // Point one archive at `used`; `orphan` stays unreferenced.
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"owner" directory:self.scratchDirName];
    archive.romPoolName = used;
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    NSMutableDictionary *saved = [mgr.archives mutableCopy] ?: [NSMutableDictionary dictionary];
    id previous = saved[archive.name];
    saved[archive.name] = archive;
    // Swap in a controlled archive set via KVC on the readwrite property.
    [mgr setValue:saved forKey:@"archives"];

    NSArray *entries = [LWWQXRomPool poolEntries];
    NSDictionary *usedEntry = nil, *orphanEntry = nil;
    for (NSDictionary *entry in entries) {
        if ([entry[@"name"] isEqualToString:used]) usedEntry = entry;
        if ([entry[@"name"] isEqualToString:orphan]) orphanEntry = entry;
    }
    XCTAssertNotNil(usedEntry);
    XCTAssertTrue([usedEntry[@"referenced"] boolValue]);
    XCTAssertEqual([usedEntry[@"refCount"] unsignedIntegerValue], 1);
    XCTAssertEqualObjects(usedEntry[@"archiveNames"], @[@"owner"]);
    XCTAssertNotNil(orphanEntry);
    XCTAssertFalse([orphanEntry[@"referenced"] boolValue]);
    XCTAssertEqual([orphanEntry[@"refCount"] unsignedIntegerValue], 0);

    // Restore manager state so other tests are unaffected.
    if (previous) saved[archive.name] = previous; else [saved removeObjectForKey:archive.name];
    [mgr setValue:saved forKey:@"archives"];
}

- (void)testPoolEntriesIgnoreInterruptedImportTempFiles {
    NSString *pool = [self.base stringByAppendingPathComponent:[LWWQXRomPool poolDirectoryName]];
    NSString *tempName = @".stale-import.tmp";
    NSString *tempPath = [pool stringByAppendingPathComponent:tempName];
    XCTAssertTrue([[self romDataWithMarker:@"STALE"] writeToFile:tempPath atomically:YES]);
    [self.poolFilesToClean addObject:tempName];

    NSArray *names = [[LWWQXRomPool poolEntries] valueForKey:@"name"];
    XCTAssertFalse([names containsObject:tempName],
                   @"interrupted-import temp files must not appear as pool entries");
}

- (void)testRemoveRejectsReferencedRomAndDeletesOrphan {
    NSError *error = nil;
    NSString *used = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"KEEP"]
                                       originalName:@"obj_lu.bin"
                                          outCopied:NULL
                                              error:&error];
    NSString *orphan = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"DROP"]
                                         originalName:@"obj_lu.bin"
                                            outCopied:NULL
                                                error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[used, orphan]];

    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"keeper" directory:self.scratchDirName];
    archive.romPoolName = used;
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    NSMutableDictionary *saved = [mgr.archives mutableCopy] ?: [NSMutableDictionary dictionary];
    id previous = saved[archive.name];
    saved[archive.name] = archive;
    [mgr setValue:saved forKey:@"archives"];

    // Referenced file must be refused, and must still exist.
    XCTAssertFalse([LWWQXRomPool removeUnreferencedRomNamed:used error:&error]);
    NSString *usedPath = [[self.base stringByAppendingPathComponent:[LWWQXRomPool poolDirectoryName]]
                          stringByAppendingPathComponent:used];
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:usedPath]);

    // Orphan is deletable; cleanup list entry is safe to keep (remove is idempotent).
    XCTAssertTrue([LWWQXRomPool removeUnreferencedRomNamed:orphan error:&error]);
    NSString *orphanPath = [[self.base stringByAppendingPathComponent:[LWWQXRomPool poolDirectoryName]]
                            stringByAppendingPathComponent:orphan];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:orphanPath]);

    if (previous) saved[archive.name] = previous; else [saved removeObjectForKey:archive.name];
    [mgr setValue:saved forKey:@"archives"];
}

- (void)testMigrationSharesOnePoolEntryAcrossArchivesWithIdenticalRom {
    NSData *rom = [self romDataWithMarker:@"SHARED"];
    LWWQXArchive *first = [[LWWQXArchive alloc] initWithName:@"one" directory:self.scratchDirName];
    LWWQXArchive *second = [[LWWQXArchive alloc] initWithName:@"two" directory:self.scratchDirName];
    // Both archives point at the same private ROM file (the shared-dir legacy layout).
    NSString *privateRom = [self.base stringByAppendingPathComponent:first.romPath];
    XCTAssertTrue([rom writeToFile:privateRom atomically:YES]);

    NSError *error = nil;
    BOOL changed = [LWWQXRomPool migrateArchivesToPool:@[first, second] error:&error];
    XCTAssertTrue(changed);
    XCTAssertNotNil(first.romPoolName);
    XCTAssertEqualObjects(first.romPoolName, second.romPoolName,
                          @"archives sharing a dump must end up on the same pool entry");
    [self.poolFilesToClean addObject:first.romPoolName];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:privateRom]);
}

#pragma mark - NC3000 multi-slot pooling

- (void)testNC3000MigrationPoolsAllFourFirmwareSlotsAndDeletesPrivateCopies {
    NSData *rom = [self romDataWithMarker:@"NC3K"];
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"nc3000" directory:self.scratchDirName];
    archive.machine = 1;
    // Write all four private firmware dumps.
    NSArray *privateRel = @[archive.romName, archive.nandName, archive.nand0Name, archive.dspFirmwareName];
    for (NSString *rel in privateRel) {
        NSString *path = [self.base stringByAppendingPathComponent:
                          [self.scratchDirName stringByAppendingPathComponent:rel]];
        XCTAssertTrue([rom writeToFile:path atomically:YES]);
    }

    NSError *error = nil;
    BOOL changed = [LWWQXRomPool migrateArchivesToPool:@[archive] error:&error];
    XCTAssertTrue(changed);
    NSArray *slots = @[LWWQXRomSlotROM, LWWQXRomSlotNAND, LWWQXRomSlotNAND0, LWWQXRomSlotDSP];
    for (NSString *slot in slots) {
        NSString *poolName = [archive poolNameForSlot:slot];
        XCTAssertNotNil(poolName, @"slot %@ should be pooled", slot);
        [self.poolFilesToClean addObject:poolName];
        NSString *path = [self.base stringByAppendingPathComponent:
                          [[LWWQXRomPool poolDirectoryName] stringByAppendingPathComponent:poolName]];
        XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:path]);
    }
    // All four dumps had identical bytes in this test, so they share one pool entry.
    XCTAssertEqual(archive.romPoolRefs.count, 4);
    for (NSString *rel in privateRel) {
        NSString *path = [self.base stringByAppendingPathComponent:
                          [self.scratchDirName stringByAppendingPathComponent:rel]];
        XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:path],
                       @"private firmware %@ should be removed after migration", rel);
    }
}

- (void)testNC3000PathGettersResolveEachSlotIntoPool {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"nc3000" directory:self.scratchDirName];
    archive.machine = 1;
    [archive setPoolName:@"r.nor" forSlot:LWWQXRomSlotROM];
    [archive setPoolName:@"n.nand" forSlot:LWWQXRomSlotNAND];
    [archive setPoolName:@"n0.nand0" forSlot:LWWQXRomSlotNAND0];
    [archive setPoolName:@"d.dat" forSlot:LWWQXRomSlotDSP];

    XCTAssertEqualObjects(archive.romPath, @"rom_pool/r.nor");
    XCTAssertEqualObjects(archive.nandPath, @"rom_pool/n.nand");
    XCTAssertEqualObjects(archive.nand0Path, @"rom_pool/n0.nand0");
    XCTAssertEqualObjects(archive.dspFirmwarePath, @"rom_pool/d.dat");
}

- (void)testMultiSlotPoolRefsRoundTripThroughConfig {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"nc3000" directory:@"d"];
    archive.machine = 1;
    [archive setPoolName:@"r.nor" forSlot:LWWQXRomSlotROM];
    [archive setPoolName:@"n.nand" forSlot:LWWQXRomSlotNAND];

    NSDictionary *dict = archive.toDictionary;
    XCTAssertEqualObjects(dict[@"rom_pool"], @"r.nor");  // legacy key kept
    XCTAssertEqualObjects(dict[@"rom_pool_refs"][LWWQXRomSlotNAND], @"n.nand");

    LWWQXArchive *restored = [[LWWQXArchive alloc] initWithDictionary:dict];
    XCTAssertEqualObjects([restored poolNameForSlot:LWWQXRomSlotROM], @"r.nor");
    XCTAssertEqualObjects([restored poolNameForSlot:LWWQXRomSlotNAND], @"n.nand");
    XCTAssertEqualObjects(restored.nandPath, @"rom_pool/n.nand");
}

- (void)testReferenceMapAndDeleteCoverEverySlot {
    NSError *error = nil;
    NSString *nand = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"NANDREF"]
                                      originalName:@"nc3000.nand"
                                         outCopied:NULL
                                             error:&error];
    [self.poolFilesToClean addObject:nand];

    // An archive references the NAND via its own slot (not the ROM slot).
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"nandOwner" directory:self.scratchDirName];
    archive.machine = 1;
    [archive setPoolName:nand forSlot:LWWQXRomSlotNAND];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    NSMutableDictionary *saved = [mgr.archives mutableCopy] ?: [NSMutableDictionary dictionary];
    id previous = saved[archive.name];
    saved[archive.name] = archive;
    [mgr setValue:saved forKey:@"archives"];

    // Referenced through a non-ROM slot must still be protected from deletion.
    XCTAssertFalse([LWWQXRomPool removeUnreferencedRomNamed:nand error:&error]);
    NSArray *entries = [LWWQXRomPool poolEntries];
    NSDictionary *nandEntry = nil;
    for (NSDictionary *entry in entries) {
        if ([entry[@"name"] isEqualToString:nand]) nandEntry = entry;
    }
    XCTAssertNotNil(nandEntry);
    XCTAssertTrue([nandEntry[@"referenced"] boolValue]);
    XCTAssertEqualObjects(nandEntry[@"archiveNames"], @[@"nandOwner"]);

    if (previous) saved[archive.name] = previous; else [saved removeObjectForKey:archive.name];
    [mgr setValue:saved forKey:@"archives"];
}

- (void)testPoolEntriesReportFirmwareKindBySlotThenExtension {
    NSError *error = nil;
    // Four different dumps -> four pool files, each imported into its own slot.
    NSString *rom = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"KIND-ROM"]
                                      originalName:@"nc3000.nor" outCopied:NULL error:&error];
    NSString *nand = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"KIND-NAND"]
                                       originalName:@"nc3000.nand" outCopied:NULL error:&error];
    NSString *nand0 = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"KIND-N0"]
                                        originalName:@"nc3000.nand0" outCopied:NULL error:&error];
    NSString *dsp = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"KIND-DSP"]
                                      originalName:@"061.dat" outCopied:NULL error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[rom, nand, nand0, dsp]];

    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"kindOwner" directory:self.scratchDirName];
    archive.machine = 1;
    [archive setPoolName:rom forSlot:LWWQXRomSlotROM];
    [archive setPoolName:nand forSlot:LWWQXRomSlotNAND];
    [archive setPoolName:nand0 forSlot:LWWQXRomSlotNAND0];
    [archive setPoolName:dsp forSlot:LWWQXRomSlotDSP];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    NSMutableDictionary *saved = [mgr.archives mutableCopy] ?: [NSMutableDictionary dictionary];
    id previous = saved[archive.name];
    saved[archive.name] = archive;
    [mgr setValue:saved forKey:@"archives"];

    NSMutableDictionary *byName = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in [LWWQXRomPool poolEntries]) byName[entry[@"name"]] = entry;
    XCTAssertEqualObjects(byName[rom][@"kind"], @"NOR 引导固件");
    XCTAssertEqualObjects(byName[nand][@"kind"], @"NAND 系统固件");
    XCTAssertEqualObjects(byName[nand0][@"kind"], @"NAND0 合成区");
    XCTAssertEqualObjects(byName[dsp][@"kind"], @"061 发音固件");

    if (previous) saved[archive.name] = previous; else [saved removeObjectForKey:archive.name];
    [mgr setValue:saved forKey:@"archives"];
}

- (void)testAvailableEntriesFilterBySlotExtension {
    NSError *error = nil;
    NSString *bin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SEL-BIN"]
                                      originalName:@"obj_lu.bin" outCopied:NULL error:&error];
    NSString *nor = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SEL-NOR"]
                                      originalName:@"nc3000.nor" outCopied:NULL error:&error];
    NSString *nand = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SEL-NAND"]
                                       originalName:@"nc3000.nand" outCopied:NULL error:&error];
    NSString *nand0 = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SEL-N0"]
                                        originalName:@"nc3000.nand0" outCopied:NULL error:&error];
    NSString *dat = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SEL-DAT"]
                                      originalName:@"061.dat" outCopied:NULL error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[bin, nor, nand, nand0, dat]];

    // The pool is shared with real archived ROMs (e.g. a user's 4980 dumps
    // named *.bin). Scope the assertions to just the files registered above
    // so unrelated on-disk entries cannot make this filtering test flaky.
    NSArray *(^namesOf)(NSArray *) = ^NSArray *(NSArray *entries) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *e in entries) {
            NSString *name = e[@"name"];
            if ([self.poolFilesToClean containsObject:name]) [names addObject:name];
        }
        return names;
    };
    // NC1020 ROM only offers .bin; NC3000 ROM only .nor.
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotROM machine:0]), @[bin]);
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotROM machine:1]), @[nor]);
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotNAND machine:1]), @[nand]);
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotNAND0 machine:1]), @[nand0]);
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotDSP machine:1]), @[dat]);
    // NC1020 has no NAND/DSP slots at all.
    XCTAssertEqual([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotNAND machine:0].count, 0);
    XCTAssertEqualObjects([LWWQXRomPool acceptedExtensionsForSlot:LWWQXRomSlotROM machine:0], @[@"bin"]);
}

- (void)testOrphanPoolFileKindFallsBackToExtension {
    NSError *error = nil;
    NSString *orphanNand = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"ORPHAN-KIND"]
                                             originalName:@"nc3000.nand" outCopied:NULL error:&error];
    [self.poolFilesToClean addObject:orphanNand];
    NSArray *entries = [LWWQXRomPool poolEntries];
    for (NSDictionary *entry in entries) {
        if ([entry[@"name"] isEqualToString:orphanNand]) {
            XCTAssertEqualObjects(entry[@"kind"], @"NAND 系统固件（未使用）");
            return;
        }
    }
    XCTFail(@"orphan pool entry not found");
}

- (void)testPoolEntriesReportMachineBySlotThenExtension {
    NSError *error = nil;
    NSString *bin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MACH-BIN"]
                                      originalName:@"obj_lu.bin" outCopied:NULL error:&error];
    NSString *nor = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MACH-NOR"]
                                      originalName:@"nc3000.nor" outCopied:NULL error:&error];
    NSString *nand = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MACH-NAND"]
                                       originalName:@"nc3000.nand" outCopied:NULL error:&error];
    NSString *dat = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MACH-DSP"]
                                      originalName:@"061.dat" outCopied:NULL error:&error];
    NSString *bk8 = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MACH-BK8"]
                                      originalName:@"8.BIN" outCopied:NULL error:&error];
    NSString *gam = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MACH-GAM"]
                                      originalName:@"save.gam" outCopied:NULL error:&error];
    NSString *other = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MACH-OTHER"]
                                        originalName:@"unknown.xyz" outCopied:NULL error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[bin, nor, nand, dat, bk8, gam, other]];

    // Two separate archives: one NC3000 and one BK4980, matching real data.
    LWWQXArchive *nc3000 = [[LWWQXArchive alloc] initWithName:@"machineOwnerNC3000" directory:self.scratchDirName];
    nc3000.machine = LWWQXMachineTypeNC3000;
    [nc3000 setPoolName:nor forSlot:LWWQXRomSlotROM];
    [nc3000 setPoolName:nand forSlot:LWWQXRomSlotNAND];
    [nc3000 setPoolName:dat forSlot:LWWQXRomSlotDSP];
    LWWQXArchive *bk4980 = [[LWWQXArchive alloc] initWithName:@"machineOwnerBK4980" directory:self.scratchDirName];
    bk4980.machine = LWWQXMachineTypeBK4980;
    [bk4980 setPoolName:bk8 forSlot:LWWQXRomSlotBK8];
    [bk4980 setPoolName:gam forSlot:LWWQXRomSlotGAM];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    NSMutableDictionary *saved = [mgr.archives mutableCopy] ?: [NSMutableDictionary dictionary];
    id previousNC3000 = saved[nc3000.name];
    id previousBK4980 = saved[bk4980.name];
    saved[nc3000.name] = nc3000;
    saved[bk4980.name] = bk4980;
    [mgr setValue:saved forKey:@"archives"];

    NSMutableDictionary<NSString *, NSNumber *> *machines = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in [LWWQXRomPool poolEntries]) machines[entry[@"name"]] = entry[@"machine"];
    XCTAssertEqualObjects(machines[bin], @(LWWQXMachineTypeNC1020));     // orphan .bin -> NC1020
    XCTAssertEqualObjects(machines[nor], @(LWWQXMachineTypeNC3000));     // NC3000 ROM slot
    XCTAssertEqualObjects(machines[nand], @(LWWQXMachineTypeNC3000));    // NC3000 NAND slot
    XCTAssertEqualObjects(machines[dat], @(LWWQXMachineTypeNC3000));     // NC3000 DSP slot
    XCTAssertEqualObjects(machines[bk8], @(LWWQXMachineTypeBK4980));     // 4980 BK8 slot
    XCTAssertEqualObjects(machines[gam], @(LWWQXMachineTypeBK4980));     // 4980 GAM slot
    XCTAssertEqualObjects(machines[other], @(LWWQXMachineTypeUnknown));  // unknown extension

    if (previousNC3000) saved[nc3000.name] = previousNC3000; else [saved removeObjectForKey:nc3000.name];
    if (previousBK4980) saved[bk4980.name] = previousBK4980; else [saved removeObjectForKey:bk4980.name];
    [mgr setValue:saved forKey:@"archives"];
}

- (void)testRomPoolViewControllerGroupsByModelWithModelSectionTitles {
    NSError *error = nil;
    NSString *bin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"UI-BIN"]
                                      originalName:@"obj_lu.bin" outCopied:NULL error:&error];
    NSString *nor = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"UI-NOR"]
                                      originalName:@"nc3000.nor" outCopied:NULL error:&error];
    NSString *gam = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"UI-GAM"]
                                      originalName:@"save.gam" outCopied:NULL error:&error];
    NSString *other = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"UI-OTHER"]
                                        originalName:@"unknown.xyz" outCopied:NULL error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[bin, nor, gam, other]];

    LWWQXRomPoolViewController *vc = [[LWWQXRomPoolViewController alloc] init];
    (void)vc.view;  // triggers viewDidLoad -> reloadEntries
    NSArray<NSString *> *titles = [vc valueForKey:@"sectionTitles"];
    NSArray<NSArray<NSDictionary *> *> *sections = [vc valueForKey:@"sections"];
    XCTAssertEqual(titles.count, sections.count);
    XCTAssertFalse([titles containsObject:@"共享的 ROM 文件（相同固件只存一份）"]);

    id<UITableViewDataSource> dataSource = (id<UITableViewDataSource>)vc;
    UITableView *tableView = [vc valueForKey:@"tableview"];
    XCTAssertEqual([dataSource numberOfSectionsInTableView:tableView], titles.count);
    NSMutableDictionary<NSString *, NSString *> *titleByName = [NSMutableDictionary dictionary];
    for (NSInteger s = 0; s < titles.count; s++) {
        XCTAssertEqualObjects([dataSource tableView:tableView titleForHeaderInSection:s], titles[s]);
        XCTAssertEqual([dataSource tableView:tableView numberOfRowsInSection:s], sections[s].count);
        for (NSDictionary *entry in sections[s]) titleByName[entry[@"name"]] = titles[s];
    }
    XCTAssertEqualObjects(titleByName[bin], @"NC1020");
    XCTAssertEqualObjects(titleByName[nor], @"NC3000");
    XCTAssertEqualObjects(titleByName[gam], @"4980");
    XCTAssertEqualObjects(titleByName[other], @"其他");

    NSString * (^cellTitleForEntry)(NSString *) = ^NSString *(NSString *name) {
        for (NSInteger s = 0; s < sections.count; s++) {
            for (NSInteger r = 0; r < sections[s].count; r++) {
                if ([sections[s][r][@"name"] isEqualToString:name]) {
                    NSIndexPath *ip = [NSIndexPath indexPathForRow:r inSection:s];
                    return [dataSource tableView:tableView cellForRowAtIndexPath:ip].textLabel.text ?: @"";
                }
            }
        }
        return nil;
    };
    XCTAssertTrue([cellTitleForEntry(bin) containsString:@"ROM 固件"]);
    XCTAssertTrue([cellTitleForEntry(nor) containsString:@"NOR 引导固件"]);
    XCTAssertTrue([cellTitleForEntry(gam) containsString:@"游戏资料 (.gam)"]);
    for (NSString *name in @[bin, nor, gam, other]) {
        NSString *text = cellTitleForEntry(name);
        // Only the kind part is checked: the 8-hex-char hash can contain "4980" by chance.
        NSRange hashRange = [text rangeOfString:@" (" options:NSLiteralSearch];
        NSString *kindPart = hashRange.location == NSNotFound
            ? text : [text substringToIndex:hashRange.location];
        XCTAssertFalse([kindPart containsString:@"NC1020"], @"%@", kindPart);
        XCTAssertFalse([kindPart containsString:@"NC3000"], @"%@", kindPart);
        XCTAssertFalse([kindPart containsString:@"4980"], @"%@", kindPart);
    }
}

- (void)testRomPoolViewControllerGroupedSwipeDeleteTargetsSelectedSection {
    NSError *error = nil;
    NSString *orphanBin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"DEL-BIN"]
                                            originalName:@"obj_lu.bin" outCopied:NULL error:&error];
    NSString *orphanNand = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"DEL-NAND"]
                                             originalName:@"nc3000.nand" outCopied:NULL error:&error];
    NSString *usedGam = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"DEL-GAM"]
                                          originalName:@"save.gam" outCopied:NULL error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[orphanBin, orphanNand, usedGam]];

    LWWQXArchive *owner = [[LWWQXArchive alloc] initWithName:@"deleteOwner" directory:self.scratchDirName];
    owner.machine = LWWQXMachineTypeBK4980;
    [owner setPoolName:usedGam forSlot:LWWQXRomSlotGAM];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    NSMutableDictionary *saved = [mgr.archives mutableCopy] ?: [NSMutableDictionary dictionary];
    id previous = saved[owner.name];
    saved[owner.name] = owner;
    [mgr setValue:saved forKey:@"archives"];

    LWWQXRomPoolViewController *vc = [[LWWQXRomPoolViewController alloc] init];
    (void)vc.view;
    NSArray<NSString *> *titles = [vc valueForKey:@"sectionTitles"];
    NSArray<NSArray<NSDictionary *> *> *sections = [vc valueForKey:@"sections"];
    XCTAssertTrue([titles containsObject:@"NC1020"]);
    XCTAssertTrue([titles containsObject:@"NC3000"]);
    XCTAssertTrue([titles containsObject:@"4980"]);

    NSIndexPath * (^pathForName)(NSString *) = ^NSIndexPath *(NSString *name) {
        for (NSInteger s = 0; s < sections.count; s++) {
            for (NSInteger r = 0; r < sections[s].count; r++) {
                if ([sections[s][r][@"name"] isEqualToString:name]) {
                    return [NSIndexPath indexPathForRow:r inSection:s];
                }
            }
        }
        return nil;
    };
    id<UITableViewDataSource, UITableViewDelegate> dataSource = (id)vc;
    UITableView *tableView = [vc valueForKey:@"tableview"];
    NSIndexPath *binPath = pathForName(orphanBin);
    NSIndexPath *nandPath = pathForName(orphanNand);
    NSIndexPath *gamPath = pathForName(usedGam);
    NSIndexPath *outOfRange = [NSIndexPath indexPathForRow:0 inSection:99];
    XCTAssertNotNil(binPath);
    XCTAssertNotNil(nandPath);
    XCTAssertNotNil(gamPath);
    XCTAssertEqualObjects([vc entryAtIndexPath:binPath][@"name"], orphanBin);
    XCTAssertEqualObjects([vc entryAtIndexPath:nandPath][@"name"], orphanNand);
    XCTAssertEqualObjects([vc entryAtIndexPath:gamPath][@"name"], usedGam);
    XCTAssertNil([vc entryAtIndexPath:outOfRange]);
    XCTAssertNotEqual(binPath.section, nandPath.section);

    XCTAssertEqual([dataSource tableView:tableView editingStyleForRowAtIndexPath:binPath],
                   UITableViewCellEditingStyleDelete);
    XCTAssertEqual([dataSource tableView:tableView editingStyleForRowAtIndexPath:nandPath],
                   UITableViewCellEditingStyleDelete);
    XCTAssertEqual([dataSource tableView:tableView editingStyleForRowAtIndexPath:gamPath],
                   UITableViewCellEditingStyleNone);
    XCTAssertEqual([dataSource tableView:tableView editingStyleForRowAtIndexPath:outOfRange],
                   UITableViewCellEditingStyleNone);
    // Referenced / out-of-range rows must not trigger a delete confirmation.
    [dataSource tableView:tableView commitEditingStyle:UITableViewCellEditingStyleDelete forRowAtIndexPath:gamPath];
    [dataSource tableView:tableView commitEditingStyle:UITableViewCellEditingStyleDelete forRowAtIndexPath:outOfRange];
    XCTAssertNil(vc.presentedViewController);

    // Deleting by the name resolved from the second section removes only that file.
    [vc deleteUnreferencedRomNamed:[vc entryAtIndexPath:nandPath][@"name"]];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:
                    [[LWWQXRomPool ensurePoolDirectory] stringByAppendingPathComponent:orphanNand]]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:
                   [[LWWQXRomPool ensurePoolDirectory] stringByAppendingPathComponent:orphanBin]]);
    NSMutableArray<NSString *> *remainingNames = [NSMutableArray array];
    for (NSArray<NSDictionary *> *group in [vc valueForKey:@"sections"]) {
        for (NSDictionary *entry in group) [remainingNames addObject:entry[@"name"]];
    }
    XCTAssertFalse([remainingNames containsObject:orphanNand]);
    XCTAssertTrue([remainingNames containsObject:orphanBin]);

    if (previous) saved[owner.name] = previous; else [saved removeObjectForKey:owner.name];
    [mgr setValue:saved forKey:@"archives"];
}

- (void)testPoolFilePickerShowsKindWithoutModelPrefix {
    NSError *error = nil;
    NSString *bin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"PICK-BIN"]
                                      originalName:@"obj_lu.bin" outCopied:NULL error:&error];
    NSString *gam = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"PICK-GAM"]
                                      originalName:@"save.gam" outCopied:NULL error:&error];
    NSString *other = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"PICK-OTHER"]
                                        originalName:@"unknown.xyz" outCopied:NULL error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[bin, gam, other]];

    NSString * (^pickerCellTitle)(LWWQXPoolFilePickerViewController *, NSString *) =
        ^NSString *(LWWQXPoolFilePickerViewController *picker, NSString *poolName) {
        id<UITableViewDataSource> source = (id)picker;
        UITableView *table = [picker valueForKey:@"tableview"];
        NSArray *entries = [picker valueForKey:@"entries"];
        for (NSInteger row = 0; row < [source tableView:table numberOfRowsInSection:0]; row++) {
            NSIndexPath *ip = [NSIndexPath indexPathForRow:row inSection:0];
            if ([entries[row][@"name"] isEqualToString:poolName]) {
                return [source tableView:table cellForRowAtIndexPath:ip].textLabel.text ?: @"";
            }
        }
        return nil;
    };

    LWWQXPoolFilePickerTestDelegate *delegate = [[LWWQXPoolFilePickerTestDelegate alloc] init];
    LWWQXPoolFilePickerViewController *binPicker =
        [[LWWQXPoolFilePickerViewController alloc] initWithSlot:LWWQXRomSlotROM
                                                         machine:LWWQXMachineTypeNC1020
                                                        delegate:delegate];
    (void)binPicker.view;
    XCTAssertTrue([pickerCellTitle(binPicker, bin) hasPrefix:@"ROM 固件"]);
    XCTAssertFalse([pickerCellTitle(binPicker, bin) containsString:@"NC1020 ·"]);
    XCTAssertNil(pickerCellTitle(binPicker, other));
    // An out-of-range section must not silently resolve to row 0.
    id<UITableViewDataSource> binSource = (id)binPicker;
    UITableView *binTable = [binPicker valueForKey:@"tableview"];
    NSString *badSectionTitle = [binSource tableView:binTable
                                cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]].textLabel.text;
    XCTAssertNotEqualObjects(badSectionTitle, pickerCellTitle(binPicker, bin));

    LWWQXPoolFilePickerViewController *gamPicker =
        [[LWWQXPoolFilePickerViewController alloc] initWithSlot:LWWQXRomSlotGAM
                                                         machine:LWWQXMachineTypeBK4980
                                                        delegate:delegate];
    (void)gamPicker.view;
    XCTAssertTrue([pickerCellTitle(gamPicker, gam) hasPrefix:@"游戏资料 (.gam)"]);
    XCTAssertFalse([pickerCellTitle(gamPicker, gam) containsString:@"4980 ·"]);
    XCTAssertNil(pickerCellTitle(gamPicker, other));
}

- (void)testOrphanBinUsesImportSlotSidecarForModel {
    NSError *error = nil;
    BOOL copied = NO;
    NSString *bk8 = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SIDECAR-BK8"]
                                      originalName:@"8.BIN"
                                             slot:LWWQXRomSlotBK8
                                        outCopied:&copied
                                            error:&error];
    NSString *bke = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SIDECAR-BKE"]
                                      originalName:@"E.BIN"
                                             slot:LWWQXRomSlotBKE
                                        outCopied:NULL
                                            error:&error];
    NSString *rom = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"SIDECAR-ROM"]
                                      originalName:@"obj_lu.bin"
                                             slot:LWWQXRomSlotROM
                                        outCopied:NULL
                                            error:&error];
    XCTAssertTrue(copied);
    [self.poolFilesToClean addObjectsFromArray:@[bk8, bke, rom]];

    NSString *poolDir = [LWWQXRomPool ensurePoolDirectory];
    NSString *bk8Sidecar = [NSString stringWithFormat:@".%@.slot", bk8];
    XCTAssertEqualObjects([NSString stringWithContentsOfFile:[poolDir stringByAppendingPathComponent:bk8Sidecar]
                                                    encoding:NSUTF8StringEncoding error:nil],
                          LWWQXRomSlotBK8);

    NSMutableDictionary<NSString *, NSDictionary *> *byName = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in [LWWQXRomPool poolEntries]) byName[entry[@"name"]] = entry;
    XCTAssertNil(byName[bk8Sidecar]);  // hidden sidecar must not surface as a pool entry
    XCTAssertEqualObjects(byName[bk8][@"machine"], @(LWWQXMachineTypeBK4980));
    XCTAssertEqualObjects(byName[bk8][@"kind"], @"8.BIN 字体 ROM（未使用）");
    XCTAssertEqualObjects(byName[bke][@"machine"], @(LWWQXMachineTypeBK4980));
    XCTAssertEqualObjects(byName[bke][@"kind"], @"E.BIN 系统 ROM（未使用）");
    XCTAssertEqualObjects(byName[rom][@"machine"], @(LWWQXMachineTypeNC1020));
    XCTAssertEqualObjects(byName[rom][@"kind"], @"ROM 固件（未使用）");

    // An archive reference outranks the import-time sidecar.
    LWWQXArchive *owner = [[LWWQXArchive alloc] initWithName:@"sidecarOwner" directory:self.scratchDirName];
    owner.machine = LWWQXMachineTypeNC1020;
    [owner setPoolName:bk8 forSlot:LWWQXRomSlotROM];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    NSMutableDictionary *saved = [mgr.archives mutableCopy] ?: [NSMutableDictionary dictionary];
    id previous = saved[owner.name];
    saved[owner.name] = owner;
    [mgr setValue:saved forKey:@"archives"];

    for (NSDictionary *entry in [LWWQXRomPool poolEntries]) {
        if ([entry[@"name"] isEqualToString:bk8]) {
            XCTAssertEqualObjects(entry[@"machine"], @(LWWQXMachineTypeNC1020));
            XCTAssertEqualObjects(entry[@"kind"], @"ROM 固件");
            XCTAssertTrue([entry[@"referenced"] boolValue]);
        }
    }
    if (previous) saved[owner.name] = previous; else [saved removeObjectForKey:owner.name];
    [mgr setValue:saved forKey:@"archives"];

    // Deleting an orphan cleans up its sidecar as well.
    XCTAssertTrue([LWWQXRomPool removeUnreferencedRomNamed:bke error:&error]);
    NSString *bkeSidecarPath = [poolDir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.slot", bke]];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:bkeSidecarPath]);
}

- (void)testRegisterRomAtPathRecordsSlotSidecar {
    NSString *source = [[self.base stringByAppendingPathComponent:self.scratchDirName]
                        stringByAppendingPathComponent:@"8.BIN"];
    XCTAssertTrue([[self romDataWithMarker:@"SIDECAR-FROM-PATH"] writeToFile:source atomically:YES]);
    NSError *error = nil;
    NSString *poolName = [LWWQXRomPool registerRomAtPath:source
                                             originalName:@"8.BIN"
                                                    slot:LWWQXRomSlotBK8
                                               outCopied:NULL
                                                   error:&error];
    [self.poolFilesToClean addObject:poolName];
    XCTAssertNotNil(poolName);

    NSString *poolDir = [LWWQXRomPool ensurePoolDirectory];
    NSString *sidecarPath = [poolDir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.slot", poolName]];
    XCTAssertEqualObjects([NSString stringWithContentsOfFile:sidecarPath
                                                    encoding:NSUTF8StringEncoding error:nil],
                          LWWQXRomSlotBK8);
    for (NSDictionary *entry in [LWWQXRomPool poolEntries]) {
        if ([entry[@"name"] isEqualToString:poolName]) {
            XCTAssertEqualObjects(entry[@"machine"], @(LWWQXMachineTypeBK4980));
            XCTAssertEqualObjects(entry[@"kind"], @"8.BIN 字体 ROM（未使用）");
            return;
        }
    }
    XCTFail(@"sidecar-backed pool entry not found");
}

- (void)testUppercaseExtensionAndWhitespaceSidecarAttributeCorrectModel {
    NSError *error = nil;
    NSString *norUpper = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"UPPER-NOR"]
                                           originalName:@"nc3000.NOR"
                                              outCopied:NULL
                                                  error:&error];
    NSString *bin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"WS-SIDECAR-BIN"]
                                      originalName:@"8.BIN"
                                             outCopied:NULL
                                                 error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[norUpper, bin]];
    XCTAssertEqualObjects(norUpper.pathExtension, @"NOR");
    NSString *sidecarText = [NSString stringWithFormat:@"%@\n", LWWQXRomSlotBK8];
    NSString *sidecarPath = [[LWWQXRomPool ensurePoolDirectory]
                             stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.slot", bin]];
    XCTAssertTrue([sidecarText writeToFile:sidecarPath
                                atomically:YES encoding:NSUTF8StringEncoding error:&error]);

    NSMutableDictionary<NSString *, NSDictionary *> *byName = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in [LWWQXRomPool poolEntries]) byName[entry[@"name"]] = entry;
    XCTAssertEqualObjects(byName[norUpper][@"machine"], @(LWWQXMachineTypeNC3000));
    XCTAssertEqualObjects(byName[norUpper][@"kind"], @"NOR 引导固件（未使用）");
    XCTAssertEqualObjects(byName[bin][@"machine"], @(LWWQXMachineTypeBK4980));
    XCTAssertEqualObjects(byName[bin][@"kind"], @"8.BIN 字体 ROM（未使用）");
}

- (void)testAvailableEntriesForSlotMatchesMachineNotJustExtension {
    NSError *error = nil;
    NSString *nc1020Bin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MATCH-NC1020"]
                                           originalName:@"obj_lu.bin"
                                                  slot:LWWQXRomSlotROM
                                              outCopied:NULL
                                                  error:&error];
    NSString *bk4980Bin = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MATCH-4980"]
                                           originalName:@"8.BIN"
                                                  slot:LWWQXRomSlotBK8
                                              outCopied:NULL
                                                  error:&error];
    NSString *bk4980E = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MATCH-4980-E"]
                                         originalName:@"E.BIN"
                                                slot:LWWQXRomSlotBKE
                                            outCopied:NULL
                                                error:&error];
    NSString *unknownExt = [LWWQXRomPool registerRomData:[self romDataWithMarker:@"MATCH-UNKNOWN"]
                                            originalName:@"firmware.xyz"
                                               outCopied:NULL
                                                   error:&error];
    [self.poolFilesToClean addObjectsFromArray:@[nc1020Bin, bk4980Bin, bk4980E, unknownExt]];

    NSArray *(^namesOf)(NSArray *) = ^NSArray *(NSArray *entries) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *e in entries) {
            NSString *name = e[@"name"];
            if ([self.poolFilesToClean containsObject:name]) [names addObject:name];
        }
        return names;
    };
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotROM
                                                                machine:LWWQXMachineTypeNC1020]),
                          @[nc1020Bin]);
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotBK8
                                                                machine:LWWQXMachineTypeBK4980]),
                          @[bk4980Bin]);
    // 8.BIN and E.BIN are both BK4980 .bin files; slot metadata must keep them
    // from being offered for the wrong picker row.
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotBKE
                                                                machine:LWWQXMachineTypeBK4980]),
                          @[bk4980E]);
    XCTAssertEqualObjects(namesOf([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotGAM
                                                                machine:LWWQXMachineTypeBK4980]),
                          @[]);
    XCTAssertEqual([LWWQXRomPool availableEntriesForSlot:LWWQXRomSlotROM
                                                 machine:LWWQXMachineTypeUnknown].count, 0);
    XCTAssertEqualObjects([LWWQXRomPool acceptedExtensionsForSlot:LWWQXRomSlotROM
                                                          machine:LWWQXMachineTypeUnknown], @[]);
}

- (void)testRemoveUnreferencedRomRejectsPathTraversalNames {
    NSString *sentinel = [[self.base stringByAppendingPathComponent:self.scratchDirName]
                          stringByAppendingPathComponent:@"sentinel.bin"];
    XCTAssertTrue([[@"sentinel" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:sentinel atomically:YES]);

    NSArray<NSString *> *badNames = @[
        @"..", @".", @".hidden.tmp", @".sentinel.bin.slot",
        @"rom_pool/../sentinel.bin", @"a/b.bin", @"a\\b.bin",
        [NSString stringWithFormat:@"../%@/sentinel.bin", self.scratchDirName],
    ];
    for (NSString *badName in badNames) {
        NSError *error = nil;
        XCTAssertFalse([LWWQXRomPool removeUnreferencedRomNamed:badName error:&error], @"%@", badName);
        XCTAssertEqual(error.code, 6, @"%@", badName);
    }
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:sentinel]);
}

@end
