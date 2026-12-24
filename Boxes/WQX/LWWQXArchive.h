//
//  LWWQXArchive.h
//  NC1020
//
//  Created by lw0717 on 2024/4/16.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Emulator model of an archive / ROM-pool entry.  Raw values match the
/// `machine` number persisted in config.json, so older archives stay valid.
typedef NS_ENUM(NSInteger, LWWQXMachineType) {
    LWWQXMachineTypeNC1020 = 0,
    LWWQXMachineTypeNC3000 = 1,
    LWWQXMachineTypeBK4980 = 2,
    LWWQXMachineTypeUnknown = -1,
};

/// User-facing model name used in settings, ROM pool, and archive lists.
FOUNDATION_EXPORT NSString *LWWQXMachineDisplayName(LWWQXMachineType machine);

@interface LWWQXArchive : NSObject

@property (nonatomic, copy) NSString *name;

@property (nonatomic, copy) NSString *directory;
/// rom: eg. obj_lu.bin
@property (nonatomic, copy) NSString *romName;
/// backups nor flash, fls: eg. obj_nc1020.fls
@property (nonatomic, copy) NSString *flsName;
/// fls: eg. nc1020.fls
@property (nonatomic, copy) NSString *norFlashName;
/// sts: eg. nc1020.sts — the MANUAL save file (user-tapped Save/Load).
@property (nonatomic, copy) NSString *statesName;
/// Auto-resume save file (background/cover). Kept separate so automatic
/// saves never overwrite the manual snapshot. Defaults to nil (legacy) and
/// is derived as statesName with an "_auto" suffix when first needed.
@property (nonatomic, copy, nullable) NSString *autoStatesName;

/// Stored as number in config.json (see LWWQXMachineType).
@property (nonatomic, assign) LWWQXMachineType machine;

/// YES = open the real-machine photo view instead of the virtual keyboard.
@property (nonatomic, assign) BOOL realMachineDisplay;

/// Content-addressed pool references, keyed by LWWQXRomSlot*.  A slot present
/// here resolves to <Documents>/rom_pool/<name> instead of the archive's own
/// directory.  NC1020 uses only the ROM slot; NC3000 may use all four
/// firmware slots.  Legacy archives that still carry private copies have an
/// empty dictionary.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *romPoolRefs;

/// Convenience proxy for the ROM slot.  Kept so older code/config keys keep
/// working; reads and writes go through romPoolRefs[LWWQXRomSlotROM].
@property (nonatomic, copy, nullable) NSString *romPoolName;

- (nullable NSString *)poolNameForSlot:(NSString *)slot;
- (void)setPoolName:(nullable NSString *)name forSlot:(NSString *)slot;

/// Per-archive emulator preferences, persisted in config.json.
@property (nonatomic, assign) BOOL speedUp;
@property (nonatomic, assign) BOOL muted;

/// NC3000 only: NAND dumps and optional speech DSP firmware.
@property (nonatomic, copy) NSString *nandName;
@property (nonatomic, copy) NSString *nand0Name;
@property (nonatomic, copy) NSString *dspFirmwareName;
/// BBK4980 only: optional .gam game/data file loaded on core init.
@property (nonatomic, copy, nullable) NSString *gamName;

- (instancetype)initWithName:(NSString *)name directory:(NSString *)directory;
- (instancetype)initWithDictionary:(NSDictionary *)dict;
/// Independent copy used by background ROM-pool migration.  Never mutate the
/// shared archive objects off the main thread.
- (instancetype)copyForMigration;

- (NSString *)romPath;
- (NSString *)flsPath;
- (NSString *)norFlashPath;
/// BBK4980 (LWWQXMachineTypeBK4980): font ROM 8.BIN / system ROM E.BIN.
- (NSString *)bk8Path;
- (NSString *)bkEPath;
- (nullable NSString *)gamPath;
/// BBK4980 persistent flash image (loaded .gam + in-game saves), kept
/// independently of CPU snapshots so a core shutdown cannot lose in-game saves.
- (NSString *)bk4980FlashPath;
- (NSString *)statesPath;
/// Path of the auto-resume state file (derived from statesName if unset).
- (NSString *)autoStatesPath;
/// YES when an explicit manual save file exists.
- (BOOL)hasManualState;
/// YES when an auto-resume state file exists.
- (BOOL)hasAutoState;
/// Modification dates used by the in-app snapshot list.
- (nullable NSDate *)manualStateDate;
- (nullable NSDate *)autoStateDate;
/// NC3000 keeps writable flash differences beside each snapshot.
- (NSString *)flashOverlayPathForStatePath:(NSString *)stateRelativePath;
/// Warning shown before restoring a snapshot. NC3000/BBK4980 roll back
/// in-machine flash together with CPU/RAM; NC1020's NOR backup does not.
- (NSString *)loadStateWarningMessage;
- (NSString *)nandPath;
- (NSString *)nand0Path;
- (NSString *)dspFirmwarePath;

- (NSDictionary *)toDictionary;

@end

NS_ASSUME_NONNULL_END
