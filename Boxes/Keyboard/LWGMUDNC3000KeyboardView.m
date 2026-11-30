//
//  LWGMUDNC3000KeyboardView.m
//  NC1020
//

#import "LWGMUDNC3000KeyboardView.h"

@implementation LWGMUDNC3000KeyboardView

// NC3000 uses the real top-panel keys here.  The NC1020 codes 0x3B / 0x13 /
// 0x10 would land on NC3000's matrix column 1/2 instead.
- (NSArray<LWKeyItem *> *)rightPanelKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"输入" andKeyCode:0x1D andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"系统" andKeyCode:kWQXNC3000KeyTime andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"英汉" andKeyCode:kWQXNC3000KeyEnglishChinese andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"网络" andKeyCode:kWQXNC3000KeyNetwork andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"切换" andKeyCode:kWQXCustomKeyCodeSwitch andButtonStyle:kWQXKeyButtonNormal]
    ];
}

@end
