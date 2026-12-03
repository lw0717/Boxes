//
//  SceneDelegate.mm
//  Boxes
//
//  Created by lw0717 on 2026/10/8.
//  Copyright © 2026 lw0717. All rights reserved.
//

#import "SceneDelegate.h"
#import "LWWQXArchiveManagerViewController.h"
#import "LWThemeManager.h"

@implementation SceneDelegate

#pragma mark - UISceneSession Lifecycle

// 场景初始化（创建窗口）
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    // 确保场景是窗口场景（排除其他类型场景）
    if ([scene isKindOfClass:[UIWindowScene class]]) {
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        // 创建窗口并绑定到当前场景
        self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
        self.window.frame = windowScene.coordinateSpace.bounds;
        // 用户在设置里选择的主题（跟随系统 / 浅色 / 深色）作用于整个窗口。
        [[LWThemeManager sharedManager] applyToWindow:self.window];
        // 设置根视图控制器
        LWWQXArchiveManagerViewController *vc = [[LWWQXArchiveManagerViewController alloc] init];
        UINavigationController *rootViewController = [[UINavigationController alloc] initWithRootViewController:vc];
        rootViewController.navigationBar.tintColor = [UIColor labelColor];
        // 设置根视图控制器
        [self.window setBackgroundColor:[UIColor systemBackgroundColor]];
        [self.window setRootViewController:rootViewController];
        // 显示窗口
        [self.window makeKeyAndVisible];
    }
}

// 场景即将进入前台：通知当前可见的模拟器恢复运行
- (void)sceneWillEnterForeground:(UIScene *)scene {
    // 后台期间系统外观可能变化，重新应用一次用户选择的主题。
    [[LWThemeManager sharedManager] applyToAllWindows];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LWEmulatorResumeNotification" object:nil];
}

// 场景已进入后台：通知模拟器保存状态并挂起，避免后台空转
- (void)sceneDidEnterBackground:(UIScene *)scene {
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LWEmulatorSuspendNotification" object:nil];
}

// 场景即将断开会话（如用户关闭窗口，或系统回收资源）
- (void)sceneDidDisconnect:(UIScene *)scene {
    // 清理操作：释放场景专属资源（如注销监听、关闭网络连接）
    // 注意：此时窗口已不可见，无需处理 UI
}

@end
