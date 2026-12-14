//
//  SceneDelegate.mm
//  Boxes
//
//  Created by lw0717 on 2026/10/8.
//  Copyright © 2026 lw0717. All rights reserved.
//

#import "SceneDelegate.h"
#import "LWWQXArchiveManagerViewController.h"
#import "LWEmulationRunner.h"
#import "LWThemeManager.h"

@implementation SceneDelegate

#pragma mark - UISceneSession Lifecycle

// 场景初始化（创建窗口）
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    // 确保场景是窗口场景（排除其他类型场景）
    if ([scene isKindOfClass:[UIWindowScene class]]) {
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        // initWithWindowScene: 会让 UIKit 管理窗口尺寸，无需手动设置 frame。
        self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
        // 用户在设置里选择的主题（跟随系统 / 浅色 / 深色）作用于整个窗口。
        [[LWThemeManager sharedManager] applyToWindow:self.window];
        // 设置根视图控制器
        LWWQXArchiveManagerViewController *vc = [[LWWQXArchiveManagerViewController alloc] init];
        UINavigationController *rootViewController = [[UINavigationController alloc] initWithRootViewController:vc];
        rootViewController.navigationBar.tintColor = [UIColor labelColor];
        [self.window setBackgroundColor:[UIColor systemBackgroundColor]];
        [self.window setRootViewController:rootViewController];
        // 显示窗口
        [self.window makeKeyAndVisible];
    }
}

// 场景即将失活（进入后台、控制中心、来电等）：暂停模拟器并保存自动存档。
// 用 active/inactive 而非 foreground/background，才能覆盖临时打断。
- (void)sceneWillResignActive:(UIScene *)scene {
    [[NSNotificationCenter defaultCenter] postNotificationName:LWEmulatorSuspendNotification object:nil];
}

// 场景重新活跃：恢复模拟器。启动时 runner 已在 viewDidLoad 起好，这里幂等。
- (void)sceneDidBecomeActive:(UIScene *)scene {
    [[NSNotificationCenter defaultCenter] postNotificationName:LWEmulatorResumeNotification object:nil];
}

// 场景即将断开会话：释放场景持有的窗口与视图树。
- (void)sceneDidDisconnect:(UIScene *)scene {
    self.window = nil;
}

@end
