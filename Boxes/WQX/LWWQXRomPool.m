//
//  LWWQXRomPool.m
//  nc1020
//

#import "LWWQXRomPool.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWFileTools.h"
#import <CommonCrypto/CommonDigest.h>

NSString * const LWWQXRomSlotROM   = @"rom";
NSString * const LWWQXRomSlotNAND  = @"nand";
NSString * const LWWQXRomSlotNAND0 = @"nand0";
NSString * const LWWQXRomSlotDSP   = @"dsp";
NSString * const LWWQXRomSlotBK8   = @"bk8";
NSString * const LWWQXRomSlotBKE   = @"bkE";
NSString * const LWWQXRomSlotGAM   = @"gam";

// Intermediate files used by registerRomAtPath:.  They are hidden from the
// pool UI so a crash between copy and rename does not surface as an orphan
// "firmware" entry.
static NSString * const kRomPoolTempExtension = @"tmp";

/// Hidden sidecar recording which LWWQXRomSlot* a pool file was imported for.
/// Only consulted for orphan files (no archive references), so an unreferenced
/// 4980 8.BIN / E.BIN is not mistaken for an NC1020 ROM .bin.
static NSString *LWSlotSidecarName(NSString *poolName) {
    return [NSString stringWithFormat:@".%@.slot", poolName];
}

/// Pool file names must be plain, visible filenames inside rom_pool/, never
/// paths or hidden sidecar/temp files.  Guards pool reads/writes/deletes
/// against `..`, path separators and dotfiles.
static BOOL LWIsSafePoolFileName(NSString *name) {
    if (!name.length || [name hasPrefix:@"."]) return NO;
    if ([name rangeOfString:@"/"].location != NSNotFound) return NO;
    if ([name rangeOfString:@"\\"].location != NSNotFound) return NO;
    return YES;
}

static NSString *LWHexSHA256Digest(const unsigned char digest[CC_SHA256_DIGEST_LENGTH]) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return [hex copy];
}

@implementation LWWQXRomPool

+ (NSString *)poolDirectoryName {
    return @"rom_pool";
}

/// pool file name -> array of archive display names that reference it.
/// Every pool slot counts, so deleting a file referenced by any slot of any
/// archive is refused.
+ (NSDictionary<NSString *, NSArray<NSString *> *> *)referenceMapForArchives:(NSArray<LWWQXArchive *> *)archives {
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *map = [NSMutableDictionary dictionary];
    for (LWWQXArchive *archive in archives) {
        NSString *owner = archive.name.length ? archive.name : @"(未命名)";
        for (NSString *poolName in archive.romPoolRefs.allValues) {
            if (![poolName isKindOfClass:[NSString class]] || !poolName.length) continue;
            NSMutableArray *owners = map[poolName] ?: [NSMutableArray array];
            [owners addObject:owner];
            map[poolName] = owners;
        }
    }
    return map;
}

/// pool file name -> set of slots that reference it (an archive can reference
/// the same content from more than one slot, though rare in practice).
+ (NSDictionary<NSString *, NSSet<NSString *> *> *)slotMapForArchives:(NSArray<LWWQXArchive *> *)archives {
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *map = [NSMutableDictionary dictionary];
    for (LWWQXArchive *archive in archives) {
        for (NSString *slot in archive.romPoolRefs) {
            NSString *poolName = archive.romPoolRefs[slot];
            if (![poolName isKindOfClass:[NSString class]] || !poolName.length) continue;
            NSMutableSet *slots = map[poolName] ?: [NSMutableSet set];
            [slots addObject:slot];
            map[poolName] = slots;
        }
    }
    return map;
}

/// Base firmware type without the model name (which is carried by the
/// `machine` field / section header) or the "（未使用）" orphan marker.
/// The slot a file was imported for is the most reliable signal; files with
/// no slot information fall back to the extension captured at import time.
+ (NSString *)baseFirmwareKindForPoolName:(NSString *)name slots:(nullable NSSet<NSString *> *)slots {
    if ([slots containsObject:LWWQXRomSlotBK8]) return @"8.BIN 字体 ROM";
    if ([slots containsObject:LWWQXRomSlotBKE]) return @"E.BIN 系统 ROM";
    if ([slots containsObject:LWWQXRomSlotGAM]) return @"游戏资料 (.gam)";
    if ([slots containsObject:LWWQXRomSlotNAND]) return @"NAND 系统固件";
    if ([slots containsObject:LWWQXRomSlotNAND0]) return @"NAND0 合成区";
    if ([slots containsObject:LWWQXRomSlotDSP]) return @"061 发音固件";
    if ([slots containsObject:LWWQXRomSlotROM]) {
        return [name.pathExtension.lowercaseString isEqualToString:@"nor"]
            ? @"NOR 引导固件" : @"ROM 固件";
    }
    NSString *ext = name.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"bin"]) return @"ROM 固件";
    if ([ext isEqualToString:@"nor"]) return @"NOR 引导固件";
    if ([ext isEqualToString:@"nand"]) return @"NAND 系统固件";
    if ([ext isEqualToString:@"nand0"]) return @"NAND0 合成区";
    if ([ext isEqualToString:@"dat"]) return @"061 发音固件";
    if ([ext isEqualToString:@"gam"]) return @"游戏资料 (.gam)";
    return @"固件文件";
}

+ (NSString *)firmwareKindForPoolName:(NSString *)name
                                slots:(nullable NSSet<NSString *> *)slots
                           referenced:(BOOL)referenced {
    NSString *kind = [self baseFirmwareKindForPoolName:name slots:slots];
    return referenced ? kind : [NSString stringWithFormat:@"%@（未使用）", kind];
}

/// Emulator model that owns a pool file, mirroring baseFirmwareKindForPoolName.
/// Slots (archive refs, or import-time sidecar for orphans) take precedence
/// over the extension; files with no slot information fall back to extension.
+ (LWWQXMachineType)machineForPoolName:(NSString *)name slots:(nullable NSSet<NSString *> *)slots {
    if ([slots containsObject:LWWQXRomSlotBK8] ||
        [slots containsObject:LWWQXRomSlotBKE] ||
        [slots containsObject:LWWQXRomSlotGAM]) return LWWQXMachineTypeBK4980;
    if ([slots containsObject:LWWQXRomSlotNAND] ||
        [slots containsObject:LWWQXRomSlotNAND0] ||
        [slots containsObject:LWWQXRomSlotDSP]) return LWWQXMachineTypeNC3000;
    if ([slots containsObject:LWWQXRomSlotROM]) {
        return [name.pathExtension.lowercaseString isEqualToString:@"nor"]
            ? LWWQXMachineTypeNC3000 : LWWQXMachineTypeNC1020;
    }
    NSString *ext = name.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"bin"]) return LWWQXMachineTypeNC1020;
    if ([ext isEqualToString:@"nor"] || [ext isEqualToString:@"nand"] ||
        [ext isEqualToString:@"nand0"] || [ext isEqualToString:@"dat"]) return LWWQXMachineTypeNC3000;
    if ([ext isEqualToString:@"gam"]) return LWWQXMachineTypeBK4980;
    return LWWQXMachineTypeUnknown;
}

+ (NSArray<NSString *> *)acceptedExtensionsForSlot:(NSString *)slot machine:(LWWQXMachineType)machine {
    if (machine == LWWQXMachineTypeUnknown) return @[];
    if (machine == LWWQXMachineTypeBK4980) {  // two ROM dumps + optional .gam
        if ([slot isEqualToString:LWWQXRomSlotBK8]) return @[@"bin"];
        if ([slot isEqualToString:LWWQXRomSlotBKE]) return @[@"bin"];
        if ([slot isEqualToString:LWWQXRomSlotGAM]) return @[@"gam"];
        return @[];
    }
    if ([slot isEqualToString:LWWQXRomSlotROM]) {
        return machine == LWWQXMachineTypeNC3000 ? @[@"nor"] : @[@"bin"];
    }
    if (machine != LWWQXMachineTypeNC3000) return @[];  // NC1020 has no other poolable firmware slots
    if ([slot isEqualToString:LWWQXRomSlotNAND]) return @[@"nand"];
    if ([slot isEqualToString:LWWQXRomSlotNAND0]) return @[@"nand0"];
    if ([slot isEqualToString:LWWQXRomSlotDSP]) return @[@"dat"];
    return @[];
}

+ (NSArray<NSDictionary *> *)availableEntriesForSlot:(NSString *)slot machine:(LWWQXMachineType)machine {
    NSArray<NSString *> *exts = [self acceptedExtensionsForSlot:slot machine:machine];
    if (!exts.count) return @[];
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    for (NSDictionary *entry in [self poolEntries]) {
        NSString *ext = [entry[@"name"] pathExtension].lowercaseString;
        LWWQXMachineType entryMachine = (LWWQXMachineType)[entry[@"machine"] integerValue];
        if (entryMachine != machine || ![exts containsObject:ext]) continue;
        // A pool entry attributed to a specific slot must only be offered for
        // that slot: 4980 8.BIN and E.BIN are both BK4980 .bin files, so an
        // extension-only check would offer E.BIN for the 8.BIN picker (a
        // swapped pair can hang core init). Entries without slot metadata
        // (legacy orphans) still fall back to extension matching.
        NSSet<NSString *> *slots = entry[@"slots"];
        if (slots.count && ![slots containsObject:slot]) continue;
        [result addObject:entry];
    }
    return [result copy];
}

+ (NSString *)ensurePoolDirectory {
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *pool = [base stringByAppendingPathComponent:[self poolDirectoryName]];
    BOOL isDir = NO;
    if (![LWFileTools fileExistsAtPath:pool isDirectory:&isDir] || !isDir) {
        [LWFileTools createDirectoryAtPath:pool error:nil];
    }
    return pool;
}

+ (void)writeSlotSidecarForPoolName:(NSString *)poolName slot:(nullable NSString *)slot {
    if (!LWIsSafePoolFileName(poolName) || !slot.length) return;
    NSString *path = [[self ensurePoolDirectory] stringByAppendingPathComponent:LWSlotSidecarName(poolName)];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:path]) return;  // keep the first attribution
    NSError *error = nil;
    if (![slot writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        NSLog(@"lw0717: ROM pool slot sidecar write failed: %@", error);
    }
}

+ (nullable NSString *)slotFromSidecarForPoolName:(NSString *)poolName inDirectory:(NSString *)poolDir {
    if (!LWIsSafePoolFileName(poolName)) return nil;
    NSString *path = [poolDir stringByAppendingPathComponent:LWSlotSidecarName(poolName)];
    NSString *slot = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    slot = [slot stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return slot.length ? slot : nil;
}

+ (nullable NSString *)sha256OfData:(NSData *)data {
    if (!data) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    if (!CC_SHA256(data.bytes, (CC_LONG)data.length, digest)) return nil;
    return LWHexSHA256Digest(digest);
}

// Stream the dump instead of mapping/loading the whole file: NC3000 NAND
// images are tens of megabytes and several archives can be migrated at once.
+ (nullable NSString *)sha256OfFileAtPath:(NSString *)path {
    if (!path.length) return nil;
    FILE *file = fopen(path.fileSystemRepresentation, "rb");
    if (!file) return nil;

    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    unsigned char chunk[64 * 1024];
    size_t total = 0;
    BOOL failed = NO;
    while (1) {
        size_t read = fread(chunk, 1, sizeof(chunk), file);
        if (read > 0) {
            total += read;
            CC_SHA256_Update(&context, chunk, (CC_LONG)read);
        }
        if (read < sizeof(chunk)) {
            // A short read is either EOF or an error.  Stop immediately in
            // both cases instead of calling fread() again on an
            // indeterminate/error stream.
            if (ferror(file)) failed = YES;
            break;
        }
    }
    fclose(file);
    if (failed || total == 0) return nil;

    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return LWHexSHA256Digest(digest);
}

+ (nullable NSString *)registerRomData:(NSData *)data
                           originalName:(NSString *)originalName
                              outCopied:(nullable BOOL *)outCopied
                                  error:(NSError **)error {
    return [self registerRomData:data originalName:originalName slot:nil
                       outCopied:outCopied error:error];
}

+ (nullable NSString *)registerRomData:(NSData *)data
                           originalName:(NSString *)originalName
                                  slot:(nullable NSString *)slot
                              outCopied:(nullable BOOL *)outCopied
                                  error:(NSError **)error {
    if (outCopied) *outCopied = NO;
    if (!data.length) {
        if (error) *error = [NSError errorWithDomain:@"LWWQXRomPool" code:1
                                            userInfo:@{NSLocalizedDescriptionKey: @"empty ROM data"}];
        return nil;
    }
    NSString *hash = [self sha256OfData:data];
    if (!hash) {
        if (error) *error = [NSError errorWithDomain:@"LWWQXRomPool" code:3
                                            userInfo:@{NSLocalizedDescriptionKey: @"ROM hash failed"}];
        return nil;
    }
    NSString *ext = originalName.pathExtension.length ? originalName.pathExtension : @"bin";
    NSString *poolName = [NSString stringWithFormat:@"%@.%@", hash, ext];

    NSString *poolDir = [self ensurePoolDirectory];
    NSString *dst = [poolDir stringByAppendingPathComponent:poolName];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:dst]) {
        [self writeSlotSidecarForPoolName:poolName slot:slot];
        return poolName;  // identical dump already pooled — dedup hit
    }

    NSError *writeError = nil;
    BOOL copied = [data writeToFile:dst options:NSDataWritingAtomic error:&writeError];
    if (!copied) {
        if (![fm fileExistsAtPath:dst]) {
            NSLog(@"lw0717: ROM pool write failed: %@", writeError);
            if (error) *error = writeError;
            return nil;
        }
        // Another caller created the same content-addressed file first.
        // Report a dedup hit rather than claiming this call wrote it.
        copied = NO;
    }
    if (outCopied) *outCopied = copied;
    [self writeSlotSidecarForPoolName:poolName slot:slot];
    return poolName;
}

+ (nullable NSString *)registerRomAtPath:(NSString *)sourcePath
                              originalName:(NSString *)originalName
                                   outCopied:(nullable BOOL *)outCopied
                                       error:(NSError **)error {
    return [self registerRomAtPath:sourcePath originalName:originalName slot:nil
                         outCopied:outCopied error:error];
}

+ (nullable NSString *)registerRomAtPath:(NSString *)sourcePath
                              originalName:(NSString *)originalName
                                     slot:(nullable NSString *)slot
                                outCopied:(nullable BOOL *)outCopied
                                    error:(NSError **)error {
    if (outCopied) *outCopied = NO;
    if (!sourcePath.length) {
        if (error) *error = [NSError errorWithDomain:@"LWWQXRomPool" code:2
                                            userInfo:@{NSLocalizedDescriptionKey: @"ROM source not found"}];
        return nil;
    }
    NSString *hash = [self sha256OfFileAtPath:sourcePath];
    if (!hash) {
        if (error) *error = [NSError errorWithDomain:@"LWWQXRomPool" code:3
                                            userInfo:@{NSLocalizedDescriptionKey: @"ROM hash failed"}];
        return nil;
    }
    NSString *ext = originalName.pathExtension.length ? originalName.pathExtension : @"bin";
    NSString *poolName = [NSString stringWithFormat:@"%@.%@", hash, ext];

    NSString *poolDir = [self ensurePoolDirectory];
    NSString *dst = [poolDir stringByAppendingPathComponent:poolName];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:dst]) {
        [self writeSlotSidecarForPoolName:poolName slot:slot];
        return poolName;  // identical dump already pooled — dedup hit
    }

    // Copy to a unique temporary file first, then atomically move it into
    // place.  A direct copy can be interrupted and leave a half-written dump
    // at the final name; later calls would mistake it for a valid dedup hit.
    NSString *tmpName = [NSString stringWithFormat:@".%@.%@.%@",
                         poolName, [NSUUID UUID].UUIDString, kRomPoolTempExtension];
    NSString *tmpPath = [poolDir stringByAppendingPathComponent:tmpName];
    NSError *copyError = nil;
    if (![fm copyItemAtPath:sourcePath toPath:tmpPath error:&copyError]) {
        [fm removeItemAtPath:tmpPath error:nil];
        if ([fm fileExistsAtPath:dst]) {
            // Another caller won the race; the final file is already there.
            [self writeSlotSidecarForPoolName:poolName slot:slot];
            return poolName;
        }
        NSLog(@"lw0717: ROM pool copy failed: %@", copyError);
        if (error) *error = copyError;
        return nil;
    }

    NSError *moveError = nil;
    if (![fm moveItemAtPath:tmpPath toPath:dst error:&moveError]) {
        [fm removeItemAtPath:tmpPath error:nil];
        if ([fm fileExistsAtPath:dst]) {
            // Same race after hashing/copying: treat as a dedup hit.
            [self writeSlotSidecarForPoolName:poolName slot:slot];
            return poolName;
        }
        NSLog(@"lw0717: ROM pool move failed: %@", moveError);
        if (error) *error = moveError;
        return nil;
    }

    if (outCopied) *outCopied = YES;
    [self writeSlotSidecarForPoolName:poolName slot:slot];
    return poolName;
}

/// Slots eligible for pooling per machine, mapped to the archive's private
/// file-name property.  NC3000's writable state/flash files are excluded.
+ (NSDictionary<NSString *, NSString *> *)poolablePrivateNamesForArchive:(LWWQXArchive *)archive {
    if (archive.machine == LWWQXMachineTypeNC3000) {
        return @{
            LWWQXRomSlotROM: archive.romName ?: @"",
            LWWQXRomSlotNAND: archive.nandName ?: @"",
            LWWQXRomSlotNAND0: archive.nand0Name ?: @"",
            LWWQXRomSlotDSP: archive.dspFirmwareName ?: @"",
        };
    }
    if (archive.machine == LWWQXMachineTypeBK4980) {
        // BBK4980 firmware is imported straight into the pool; no private
        // copies to migrate. Returning the gam slot would mislabel .gam as a
        // private ROM, so use an empty map.
        return @{};
    }
    // NC1020: only the immutable ROM is shared; fls/NOR-RAM/states stay private.
    return @{ LWWQXRomSlotROM: archive.romName ?: @"" };
}

+ (BOOL)migrateArchivesToPool:(NSArray<LWWQXArchive *> *)archives error:(NSError **)error {
    NSArray<NSString *> *redundant = nil;
    BOOL changed = [self migrateArchivesToPool:archives
                                         error:error
                           redundantPrivatePaths:&redundant];
    [self removeMigratedPrivatePaths:redundant];
    return changed;
}

+ (BOOL)migrateArchivesToPool:(NSArray<LWWQXArchive *> *)archives
                        error:(NSError **)error
          redundantPrivatePaths:(NSArray<NSString *> * _Nullable __autoreleasing * _Nullable)outPrivatePaths {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [LWFileTools documentDirectoryPath];
    // A private firmware file can be referenced by more than one legacy
    // archive (old copies used a shared directory).  Only report it as
    // redundant once every archive that pointed at it has been migrated.
    NSMutableDictionary<NSString *, NSNumber *> *refCount = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *migratedCount = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *redundant = [NSMutableArray array];
    BOOL changed = NO;

    for (LWWQXArchive *archive in archives) {
        if (![archive isKindOfClass:[LWWQXArchive class]]) continue;
        NSDictionary<NSString *, NSString *> *slots = [self poolablePrivateNamesForArchive:archive];
        for (NSString *slot in slots) {
            // Skip slots already migrated in a previous run.
            if ([archive poolNameForSlot:slot].length) continue;
            NSString *privateName = slots[slot];
            if (!privateName.length) continue;
            // Compute the OLD private path explicitly: the path getter switches
            // to the pool once the slot's pool name is assigned below.
            NSString *privateRel = [archive.directory stringByAppendingPathComponent:privateName];
            NSString *privateAbs = [base stringByAppendingPathComponent:privateRel];
            if (![fm fileExistsAtPath:privateAbs]) continue;

            NSNumber *refs = refCount[privateAbs] ?: @0;
            refCount[privateAbs] = @(refs.unsignedIntegerValue + 1);

            NSError *romError = nil;
            NSString *poolName = [self registerRomAtPath:privateAbs
                                             originalName:privateName
                                                    slot:slot
                                               outCopied:NULL
                                                   error:&romError];
            if (!poolName) {
                NSLog(@"lw0717: ROM pool migration failed for %@ slot %@: %@",
                      archive.name, slot, romError);
                continue;  // keep this slot pointing at its private file
            }
            [archive setPoolName:poolName forSlot:slot];
            changed = YES;
            NSNumber *done = migratedCount[privateAbs] ?: @0;
            migratedCount[privateAbs] = @(done.unsignedIntegerValue + 1);
        }
    }

    for (NSString *privateAbs in refCount) {
        if (refCount[privateAbs].unsignedIntegerValue ==
            migratedCount[privateAbs].unsignedIntegerValue) {
            [redundant addObject:privateAbs];
        }
    }
    if (outPrivatePaths) *outPrivatePaths = [redundant copy];
    return changed;
}

+ (void)removeMigratedPrivatePaths:(NSArray<NSString *> *)paths {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *privateAbs in paths ?: @[]) {
        NSError *removeError = nil;
        if (![fm removeItemAtPath:privateAbs error:&removeError]) {
            NSLog(@"lw0717: failed to remove migrated private ROM %@: %@", privateAbs, removeError);
        }
    }
}

+ (NSArray<NSDictionary *> *)poolEntries {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *poolDir = [self ensurePoolDirectory];
    NSArray<NSString *> *fileNames = [fm contentsOfDirectoryAtPath:poolDir error:nil];
    if (!fileNames.count) return @[];

    NSArray<LWWQXArchive *> *allArchives = [LWWQXArchiveManager sharedInstance].archives.allValues;
    NSDictionary<NSString *, NSArray<NSString *> *> *refs = [self referenceMapForArchives:allArchives];
    NSDictionary<NSString *, NSSet<NSString *> *> *slotMap = [self slotMapForArchives:allArchives];

    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (NSString *name in fileNames) {
        // Skip hidden files: interrupted-import temp files and slot sidecars.
        if ([name hasPrefix:@"."]) continue;
        NSString *path = [poolDir stringByAppendingPathComponent:name];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:path isDirectory:&isDir] || isDir) continue;
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        NSNumber *size = attrs[NSFileSize] ?: @0;
        NSArray *owners = refs[name] ?: @[];
        BOOL referenced = owners.count > 0;
        // Archive references win; an orphan falls back to the slot recorded at
        // import time so 4980 .bin dumps are not mislabeled as NC1020 ROMs.
        NSSet<NSString *> *slots = slotMap[name];
        if (!referenced) {
            NSString *sidecarSlot = [self slotFromSidecarForPoolName:name inDirectory:poolDir];
            if (sidecarSlot) slots = [NSSet setWithObject:sidecarSlot];
        }
        [entries addObject:@{
            @"name": name,
            @"kind": [self firmwareKindForPoolName:name slots:slots referenced:referenced],
            @"machine": @([self machineForPoolName:name slots:slots]),
            @"slots": [slots copy] ?: [NSSet set],
            @"size": size,
            @"refCount": @(owners.count),
            @"referenced": @(referenced),
            @"archiveNames": owners,
        }];
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"] options:NSNumericSearch];
    }];
    return [entries copy];
}

+ (BOOL)removeUnreferencedRomNamed:(NSString *)name error:(NSError **)error {
    if (!name.length) {
        if (error) *error = [NSError errorWithDomain:@"LWWQXRomPool" code:4
                                            userInfo:@{NSLocalizedDescriptionKey: @"empty ROM name"}];
        return NO;
    }
    if (!LWIsSafePoolFileName(name)) {
        if (error) *error = [NSError errorWithDomain:@"LWWQXRomPool" code:6
                                            userInfo:@{NSLocalizedDescriptionKey: @"非法的 ROM 文件名"}];
        return NO;
    }
    // Repeat the reference check at delete time: an archive may have started
    // using this file between the UI snapshot and the user's confirmation.
    NSDictionary<NSString *, NSArray<NSString *> *> *refs =
        [self referenceMapForArchives:[LWWQXArchiveManager sharedInstance].archives.allValues];
    NSArray *owners = refs[name];
    if (owners.count) {
        if (error) *error = [NSError errorWithDomain:@"LWWQXRomPool" code:5
                                            userInfo:@{NSLocalizedDescriptionKey:
                                                [NSString stringWithFormat:@"仍被 %lu 个模拟器使用", (unsigned long)owners.count]}];
        return NO;
    }

    NSString *poolDir = [self ensurePoolDirectory];
    NSString *path = [poolDir stringByAppendingPathComponent:name];
    NSString *sidecar = [poolDir stringByAppendingPathComponent:LWSlotSidecarName(name)];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        [fm removeItemAtPath:sidecar error:nil];
        return YES;  // already gone — treat as success
    }
    NSError *removeError = nil;
    if (![fm removeItemAtPath:path error:&removeError]) {
        NSLog(@"lw0717: ROM pool delete failed %@: %@", name, removeError);
        if (error) *error = removeError;
        return NO;
    }
    [fm removeItemAtPath:sidecar error:nil];
    return YES;
}

@end
