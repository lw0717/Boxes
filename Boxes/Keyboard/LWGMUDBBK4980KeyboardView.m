//
//  LWGMUDBBK4980KeyboardView.m
//  NC1020
//
//  BBK4980 keycodes come from gam4980's KEY_* enum (src/libretro.c:504-566).
//  They do NOT share the NC1020/NC3000 matrix positions: e.g. 0x30 on 4980 is
//  digit 9, not NC1020's Z key, and 0x1A is letter D, not Up.
//

#import "LWGMUDBBK4980KeyboardView.h"

@implementation LWGMUDBBK4980KeyboardView

- (NSArray<LWKeyItem *> *)directionKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"上" andKeyCode:0x35 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"下" andKeyCode:0x38 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"左" andKeyCode:0x37 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"右" andKeyCode:0x39 andButtonStyle:kWQXKeyButtonNormal]
    ];
}

// Minimal game controls: 输入/跳出 are the real machine's confirm/back keys,
// 0x3A/0x3B are PgUp/PgDn (KEY_PGUP/KEY_PGDN in gam4980's KEY_* enum).
// 菜单(目录) and 帮助 are intentionally omitted — in-game actions on 4980 are
// reached through the machine's own menus.
// Display order (3x2): (返回, PgUp, 切换) above (确定, PgDn, 保存).
- (NSArray<LWKeyItem *> *)rightPanelKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"返回" andKeyCode:0x2E andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"PgUp" andKeyCode:0x3A andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"切换" andKeyCode:kWQXCustomKeyCodeSwitch andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"确定" andKeyCode:0x2F andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"PgDn" andKeyCode:0x3B andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonNormal]
    ];
}

@end
