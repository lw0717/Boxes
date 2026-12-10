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

@end

@implementation LWWQXArchive

- (instancetype)init {
    if (self = [super init]) {
        self.romName = @"obj_lu.bin";
        self.flsName = @"obj_nc1020.fls";
        self.norFlashName = @"archive_nc1020.fls";
        self.statesName = @"archive_nc1020.sts";
        self.machine = 0;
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
    // Start from -init so missing keys in an old/partial config keep the
    // default file names instead of leaving nil paths for the cores.
    if (self = [self init]) {
        NSString *name = dict[@"name"];
        if (name) {
            self.name = name;
        }
        NSString *directory = dict[@"directory"];
        if (directory) {
            self.directory = directory;
        }
        NSString *romName = dict[@"obj_rom"];
        if (romName) {
            self.romName = romName;
        }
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
        NSString *romPoolName = dict[@"rom_pool"];
        if ([romPoolName isKindOfClass:[NSString class]] && romPoolName.length) {
            self.romPoolName = romPoolName;
        }
        NSString *flsName = dict[@"obj_fls"];
        if (flsName) {
            self.flsName = flsName;
        }
        NSString *fls = dict[@"archive_fls"];
        if (fls) {
            self.norFlashName = fls;
        }
        NSString *sts = dict[@"archive_sts"];
        if (sts) {
            self.statesName = sts;
        }
        NSString *autoSts = dict[@"archive_sts_auto"];
        if (autoSts) {
            self.autoStatesName = autoSts;
        }
        NSNumber *machine = dict[@"machine"];
        if (machine) {
            self.machine = machine.integerValue;
        }
        NSString *nand = dict[@"nand"];
        if (nand) {
            self.nandName = nand;
        }
        NSString *nand0 = dict[@"nand0"];
        if (nand0) {
            self.nand0Name = nand0;
        }
        NSString *dsp = dict[@"dsp"];
        if (dsp) {
            self.dspFirmwareName = dsp;
        }
        NSNumber *realDisplay = dict[@"real_machine_display"];
        if (realDisplay) {
            self.realMachineDisplay = realDisplay.boolValue;
        }
        NSNumber *speed = dict[@"speed_up"];
        if (speed) {
            self.speedUp = speed.boolValue;
        }
        NSNumber *muted = dict[@"muted"];
        if (muted) {
            self.muted = muted.boolValue;
        }
    }
    return self;
}

- (instancetype)initWithName:(NSString *)name directory:(NSString *)directory {
    if (self = [super init]) {
        self.name = name;
        self.directory = directory;
        self.romName = @"obj_lu.bin";
        self.flsName = @"obj_nc1020.fls";
        self.norFlashName = @"archive_nc1020.fls";
        self.statesName = @"archive_nc1020.sts";
        self.machine = 0;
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

- (NSString *)statesPath {
    return [self.directory stringByAppendingPathComponent:self.statesName];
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
    NSString *base = [LWFileTools documentDirectoryPath];
    return [[NSFileManager defaultManager] fileExistsAtPath:
            [base stringByAppendingPathComponent:self.statesPath]];
}

- (BOOL)hasAutoState {
    NSString *base = [LWFileTools documentDirectoryPath];
    return [[NSFileManager defaultManager] fileExistsAtPath:
            [base stringByAppendingPathComponent:self.autoStatesPath]];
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
    [dict setValue:@(self.realMachineDisplay) forKey:@"real_machine_display"];
    [dict setValue:@(self.speedUp) forKey:@"speed_up"];
    [dict setValue:@(self.muted) forKey:@"muted"];
    return [dict copy];
}

@end
