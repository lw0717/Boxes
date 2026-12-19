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
#import "LWFileTools.h"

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
    XCTAssertEqualObjects(byName[rom][@"kind"], @"NC3000 NOR 引导固件");
    XCTAssertEqualObjects(byName[nand][@"kind"], @"NC3000 NAND 系统固件");
    XCTAssertEqualObjects(byName[nand0][@"kind"], @"NC3000 NAND0 合成区");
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
            XCTAssertEqualObjects(entry[@"kind"], @"NC3000 NAND 系统固件（未使用）");
            return;
        }
    }
    XCTFail(@"orphan pool entry not found");
}

@end
