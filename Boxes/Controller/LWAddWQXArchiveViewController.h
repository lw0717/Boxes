//
//  LWAddWQXArchiveViewController.h
//  NC1020
//
//  Created by lw0717 on 2024/4/21.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "LWWQXArchive.h"

NS_ASSUME_NONNULL_BEGIN

@interface LWAddWQXArchiveViewController : UIViewController

/// 编辑已有模拟器的名字 / 机型 / 文件配置。
/// 使用 [[self alloc] init] 保持原来的添加新模式。
- (instancetype)initWithArchive:(LWWQXArchive *)archive;

@end

NS_ASSUME_NONNULL_END
