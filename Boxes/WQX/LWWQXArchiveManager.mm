//
//  LWWQXArchiveManager.m
//  NC1020
//
//  Created by eric on 15/8/25.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXArchiveManager.h"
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

- (LWWQXArchive *)archiveCopyFrom:(LWWQXArchive *)archive withNewName:(NSString *)name {

    NSString *documentPath = [LWFileTools documentDirectoryPath];
    NSString *newArchiveDirectoryPath = [documentPath stringByAppendingPathComponent:@"nc1020"];
    BOOL isDir;
    if (![LWFileTools fileExistsAtPath:newArchiveDirectoryPath isDirectory:&isDir]) {
        [LWFileTools createDirectoryAtPath:newArchiveDirectoryPath error:Nil];
    }

    LWWQXArchive *newArchive = [[LWWQXArchive alloc] initWithName:name directory:@"nc1020"];

    NSString *srcRomPath;
    NSString *srcNorFlashPath;
    NSString *srcStatesPath;
    NSString *romDirectoryPath = [LWFileTools documentDirectoryPath];

    if (archive != Nil) {
        srcRomPath = [documentPath stringByAppendingPathComponent:archive.romPath];
        srcNorFlashPath = [documentPath stringByAppendingPathComponent:archive.norFlashPath];
        srcStatesPath = [documentPath stringByAppendingPathComponent:archive.statesPath];
    } else {
        srcRomPath = [romDirectoryPath stringByAppendingPathComponent:@"obj_lu.bin"];
        srcNorFlashPath = [romDirectoryPath stringByAppendingPathComponent:@"nc1020.fls"];
        srcStatesPath = [romDirectoryPath stringByAppendingPathComponent:@"nc1020.sts"];
    }

    NSError *error = nil;
    // Each destination is checked independently — checking romPath for all four
    // (the old bug) meant fls/nor/states were never copied.
    NSString *romPath = [documentPath stringByAppendingPathComponent:newArchive.romPath];
    if (![LWFileTools fileExistsAtPath:romPath isDirectory:&isDir]) {
        [LWFileTools copyItemAtPath:srcRomPath toPath:romPath error:&error];
        if (error) NSLog(@"lw0717: copy rom failed: %@", error), error = nil;
    }

    NSString *flsPath = [documentPath stringByAppendingPathComponent:newArchive.flsPath];
    if (![LWFileTools fileExistsAtPath:flsPath isDirectory:&isDir]) {
        [LWFileTools copyItemAtPath:srcNorFlashPath toPath:flsPath error:&error];
        if (error) NSLog(@"lw0717: copy fls failed: %@", error), error = nil;
    }

    NSString *norFlashPath = [documentPath stringByAppendingPathComponent:newArchive.norFlashPath];
    if (![LWFileTools fileExistsAtPath:norFlashPath isDirectory:&isDir]) {
        [LWFileTools copyItemAtPath:srcNorFlashPath toPath:norFlashPath error:&error];
        if (error) NSLog(@"lw0717: copy norFlash failed: %@", error), error = nil;
    }

    NSString *statesPath = [documentPath stringByAppendingPathComponent:newArchive.statesPath];
    if (![LWFileTools fileExistsAtPath:statesPath isDirectory:&isDir]) {
        [LWFileTools copyItemAtPath:srcStatesPath toPath:statesPath error:&error];
        if (error) NSLog(@"lw0717: copy states failed: %@", error), error = nil;
    }

    // Copy the auto-resume snapshot too, so a duplicated archive resumes at
    // the same point.  Fresh archives have no auto file to copy.
    if (archive != Nil) {
        NSString *srcAutoPath = [documentPath stringByAppendingPathComponent:archive.autoStatesPath];
        NSString *autoPath = [documentPath stringByAppendingPathComponent:newArchive.autoStatesPath];
        if ([LWFileTools fileExistsAtPath:srcAutoPath isDirectory:&isDir] &&
            ![LWFileTools fileExistsAtPath:autoPath isDirectory:&isDir]) {
            [LWFileTools copyItemAtPath:srcAutoPath toPath:autoPath error:&error];
            if (error) NSLog(@"lw0717: copy auto states failed: %@", error), error = nil;
        }
    }

    return newArchive;
}

- (void)removeAllArchives {
    [_archives removeAllObjects];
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
