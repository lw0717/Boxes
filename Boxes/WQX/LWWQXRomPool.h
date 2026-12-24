//
//  LWWQXRomPool.h
//  nc1020
//
//  Global, content-addressed ROM store.  A ROM (NC1020 `obj_lu.bin` /
//  NC3000 `nc3000.nor`) is immutable firmware shared by every emulator that
//  uses the same dump.  Storing it once in a central pool avoids keeping an
//  identical copy inside every archive directory.
//
//  Per-emulator mutable files (states, writable NOR/NAND flash, DSP firmware)
//  deliberately stay in the archive's own directory and are NOT managed here.
//

#import <Foundation/Foundation.h>
#import "LWWQXArchive.h"

NS_ASSUME_NONNULL_BEGIN

@class LWWQXArchive;

/// Firmware slots that may live in the global pool.  Values are also the
/// config.json keys used inside an archive's `rom_pool_refs` dictionary.
/// NC1020 uses only LWWQXRomSlotROM (obj_lu.bin); NC3000 uses all four;
/// BBK4980 uses LWWQXRomSlotBK8, LWWQXRomSlotBKE and LWWQXRomSlotGAM.
FOUNDATION_EXPORT NSString * const LWWQXRomSlotROM;     // NC1020 obj_lu.bin / NC3000 nc3000.nor
FOUNDATION_EXPORT NSString * const LWWQXRomSlotNAND;    // NC3000 nc3000.nand (firmware body)
FOUNDATION_EXPORT NSString * const LWWQXRomSlotNAND0;   // NC3000 nc3000.nand0 (emulator synth area)
FOUNDATION_EXPORT NSString * const LWWQXRomSlotDSP;     // NC3000 061.dat (speech DSP firmware)
FOUNDATION_EXPORT NSString * const LWWQXRomSlotBK8;     // BBK4980 8.BIN (font ROM)
FOUNDATION_EXPORT NSString * const LWWQXRomSlotBKE;     // BBK4980 E.BIN (system ROM)
FOUNDATION_EXPORT NSString * const LWWQXRomSlotGAM;     // BBK4980 .gam game/data file

@interface LWWQXRomPool : NSObject

/// Directory (relative to Documents) that holds the shared ROM files.
+ (NSString *)poolDirectoryName;

/// Absolute path of the pool directory, creating it if necessary.
+ (NSString *)ensurePoolDirectory;

/// SHA-256 of a file, hex encoded.  nil when the file cannot be read.
+ (nullable NSString *)sha256OfFileAtPath:(NSString *)path;

/// SHA-256 of data, hex encoded.
+ (nullable NSString *)sha256OfData:(NSData *)data;

/// File extensions accepted for a given slot on a given machine.  Empty for
/// slots not used by that machine or for LWWQXMachineTypeUnknown.  Used to
/// filter the pool picker so a NAND row only offers .nand files, etc.
+ (NSArray<NSString *> *)acceptedExtensionsForSlot:(NSString *)slot machine:(LWWQXMachineType)machine;

/// Pool entries usable for `slot` on `machine`: both the extension and the
/// entry's `machine` must match (LWWQXMachineTypeUnknown is excluded, since a
/// firmware of unknown model cannot be safely assigned to a specific slot).
/// Same dictionary shape as poolEntries (kind/machine/size/refCount/archiveNames...).
+ (NSArray<NSDictionary *> *)availableEntriesForSlot:(NSString *)slot machine:(LWWQXMachineType)machine;

/// Register ROM bytes in the pool and return the pool file NAME (not path).
/// Used by the import flow, which already holds the picked file in memory.
+ (nullable NSString *)registerRomData:(NSData *)data
                           originalName:(NSString *)originalName
                              outCopied:(nullable BOOL *)outCopied
                                  error:(NSError **)error;

/// Same as above, but also remembers `slot` (LWWQXRomSlot*) in a hidden
/// sidecar so an orphan .bin can still be attributed to the right model
/// (NC1020 obj_lu.bin vs BBK4980 8.BIN / E.BIN) when no archive references it.
+ (nullable NSString *)registerRomData:(NSData *)data
                           originalName:(NSString *)originalName
                                  slot:(nullable NSString *)slot
                              outCopied:(nullable BOOL *)outCopied
                                  error:(NSError **)error;

/// Register a ROM file in the pool and return the pool file NAME (not path).
/// Files are named `<sha256>.<original extension>` so identical dumps collapse
/// to one entry while different dumps never overwrite each other.  The
/// extension is preserved because the NC3000 core derives paths by stripping
/// the trailing ".nor".
/// `outCopied`: YES if a new pool file was written, NO if an identical one
/// already existed (caller may then delete the now-redundant private copy).
+ (nullable NSString *)registerRomAtPath:(NSString *)sourcePath
                              originalName:(NSString *)originalName
                                   outCopied:(nullable BOOL *)outCopied
                                       error:(NSError **)error;

/// Same as above, but remembers `slot` (LWWQXRomSlot*) for orphan attribution.
+ (nullable NSString *)registerRomAtPath:(NSString *)sourcePath
                              originalName:(NSString *)originalName
                                     slot:(nullable NSString *)slot
                                outCopied:(nullable BOOL *)outCopied
                                    error:(NSError **)error;

/// Migrate every archive still pointing at a private ROM into the pool.
/// Updates each archive's romPoolName in place and immediately removes the
/// now-redundant private ROM files.  Prefer the variant below when the caller
/// still needs to persist config.json; returns YES if any archive changed.
+ (BOOL)migrateArchivesToPool:(NSArray<LWWQXArchive *> *)archives error:(NSError **)error;

/// Same migration, but does NOT delete private files.  `outPrivatePaths`
/// receives absolute paths that became redundant.  The caller MUST persist the
/// updated archive refs first, then call removeMigratedPrivatePaths:.  Keeping
/// the originals until save succeeds avoids pointing config.json at deleted
/// files after a crash or write failure.
+ (BOOL)migrateArchivesToPool:(NSArray<LWWQXArchive *> *)archives
                        error:(NSError **)error
          redundantPrivatePaths:(NSArray<NSString *> * _Nullable __autoreleasing * _Nullable)outPrivatePaths;

/// Delete private firmware files that became redundant after a successful
/// migration.  Safe to call with nil/empty paths.
+ (void)removeMigratedPrivatePaths:(NSArray<NSString *> *)paths;

/// Snapshot of the pool for the management UI.  Returns an array of dicts,
/// one per pool file, sorted by name:
///   @"name"        -> pool file name
///   @"kind"        -> human-readable firmware type without model name (ROM 固件 / NAND 系统固件 / ...)
///   @"machine"     -> NSNumber wrapping LWWQXMachineType
///   @"slots"       -> NSSet<NSString *> of LWWQXRomSlot* attributing this file
///   @"size"        -> NSNumber, file size in bytes
///   @"refCount"    -> NSNumber, number of archives referencing this file
///   @"referenced"  -> NSNumber BOOL (refCount > 0)
///   @"archiveNames"-> names of the archives that reference the file
/// Unreadable/removed files are skipped.  Never fails.
+ (NSArray<NSDictionary *> *)poolEntries;

/// Delete a pool file ONLY if no archive references it.  The reference check
/// is repeated at delete time so a file that became referenced after the UI
/// snapshot is not removed.  Returns NO (with an error) when the name is not a
/// safe visible pool filename (error code 6) or when still referenced (code 5).
+ (BOOL)removeUnreferencedRomNamed:(NSString *)name error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
