//
//  LWWQXArchive.m
//  NC1020
//
//  Created by lw0717 on 2024/4/16.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import "LWWQXArchive.h"
#import "LWWQXRomPool.h"
#import "LWFileTools.h"

@interface LWWQXArchive ()
/// Relative paths of a snapshot and all machine-specific sidecars.
- (NSArray<NSString *> *)snapshotFilesForStatePath:(NSString *)statePath;
- (BOOL)hasSnapshotDataForStatePath:(NSString *)statePath;
- (void)deleteSnapshotFilesForStatePath:(NSString *)statePath;
@end

// config.json is user-writable and may come from an older version or a
// partially written file.  Ignore wrong-typed values instead of letting a
// non-string path or NSNull reach the file/C++ boundary.
static NSString *LWConfigString(NSDictionary *dict, NSString *key, NSString *fallback) {
    id value = dict[key];
    return [value isKindOfClass:[NSString class]] ? value : fallback;
}

static NSNumber *LWConfigNumber(NSDictionary *dict, NSString *key) {
    id value = dict[key];
    return [value isKindOfClass:[NSNumber class]] ? value : nil;
}

NSUInteger const LWWQXManualStateSlotCount = 3;

NSString *LWWQXMachineDisplayName(LWWQXMachineType machine) {
    switch (machine) {
        case LWWQXMachineTypeNC1020: return @"NC1020";
        case LWWQXMachineTypeNC3000: return @"NC3000";
        case LWWQXMachineTypeBK4980: return @"4980";
        default: return @"其他";
    }
}

@implementation LWWQXArchive

- (instancetype)init {
    if (self = [super init]) {
        // Legacy archives lived in the shared "nc1020" directory.  Keep a
        // usable fallback so a corrupt/missing directory field cannot leave
        // nil paths for the cores and file helpers.
        self.directory = @"nc1020";
        self.romName = @"obj_lu.bin";
        self.flsName = @"obj_nc1020.fls";
        self.norFlashName = @"archive_nc1020.fls";
        self.statesName = @"archive_nc1020.sts";
        self.machine = LWWQXMachineTypeNC1020;
        self.nandName = @"nc3000.nand";
        self.nand0Name = @"nc3000.nand0";
        self.dspFirmwareName = @"061.dat";
        self.romPoolRefs = [NSMutableDictionary dictionary];
    }
    return self;
}

- (instancetype)initWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    // Start from -init so missing or wrong-typed keys keep the default file
    // names instead of leaving nil paths for the cores.
    if (self = [self init]) {
        self.name = LWConfigString(dict, @"name", self.name);
        self.directory = LWConfigString(dict, @"directory", self.directory);
        self.romName = LWConfigString(dict, @"obj_rom", self.romName);
        // New multi-slot pool references (NC3000 has four firmware slots).
        NSDictionary *refs = dict[@"rom_pool_refs"];
        if ([refs isKindOfClass:[NSDictionary class]]) {
            for (NSString *slot in refs) {
                NSString *poolName = refs[slot];
                if ([poolName isKindOfClass:[NSString class]] && poolName.length) {
                    self.romPoolRefs[slot] = poolName;
                }
            }
        }
        // Legacy single ROM reference, read last so it wins for the ROM slot
        // on configs written by the earlier version.
        NSString *romPoolName = LWConfigString(dict, @"rom_pool", nil);
        if (romPoolName.length) {
            self.romPoolName = romPoolName;
        }
        self.flsName = LWConfigString(dict, @"obj_fls", self.flsName);
        self.norFlashName = LWConfigString(dict, @"archive_fls", self.norFlashName);
        self.statesName = LWConfigString(dict, @"archive_sts", self.statesName);
        self.autoStatesName = LWConfigString(dict, @"archive_sts_auto", self.autoStatesName);
        NSNumber *machine = LWConfigNumber(dict, @"machine");
        if (machine != nil) self.machine = (LWWQXMachineType)machine.integerValue;
        self.nandName = LWConfigString(dict, @"nand", self.nandName);
        self.nand0Name = LWConfigString(dict, @"nand0", self.nand0Name);
        self.dspFirmwareName = LWConfigString(dict, @"dsp", self.dspFirmwareName);
        self.gamName = LWConfigString(dict, @"gam", nil);
        NSNumber *realDisplay = LWConfigNumber(dict, @"real_machine_display");
        if (realDisplay != nil) self.realMachineDisplay = realDisplay.boolValue;
        NSNumber *speed = LWConfigNumber(dict, @"speed_up");
        if (speed != nil) self.speedUp = speed.boolValue;
        NSNumber *muted = LWConfigNumber(dict, @"muted");
        if (muted != nil) self.muted = muted.boolValue;
        NSNumber *lastOpened = LWConfigNumber(dict, @"last_opened_at");
        if (lastOpened != nil && lastOpened.doubleValue > 0) {
            self.lastOpenedDate = [NSDate dateWithTimeIntervalSince1970:lastOpened.doubleValue];
        }
    }
    return self;
}

- (instancetype)copyForMigration {
    return [[LWWQXArchive alloc] initWithDictionary:self.toDictionary];
}

- (instancetype)initWithName:(NSString *)name directory:(NSString *)directory {
    if (self = [super init]) {
        self.name = name;
        self.directory = directory;
        self.romName = @"obj_lu.bin";
        self.flsName = @"obj_nc1020.fls";
        self.norFlashName = @"archive_nc1020.fls";
        self.statesName = @"archive_nc1020.sts";
        self.machine = LWWQXMachineTypeNC1020;
        self.nandName = @"nc3000.nand";
        self.nand0Name = @"nc3000.nand0";
        self.dspFirmwareName = @"061.dat";
        self.romPoolRefs = [NSMutableDictionary dictionary];
    }
    return self;
}

#pragma mark - ROM pool slot access
- (nullable NSString *)poolNameForSlot:(NSString *)slot {
    if (!slot.length) return nil;
    NSString *name = self.romPoolRefs[slot];
    return name.length ? name : nil;
}

- (void)setPoolName:(nullable NSString *)name forSlot:(NSString *)slot {
    if (!slot.length) return;
    if (!self.romPoolRefs) self.romPoolRefs = [NSMutableDictionary dictionary];
    if (name.length) {
        self.romPoolRefs[slot] = name;
    } else {
        [self.romPoolRefs removeObjectForKey:slot];
    }
}

- (nullable NSString *)romPoolName {
    return [self poolNameForSlot:LWWQXRomSlotROM];
}

- (void)setRomPoolName:(NSString *)romPoolName {
    [self setPoolName:romPoolName forSlot:LWWQXRomSlotROM];
}

/// Resolve a firmware file: a pool reference maps to <Documents>/rom_pool/<name>,
/// otherwise fall back to the archive's private <directory>/<name>.
- (NSString *)pooledPathForSlot:(NSString *)slot privateName:(NSString *)privateName {
    NSString *poolName = [self poolNameForSlot:slot];
    if (poolName.length) {
        return [[LWWQXRomPool poolDirectoryName] stringByAppendingPathComponent:poolName];
    }
    if (!privateName.length) return nil;
    return [self.directory stringByAppendingPathComponent:privateName];
}

- (NSString *)romPath {
    return [self pooledPathForSlot:LWWQXRomSlotROM privateName:self.romName];
}

- (NSString *)flsPath {
    return [self.directory stringByAppendingPathComponent:self.flsName];
}

- (NSString *)norFlashPath {
    return [self.directory stringByAppendingPathComponent:self.norFlashName];
}

// BBK4980 font/system ROM. Stored in the shared pool under dedicated slots;
// legacy/private copies fall back to <directory>/8.BIN and E.BIN.
- (NSString *)bk8Path {
    return [self pooledPathForSlot:LWWQXRomSlotBK8 privateName:@"8.BIN"];
}

- (NSString *)bkEPath {
    return [self pooledPathForSlot:LWWQXRomSlotBKE privateName:@"E.BIN"];
}

// BBK4980 optional .gam game/data file, loaded into flash on core init.
- (NSString *)gamPath {
    return [self pooledPathForSlot:LWWQXRomSlotGAM privateName:self.gamName];
}

- (BOOL)hasGamFile {
    if (self.machine != LWWQXMachineTypeBK4980) return NO;
    NSString *rel = self.gamPath;
    if (!rel.length) return NO;
    NSString *abs = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:rel];
    BOOL isDirectory = NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:abs isDirectory:&isDirectory] && !isDirectory;
}

// Legacy BBK4980 standalone *.live.flash path from before flash was committed
// only as a (state, flash) pair. Never written or read now; kept in privateRels
// so old archives' leftovers are still cleaned up on delete/reset.
- (NSString *)bk4980FlashPath {
    return [self.statesPath stringByAppendingString:@".live.flash"];
}

- (NSString *)statesPath {
    return [self.directory stringByAppendingPathComponent:self.statesName];
}

- (NSString *)manualStatePathForSlot:(NSUInteger)slot {
    if (slot >= LWWQXManualStateSlotCount) return nil;
    if (slot == 0) return self.statesPath;
    NSString *base = self.statesName.stringByDeletingPathExtension ?: @"archive_nc1020";
    NSString *ext = self.statesName.pathExtension.length ? self.statesName.pathExtension : @"sts";
    NSString *name = [NSString stringWithFormat:@"%@_slot%lu.%@", base, (unsigned long)slot, ext];
    return [self.directory stringByAppendingPathComponent:name];
}

// Old archives have no explicit auto name; derive one next to the manual
// file so automatic saves never clobber it.  "archive_nc1020.sts" ->
// "archive_nc1020_auto.sts".
- (NSString *)autoStatesName {
    if (_autoStatesName.length) {
        return _autoStatesName;
    }
    NSString *base = self.statesName.stringByDeletingPathExtension ?: @"archive_nc1020";
    NSString *ext = self.statesName.pathExtension.length ? self.statesName.pathExtension : @"sts";
    return [NSString stringWithFormat:@"%@_auto.%@", base, ext];
}

- (NSString *)autoStatesPath {
    return [self.directory stringByAppendingPathComponent:self.autoStatesName];
}

- (BOOL)hasManualState {
    return [self hasManualStateForSlot:0];
}

- (BOOL)hasManualStateForSlot:(NSUInteger)slot {
    NSString *rel = [self manualStatePathForSlot:slot];
    if (!rel.length) return NO;
    NSString *base = [LWFileTools documentDirectoryPath];
    return [[NSFileManager defaultManager] fileExistsAtPath:
            [base stringByAppendingPathComponent:rel]];
}

- (BOOL)hasManualSnapshotDataForSlot:(NSUInteger)slot {
    return [self hasSnapshotDataForStatePath:[self manualStatePathForSlot:slot]];
}

- (BOOL)hasAutoState {
    NSString *base = [LWFileTools documentDirectoryPath];
    return [[NSFileManager defaultManager] fileExistsAtPath:
            [base stringByAppendingPathComponent:self.autoStatesPath]];
}

- (BOOL)hasAutoSnapshotData {
    return [self hasSnapshotDataForStatePath:self.autoStatesPath];
}

- (BOOL)hasSnapshotDataForStatePath:(NSString *)statePath {
    if (!statePath.length) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [LWFileTools documentDirectoryPath];
    for (NSString *file in [self snapshotFilesForStatePath:statePath]) {
        if ([fm fileExistsAtPath:[base stringByAppendingPathComponent:file]]) return YES;
    }
    return NO;
}

- (NSDate *)modificationDateForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) return nil;
    NSString *absolute = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:relativePath];
    return [[NSFileManager defaultManager] attributesOfItemAtPath:absolute error:nil][NSFileModificationDate];
}

- (NSDate *)manualStateDate {
    return [self manualStateDateForSlot:0];
}

- (NSDate *)manualStateDateForSlot:(NSUInteger)slot {
    return [self modificationDateForRelativePath:[self manualStatePathForSlot:slot]];
}

- (NSDate *)autoStateDate {
    return [self modificationDateForRelativePath:self.autoStatesPath];
}

- (NSArray<NSString *> *)snapshotFilesForStatePath:(NSString *)statePath {
    if (!statePath.length) return @[];
    NSMutableArray<NSString *> *files = [NSMutableArray arrayWithObject:statePath];
    [files addObject:[self flashOverlayPathForStatePath:statePath]];
    // NC1020 keeps a per-slot NOR backup beside each snapshot so manual/auto
    // slots restore self-consistent writable flash.
    if (self.machine == LWWQXMachineTypeNC1020) {
        [files addObject:[statePath stringByAppendingString:@".nor"]];
    }
    return [files copy];
}

- (void)deleteManualStateForSlot:(NSUInteger)slot {
    if (slot >= LWWQXManualStateSlotCount) return;
    [self deleteSnapshotFilesForStatePath:[self manualStatePathForSlot:slot]];
}

- (void)deleteAutoSnapshot {
    [self deleteSnapshotFilesForStatePath:self.autoStatesPath];
}

- (void)deleteSnapshotFilesForStatePath:(NSString *)statePath {
    if (!statePath.length) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [LWFileTools documentDirectoryPath];
    for (NSString *rel in [self snapshotFilesForStatePath:statePath]) {
        NSString *abs = [base stringByAppendingPathComponent:rel];
        if (![fm fileExistsAtPath:abs]) continue;
        NSError *error = nil;
        if (![fm removeItemAtPath:abs error:&error]) {
            NSLog(@"lw0717: failed to remove snapshot %@: %@", rel, error);
        }
    }
}

- (NSArray<NSString *> *)allSnapshotRelativePaths {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSUInteger slot = 0; slot < LWWQXManualStateSlotCount; ++slot) {
        [paths addObjectsFromArray:[self snapshotFilesForStatePath:[self manualStatePathForSlot:slot]]];
    }
    [paths addObjectsFromArray:[self snapshotFilesForStatePath:self.autoStatesPath]];
    return [paths copy];
}

- (NSString *)flashOverlayPathForStatePath:(NSString *)stateRelativePath {
    return [stateRelativePath stringByAppendingString:@".flash"];
}

- (NSString *)loadStateWarningMessage {
    return (self.machine == LWWQXMachineTypeNC1020 ||
            self.machine == LWWQXMachineTypeNC3000 ||
            self.machine == LWWQXMachineTypeBK4980)
        ? @"当前未保存的进度将会丢失，机器内的闪存内容会一起恢复。"
        : @"当前未保存的进度将会丢失。";
}

- (NSString *)nandPath {
    return [self pooledPathForSlot:LWWQXRomSlotNAND privateName:self.nandName];
}

- (NSString *)nand0Path {
    return [self pooledPathForSlot:LWWQXRomSlotNAND0 privateName:self.nand0Name];
}

- (NSString *)dspFirmwarePath {
    return [self pooledPathForSlot:LWWQXRomSlotDSP privateName:self.dspFirmwareName];
}

- (NSDictionary *)toDictionary {
    NSMutableDictionary *dict = [[NSMutableDictionary alloc] init];
    [dict setValue:self.name ?: @"new" forKey:@"name"];
    [dict setValue:self.directory ?: @"new" forKey:@"directory"];
    [dict setValue:self.romName ?: @"obj_lu.bin" forKey:@"obj_rom"];
    // Persist pool references only when present so old configs stay unchanged
    // until their firmware is actually migrated.  Keep the single `rom_pool`
    // key for backward compatibility and add the full multi-slot dictionary.
    if (self.romPoolName.length) {
        [dict setValue:self.romPoolName forKey:@"rom_pool"];
    }
    if (self.romPoolRefs.count) {
        [dict setValue:[self.romPoolRefs copy] forKey:@"rom_pool_refs"];
    }
    [dict setValue:self.flsName ?: @"obj_nc1020.fls" forKey:@"obj_fls"];
    [dict setValue:self.norFlashName ?: @"archive_nc1020.fls" forKey:@"archive_fls"];
    [dict setValue:self.statesName ?: @"archive_nc1020.sts" forKey:@"archive_sts"];
    // Persist the explicit auto name once derived, so a renamed manual file
    // keeps pointing at the same auto file across launches.
    [dict setValue:self.autoStatesName ?: @"" forKey:@"archive_sts_auto"];
    [dict setValue:@(self.machine) forKey:@"machine"];
    [dict setValue:self.nandName ?: @"" forKey:@"nand"];
    [dict setValue:self.nand0Name ?: @"" forKey:@"nand0"];
    [dict setValue:self.dspFirmwareName ?: @"" forKey:@"dsp"];
    [dict setValue:self.gamName ?: @"" forKey:@"gam"];
    [dict setValue:@(self.realMachineDisplay) forKey:@"real_machine_display"];
    [dict setValue:@(self.speedUp) forKey:@"speed_up"];
    [dict setValue:@(self.muted) forKey:@"muted"];
    if (self.lastOpenedDate) {
        [dict setValue:@(self.lastOpenedDate.timeIntervalSince1970) forKey:@"last_opened_at"];
    }
    return [dict copy];
}

@end
