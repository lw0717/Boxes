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

@interface LWWQXArchiveManager : NSObject

@property (nonatomic, readonly) NSDictionary *archives;

+ (instancetype)sharedInstance;

- (LWWQXArchive *)archiveWithName:(NSString *)name;
- (LWWQXArchive *)archiveCopyFrom:(LWWQXArchive *)archive withNewName:(NSString *)name;

- (void)addArchive:(LWWQXArchive *)archive;
/// 保存编辑结果；名字变更时同时迁移 config.json 的 key。
- (void)updateArchive:(LWWQXArchive *)archive oldName:(NSString *)oldName;
- (void)removeAllArchives;

- (BOOL)save;

@end
