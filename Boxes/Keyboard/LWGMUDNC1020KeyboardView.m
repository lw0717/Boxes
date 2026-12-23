//
//  LWGMUDNC1020KeyboardView.m
//  NC1020
//

#import "LWGMUDNC1020KeyboardView.h"

@implementation LWGMUDNC1020KeyboardView

// Display order: (返回, 飞行, 切换) above (确定, 菜单, 保存).
- (NSArray<LWKeyItem *> *)rightPanelKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"返回" andKeyCode:0x3B andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"飞行" andKeyCode:0x10 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"切换" andKeyCode:kWQXCustomKeyCodeSwitch andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"确定" andKeyCode:0x1D andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"菜单" andKeyCode:0x13 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonNormal]
    ];
}

@end
