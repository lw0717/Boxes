//
//  LWWQXArchiveManager.m
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "UIColor+LW.h"
#import "LWWQXArchive.h"

// Pure archive persistence.  No emulator / C++ headers here — all core
// interaction lives in LWWQXMachineBackend.

/// Posted on the main queue after the background ROM-pool migration finishes.
/// Observers should reload archive/pool lists.
extern NSNotificationName const LWWQXArchiveMigrationDidFinishNotification;

@interface LWWQXArchiveManager : NSObject

@property (nonatomic, readonly) NSDictionary *archives;
/// YES while the one-time ROM-pool migration is running in the background.
@property (nonatomic, readonly) BOOL migratingRomPool;

+ (instancetype)sharedInstance;

- (LWWQXArchive *)archiveWithName:(NSString *)name;

/// Returns NO if config.json could not be written; the in-memory change is
/// rolled back so the caller can keep the editor open and retry.
- (BOOL)addArchive:(LWWQXArchive *)archive;
/// 保存编辑结果；名字变更时同时迁移 config.json 的 key。失败时回滚内存状态。
- (BOOL)updateArchive:(LWWQXArchive *)archive oldName:(NSString *)oldName;
/// Remove an archive from config and delete its private save/flash files.
/// Shared ROM-pool firmware is never deleted (other archives may use it).
/// Returns NO only if config.json could not be written.
- (BOOL)removeArchiveNamed:(NSString *)name;

- (BOOL)save;
/// Re-read config.json after a backup restore.  Called on the main queue.
- (void)reloadFromDisk;

/// One-time migration from the old global NSUserDefaults preferences
/// (LWSpeedUp / LWAudioMuted) into every existing archive.  Applied on load.
/// Keys are kept if no archives are loaded yet (retry on a later launch) or
/// if saving fails; cleared once applied.  Never overwrites a per-archive
/// value the user already set.  Safe to call multiple times. Returns YES if
/// the archives were modified.
- (BOOL)migrateLegacyPreferencesIfNeeded;

@end
