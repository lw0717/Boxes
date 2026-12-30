//
//  LWGMUDNC1020KeyboardView.m
//  NC1020
//

#import "LWGMUDNC1020KeyboardView.h"

@implementation LWGMUDNC1020KeyboardView

// Display order: (返回, 飞行) above (确定, 菜单).
// 切换 and 保存 are placed in the upper corners by LWGMUDKeyboardView.
- (NSArray<LWKeyItem *> *)rightPanelKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"返回" andKeyCode:0x3B andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"飞行" andKeyCode:0x10 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"确定" andKeyCode:0x1D andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"菜单" andKeyCode:0x13 andButtonStyle:kWQXKeyButtonNormal]
    ];
}

@end
