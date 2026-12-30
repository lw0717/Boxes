//
//  LWWQXArchiveManager.m
//  NC1020
//
//  Created by eric on 15/8/25.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXArchiveManager.h"
#import "LWWQXRomPool.h"
#import "LWFileTools.h"
#import "LWDiagnosticLog.h"

@interface LWWQXArchiveManager ()

@property (nonatomic, strong, readwrite) NSMutableDictionary *archives;
@property (nonatomic, assign, readwrite) BOOL migratingRomPool;

@end

NSNotificationName const LWWQXArchiveMigrationDidFinishNotification = @"LWWQXArchiveMigrationDidFinishNotification";

static LWWQXArchiveManager *_instance;
static dispatch_once_t _wqx_once_token;

@implementation LWWQXArchiveManager

+ (instancetype)sharedInstance {
    dispatch_once(&_wqx_once_token, ^{
        _instance = [[LWWQXArchiveManager alloc] init];
    });
    return _instance;
}

- (instancetype)init {
    if (self = [super init]) {
        self.archives = [[NSMutableDictionary alloc] init];
        [self load];
#if DEBUG
        // XCUITest seeds a ROM-less archive via launch argument to exercise
        // the list edit/delete flow without shipping test data to users.
        if ([[NSProcessInfo processInfo].arguments containsObject:@"-UITestSeedArchive"] &&
            !self.archives[@"UI Smoke"]) {
            LWWQXArchive *seed = [[LWWQXArchive alloc] initWithName:@"UI Smoke"
                                                           directory:@"ui_smoke_test"];
            [self addArchive:seed];
        }
#endif
        [self migrateLegacyPreferencesIfNeeded];
        // One-time ROM-pool migration hashes every legacy dump (NC3000 NAND
        // can be tens of MB).  Doing it in init blocked the first launch on
        // the main thread, so run it off-main on independent archive copies
        // and apply the result here only after config.json is safe to write.
        // Schedule it AFTER the legacy-preferences migration: that migration
        // may save config.json, which would otherwise invalidate this batch's
        // config timestamp check and delay ROM pooling to the next launch.
        [self scheduleRomPoolMigration];
    }
    return self;
}

- (void)scheduleRomPoolMigration {
    NSDictionary *capturedArchives = self.archives;
    NSString *configPath = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:@"config.json"];
    NSDate *capturedConfigDate = [[NSFileManager defaultManager] attributesOfItemAtPath:configPath error:nil][NSFileModificationDate];
    NSMutableArray<LWWQXArchive *> *snapshots = [NSMutableArray array];
    for (LWWQXArchive *archive in self.archives.allValues) {
        if ([archive isKindOfClass:[LWWQXArchive class]]) {
            [snapshots addObject:[archive copyForMigration]];
        }
    }
    if (!snapshots.count) return;

    self.migratingRomPool = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray<NSString *> *redundantPaths = nil;
        BOOL changed = [LWWQXRomPool migrateArchivesToPool:snapshots
                                                     error:nil
                                       redundantPrivatePaths:&redundantPaths];
        if (!changed) {
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.migratingRomPool = NO;
                [NSNotificationCenter.defaultCenter postNotificationName:LWWQXArchiveMigrationDidFinishNotification
                                                                  object:weakSelf];
            });
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            // Tests (and future features) may swap the whole archive set.
            // Only apply to the set we snapshotted, and never clobber a slot
            // the user imported manually while migration was running.
            NSDate *currentConfigDate = [[NSFileManager defaultManager] attributesOfItemAtPath:configPath error:nil][NSFileModificationDate];
            BOOL configUnchanged = (!capturedConfigDate && !currentConfigDate) ||
                                   [capturedConfigDate isEqualToDate:currentConfigDate];
            if (strongSelf.archives == capturedArchives && configUnchanged) {
                for (LWWQXArchive *snapshot in snapshots) {
                    LWWQXArchive *live = strongSelf.archives[snapshot.name];
                    for (NSString *slot in snapshot.romPoolRefs) {
                        NSString *poolName = snapshot.romPoolRefs[slot];
                        if (poolName.length && ![live poolNameForSlot:slot]) {
                            [live setPoolName:poolName forSlot:slot];
                        }
                    }
                }
                NSArray<NSString *> *paths = [redundantPaths copy];
                if ([strongSelf save]) {
                    // Private originals are only removed after config.json is
                    // safely on disk.  A failure keeps them for the next run.
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                        [LWWQXRomPool removeMigratedPrivatePaths:paths];
                    });
                } else {
                    NSLog(@"lw0717: ROM migration not saved; keeping private originals");
                }
            }
            strongSelf.migratingRomPool = NO;
            [NSNotificationCenter.defaultCenter postNotificationName:LWWQXArchiveMigrationDidFinishNotification
                                                              object:strongSelf];
        });
    });
}

- (BOOL)migrateLegacyPreferencesIfNeeded {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id legacySpeed = [defaults objectForKey:@"LWSpeedUp"];
    id legacyMute = [defaults objectForKey:@"LWAudioMuted"];
    if (!legacySpeed && !legacyMute) {
        return NO;
    }
    // No archives loaded yet (config.json missing/corrupt, or first launch).
    // Keep the legacy keys so a later launch with real archives can migrate;
    // writing an empty archive set back would destroy the user's data.
    if (self.archives.count == 0) {
        return NO;
    }

    BOOL speed = legacySpeed ? [defaults boolForKey:@"LWSpeedUp"] : NO;
    BOOL mute = legacyMute ? [defaults boolForKey:@"LWAudioMuted"] : NO;
    BOOL changed = NO;
    for (LWWQXArchive *archive in self.archives.allValues) {
        // Don't clobber a per-archive value the user already configured.
        if (legacySpeed && !archive.speedUp) { archive.speedUp = speed; changed = YES; }
        if (legacyMute && !archive.muted) { archive.muted = mute; changed = YES; }
    }
    if (changed && ![self save]) {
        NSLog(@"lw0717: legacy settings migration failed to save; keeping keys for retry");
        return NO;
    }

    // Applied (or nothing to apply) with archives present — clear the keys.
    if (legacySpeed) [defaults removeObjectForKey:@"LWSpeedUp"];
    if (legacyMute) [defaults removeObjectForKey:@"LWAudioMuted"];
    return changed;
}

- (LWWQXArchive *)archiveWithName:(NSString *)name {
    return self.archives[name];
}

- (BOOL)removeArchiveNamed:(NSString *)name {
    if (!name.length) return YES;
    LWWQXArchive *archive = _archives[name];
    if (!archive) return YES;  // nothing to do

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [LWFileTools documentDirectoryPath];
    // Only private, mutable files are deleted here: save snapshots and the
    // writable NOR backup.  Firmware dumps are NEVER removed — they are either
    // pooled firmware shared by other archives, or legacy private copies that
    // may also be shared.  Unused pooled files are cleaned from the ROM pool
    // screen.  All these path getters resolve to the private directory.
    NSMutableArray<NSString *> *privateRels = [NSMutableArray array];
    [privateRels addObjectsFromArray:[archive allSnapshotRelativePaths]];
    if (archive.norFlashPath.length) [privateRels addObject:archive.norFlashPath];
    if (archive.flsPath.length) [privateRels addObject:archive.flsPath];
    if (archive.bk4980FlashPath.length) [privateRels addObject:archive.bk4980FlashPath];

    // Legacy archives can share a directory AND the same default file names,
    // so two archives may resolve to the exact same private file.  Never delete
    // a file that another surviving archive also points at.
    NSMutableSet<NSString *> *otherPrivateRels = [NSMutableSet set];
    for (LWWQXArchive *other in _archives.allValues) {
        if (other == archive) continue;
        [otherPrivateRels addObjectsFromArray:[other allSnapshotRelativePaths]];
        if (other.norFlashPath.length) [otherPrivateRels addObject:other.norFlashPath];
        if (other.flsPath.length) [otherPrivateRels addObject:other.flsPath];
        if (other.bk4980FlashPath.length) [otherPrivateRels addObject:other.bk4980FlashPath];
    }

    // Persist the removal BEFORE touching files.  If config.json cannot be
    // written, restore the in-memory entry and leave every file in place;
    // otherwise the next launch would load an archive whose saves are gone.
    [_archives removeObjectForKey:name];
    if (![self save]) {
        _archives[name] = archive;
        return NO;
    }

    for (NSString *rel in privateRels) {
        if ([otherPrivateRels containsObject:rel]) continue;  // shared with a survivor
        NSString *abs = [base stringByAppendingPathComponent:rel];
        if (![fm fileExistsAtPath:abs]) continue;
        NSError *removeError = nil;
        if (![fm removeItemAtPath:abs error:&removeError]) {
            NSLog(@"lw0717: failed to remove archive file %@: %@", rel, removeError);
        }
    }

    // If no other archive still uses this private directory, remove it when
    // empty; otherwise keep it (legacy archives shared the "nc1020" dir).
    NSString *dirAbs = [base stringByAppendingPathComponent:archive.directory ?: @""];
    BOOL dirStillUsed = NO;
    for (LWWQXArchive *other in _archives.allValues) {
        if ([other.directory isEqualToString:archive.directory]) {
            dirStillUsed = YES;
            break;
        }
    }
    if (!dirStillUsed && archive.directory.length) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:dirAbs isDirectory:&isDir] && isDir) {
            NSArray *remaining = [fm contentsOfDirectoryAtPath:dirAbs error:nil];
            if (remaining.count == 0) {
                [fm removeItemAtPath:dirAbs error:nil];
            }
        }
    }

    return YES;
}

- (BOOL)addArchive:(LWWQXArchive *)archive {
    if (!archive.name.length) return NO;

    BOOL inserted = (_archives[archive.name] == nil);
    if (inserted) {
        [_archives setObject:archive forKey:archive.name];
    }
    if ([self save]) return YES;

    if (inserted) {
        [_archives removeObjectForKey:archive.name];
    }
    return NO;
}

- (BOOL)updateArchive:(LWWQXArchive *)archive oldName:(NSString *)oldName {
    if (!archive.name.length) return NO;

    NSString *previousKey = oldName.length ? oldName : archive.name;
    LWWQXArchive *previous = _archives[previousKey];
    if (oldName.length && ![oldName isEqualToString:archive.name]) {
        [_archives removeObjectForKey:oldName];
    }
    [_archives setObject:archive forKey:archive.name];

    NSString *newKey = archive.name;
    if ([self save]) return YES;

    // Roll back in-memory state so a retry cannot leave a stale old key.
    [_archives removeObjectForKey:newKey];
    if (previous) {
        _archives[previousKey] = previous;
    }
    // Callers typically mutate the same LWWQXArchive instance in place before
    // calling updateArchive:; restore its name so a retry sees the old name
    // rather than a stale rename that no longer matches the dictionary key.
    if (archive == previous && ![newKey isEqualToString:previousKey]) {
        archive.name = previousKey;
    }
    return NO;
}

- (BOOL)save {
    NSMutableDictionary *dict = [[NSMutableDictionary alloc] init];
    for (NSString *name in self.archives.allKeys) {
        LWWQXArchive *archive = self.archives[name];
        [dict setValue:archive.toDictionary forKey:name];
    }
    NSError *jsonError = nil;
    NSData *resultData = [NSJSONSerialization dataWithJSONObject:dict
                                                        options:NSJSONWritingPrettyPrinted
                                                          error:&jsonError];
    if (!resultData) {
        NSLog(@"lw0717: archive JSON serialize failed: %@", jsonError);
        return NO;
    }
    NSString *path = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:@"config.json"];
    NSError *writeError = nil;
    BOOL ok = [resultData writeToFile:path options:NSDataWritingAtomic error:&writeError];
    if (!ok) {
        NSLog(@"lw0717: archive config write failed: %@", writeError);
    }
    return ok;
}

- (void)reloadFromDisk {
    [self load];
}

- (void)load {
    NSString *path = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:@"config.json"];
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:&readError];
    if (data.length == 0) {
        // A missing config.json is the normal first-launch state, not a
        // failure; only surface genuine read errors (permissions, I/O, ...).
        if (readError && readError.code != NSFileReadNoSuchFileError) {
            NSLog(@"lw0717: archive config read failed: %@", readError);
            LWDiagLog(@"CONFIG_LOAD", @"ok=0 reason=readFailed error=%@", readError.localizedDescription ?: @"");
        } else {
            LWDiagLog(@"CONFIG_LOAD", @"ok=1 absent=1 bytes=0 archives=0");
        }
        return;
    }
    NSError *jsonError = nil;
    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data
                                                        options:NSJSONReadingMutableContainers
                                                          error:&jsonError];
    if (![dict isKindOfClass:[NSDictionary class]]) {
        // Corrupt JSON used to silently wipe the whole archive list.  Keep
        // whatever is already loaded instead and surface the error.
        NSLog(@"lw0717: archive config JSON invalid, keeping existing archives: %@", jsonError);
        LWDiagLog(@"CONFIG_LOAD", @"ok=0 reason=invalidJSON bytes=%lu error=%@",
                  (unsigned long)data.length, jsonError.localizedDescription ?: @"");
        return;
    }
    [_archives removeAllObjects];
    for (NSString *name in dict.allKeys) {
        NSDictionary *entry = dict[name];
        if (![entry isKindOfClass:[NSDictionary class]]) {
            NSLog(@"lw0717: ignore invalid archive entry: %@", name);
            LWDiagLog(@"ARCHIVE_CONFIG", @"name=%@ invalidEntry=1", name);
            continue;
        }
        LWWQXArchive *archive = [[LWWQXArchive alloc] initWithDictionary:entry];
        if (archive) {
            archive.name = name;
            [_archives setValue:archive forKey:name];
            LWDiagLog(@"ARCHIVE_CONFIG", @"name=%@ machine=%ld romPoolRefs=%@ romPool=%@ directory=%@",
                      name, (long)archive.machine, archive.romPoolRefs ?: @{},
                      archive.romPoolName ?: @"", archive.directory ?: @"");
        }
    }
    LWDiagLog(@"CONFIG_LOAD", @"ok=1 absent=0 bytes=%lu archives=%lu",
              (unsigned long)data.length, (unsigned long)_archives.count);
}

@end
