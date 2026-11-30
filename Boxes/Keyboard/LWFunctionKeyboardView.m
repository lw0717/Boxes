//
//  LWFunctionKeyboardView.m
//  NC1020
//

#import "LWFunctionKeyboardView.h"
#import "LWKeyItem.h"

#define ADD_ITEM_TO_ROW(row, keyCode, title, style) [row addObject:[[LWKeyItem alloc] initWithTitle:title andKeyCode:keyCode andButtonStyle:style]];

@implementation LWFunctionKeyboardView

- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape {
    NSMutableArray *rows;
    if (machine == 1) {
        rows = [self nc3000RowsForLandscape:landscape];
    } else {
        rows = landscape ? [self nc1020LandscapeRows] : [self nc1020PortraitRows];
    }
    return [super initWithFrame:frame andRows:rows];
}

#pragma mark - NC1020

// Verified against pics/NC1020.png: seven machine keys on the top row and
// F1..F4 on the right of the LCD.  ON/OFF is a separate round key on the real
// unit, so it lives in the special area instead of this function area.
- (NSArray *)nc1020MachineItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"英汉" andKeyCode:0x0B andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"名片" andKeyCode:0x0C andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"计算" andKeyCode:0x0D andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"行程" andKeyCode:0x0A andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"测验" andKeyCode:0x09 andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"时间" andKeyCode:0x08 andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"网络" andKeyCode:0x0E andButtonStyle:kWQXKeyButtonFunction]
    ];
}

- (NSArray *)nc1020FunctionKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"F1 插入" andKeyCode:0x10 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"F2 删除" andKeyCode:0x11 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"F3 查设" andKeyCode:0x12 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"F4 修改" andKeyCode:0x13 andButtonStyle:kWQXKeyButtonNormal]
    ];
}

- (NSMutableArray *)rowsFromItems:(NSArray *)items columns:(NSUInteger)columns {
    NSMutableArray *rows = [[NSMutableArray alloc] init];
    NSMutableArray *row = nil;
    for (NSUInteger i = 0; i < items.count; ++i) {
        if (i % columns == 0) {
            row = [[NSMutableArray alloc] init];
            [rows addObject:row];
        }
        [row addObject:items[i]];
    }
    return rows;
}

- (NSMutableArray *)nc1020PortraitRows {
    NSMutableArray *rows = [self rowsFromItems:[self nc1020MachineItems] columns:7];
    [rows addObjectsFromArray:[self rowsFromItems:[self nc1020FunctionKeyItems] columns:4]];
    return rows;
}

- (NSMutableArray *)nc1020LandscapeRows {
    NSMutableArray *rows = [self rowsFromItems:[self nc1020MachineItems] columns:2];
    [rows addObjectsFromArray:[self rowsFromItems:[self nc1020FunctionKeyItems] columns:2]];
    return rows;
}

#pragma mark - NC3000

// All real NC3000 machine keys live in the function area for now.  The
// reference core gives the top-panel/joystick keys keycode 0x00, so they use
// WQXNC3000KeyCode (0x40..0x4C) mapped by nc3000_keymap.h.
- (NSArray *)nc3000Items {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"网络" andKeyCode:kWQXNC3000KeyNetwork andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"PDA" andKeyCode:kWQXNC3000KeyPda andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"计算" andKeyCode:kWQXNC3000KeyCalculator andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"时间" andKeyCode:kWQXNC3000KeyTime andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"开/关" andKeyCode:kWQXNC3000KeyPower andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"英汉" andKeyCode:kWQXNC3000KeyEnglishChinese andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"AHD" andKeyCode:kWQXNC3000KeyAhd andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"剑桥" andKeyCode:kWQXNC3000KeyCambridge andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"F1 插入" andKeyCode:0x10 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"F2 删除" andKeyCode:0x11 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"F3 查找" andKeyCode:0x12 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"F4 修改" andKeyCode:0x13 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"报时" andKeyCode:0x14 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"发音" andKeyCode:0x15 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"录音" andKeyCode:kWQXNC3000KeyRecord andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"复读" andKeyCode:kWQXNC3000KeyRepeat andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"发音暂停" andKeyCode:kWQXNC3000KeyPauseVoice andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"红外" andKeyCode:kWQXNC3000KeyInfrared andButtonStyle:kWQXKeyButtonFunction],
        [[LWKeyItem alloc] initWithTitle:@"跟读" andKeyCode:kWQXNC3000KeyFollowRead andButtonStyle:kWQXKeyButtonFunction]
    ];
}

// The landscape side panel is narrow, so use fewer columns (wider buttons)
// than in the full-width portrait strip.
- (NSMutableArray *)nc3000RowsForLandscape:(BOOL)landscape {
    return [self rowsFromItems:[self nc3000Items] columns:(landscape ? 4 : 6)];
}

@end
