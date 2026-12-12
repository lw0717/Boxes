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

@interface LWWQXArchiveManager ()

@property (nonatomic, strong, readwrite) NSMutableDictionary *archives;

@end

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
        // One-time, content-addressed migration: legacy archives carry a
        // private ROM copy; dedupe them into the shared pool and persist.
        if ([LWWQXRomPool migrateArchivesToPool:self.archives.allValues error:nil]) {
            [self save];
        }
        [self migrateLegacyPreferencesIfNeeded];
    }
    return self;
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
    if (archive.statesPath.length) [privateRels addObject:archive.statesPath];
    if (archive.autoStatesPath.length) [privateRels addObject:archive.autoStatesPath];
    if (archive.norFlashPath.length) [privateRels addObject:archive.norFlashPath];
    if (archive.flsPath.length) [privateRels addObject:archive.flsPath];

    // Legacy archives can share a directory AND the same default file names,
    // so two archives may resolve to the exact same private file.  Never delete
    // a file that another surviving archive also points at.
    NSMutableSet<NSString *> *otherPrivateRels = [NSMutableSet set];
    for (LWWQXArchive *other in _archives.allValues) {
        if (other == archive) continue;
        if (other.statesPath.length) [otherPrivateRels addObject:other.statesPath];
        if (other.autoStatesPath.length) [otherPrivateRels addObject:other.autoStatesPath];
        if (other.norFlashPath.length) [otherPrivateRels addObject:other.norFlashPath];
        if (other.flsPath.length) [otherPrivateRels addObject:other.flsPath];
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
        if (other == archive) continue;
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

    [_archives removeObjectForKey:name];
    return [self save];
}

- (void)addArchive:(LWWQXArchive *)archive {
    if ([_archives objectForKey:archive.name] == Nil) {
        [_archives setObject:archive forKey:archive.name];
    }
    [self save];
}

- (void)updateArchive:(LWWQXArchive *)archive oldName:(NSString *)oldName {
    if (!archive.name.length) {
        return;
    }
    if (oldName.length && ![oldName isEqualToString:archive.name]) {
        [_archives removeObjectForKey:oldName];
    }
    [_archives setObject:archive forKey:archive.name];
    [self save];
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

- (void)load {
    NSString *path = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:@"config.json"];
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:&readError];
    if (data.length == 0) {
        if (readError) NSLog(@"lw0717: archive config read failed: %@", readError);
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
        return;
    }
    [_archives removeAllObjects];
    for (NSString *name in dict.allKeys) {
        NSDictionary *entry = dict[name];
        if (![entry isKindOfClass:[NSDictionary class]]) {
            NSLog(@"lw0717: ignore invalid archive entry: %@", name);
            continue;
        }
        LWWQXArchive *archive = [[LWWQXArchive alloc] initWithDictionary:entry];
        if (archive) {
            archive.name = name;
            [_archives setValue:archive forKey:name];
        }
    }
}

@end
