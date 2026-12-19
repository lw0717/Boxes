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
    if (machine == 2) {
        rows = landscape ? [self bk4980LandscapeRows] : [self bk4980PortraitRows];
    } else if (machine == 1) {
        // Both orientations use the same role-grouped key order; only the
        // column count differs to fit the narrow landscape side panel.
        rows = landscape ? [self nc3000LandscapeRows] : [self nc3000PortraitRows];
    } else {
        rows = landscape ? [self nc1020LandscapeRows] : [self nc1020PortraitRows];
    }
    // Every function-area button uses the same style as 英汉 (kWQXKeyButtonFunction),
    // so the whole area shares one background color in light/dark mode.
    for (NSMutableArray *row in rows) {
        for (LWKeyItem *item in row) {
            item.buttonStyle = kWQXKeyButtonFunction;
        }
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

#pragma mark - BBK4980

// 4980 top machine keys use the core's 0x00-0x07 keycodes. ON/OFF (0x00)
// lives in the special area like the other machines.
- (NSArray *)bk4980MachineItems {
    NSMutableArray *items = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(items, 0x01, @"目录", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x02, @"双解", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x03, @"十万", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x04, @"汉英", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x05, @"对话", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x06, @"下载", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x07, @"发音", kWQXKeyButtonFunction);
    return items;
}

// F keys map to the 4980 dictionary/search functions.
- (NSArray *)bk4980FunctionKeyItems {
    NSMutableArray *items = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(items, 0x2a, @"F1 查找", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x2b, @"F2 插入", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x2c, @"F3 修改", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(items, 0x2d, @"F4 删除", kWQXKeyButtonFunction);
    return items;
}

- (NSMutableArray *)bk4980PortraitRows {
    NSMutableArray *rows = [self rowsFromItems:[self bk4980MachineItems] columns:7];
    [rows addObjectsFromArray:[self rowsFromItems:[self bk4980FunctionKeyItems] columns:4]];
    return rows;
}

- (NSMutableArray *)bk4980LandscapeRows {
    NSMutableArray *rows = [self rowsFromItems:[self bk4980MachineItems] columns:2];
    [rows addObjectsFromArray:[self rowsFromItems:[self bk4980FunctionKeyItems] columns:2]];
    return rows;
}

#pragma mark - NC3000

// NC3000 machine keys (英汉/AHD/…) use WQXNC3000KeyCode (0x40..0x4C) mapped
// by nc3000_keymap.h; ON/OFF is the exception and lives in the special area.

// Both orientations use the same key order, grouped by role:
//   1) machine keys: 英汉 AHD 剑桥 PDA 计算 时间 网络
//   2) sound keys:   发音 录音 复读 发音暂停 跟读 红外 报时
//   3) F keys:       F1 插入 F2 删除 F3 查找 F4 修改
- (NSArray *)nc3000GroupedItems {
    NSMutableArray *machine = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(machine, kWQXNC3000KeyEnglishChinese, @"英汉", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(machine, kWQXNC3000KeyAhd, @"AHD", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(machine, kWQXNC3000KeyCambridge, @"剑桥", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(machine, kWQXNC3000KeyPda, @"PDA", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(machine, kWQXNC3000KeyCalculator, @"计算", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(machine, kWQXNC3000KeyTime, @"时间", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(machine, kWQXNC3000KeyNetwork, @"网络", kWQXKeyButtonFunction);

    NSMutableArray *sound = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(sound, 0x15, @"发音", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(sound, kWQXNC3000KeyRecord, @"录音", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(sound, kWQXNC3000KeyRepeat, @"复读", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(sound, kWQXNC3000KeyPauseVoice, @"发音暂停", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(sound, kWQXNC3000KeyFollowRead, @"跟读", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(sound, kWQXNC3000KeyInfrared, @"红外", kWQXKeyButtonFunction);
    ADD_ITEM_TO_ROW(sound, 0x14, @"报时", kWQXKeyButtonNormal);

    NSMutableArray *function = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(function, 0x10, @"F1 插入", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(function, 0x11, @"F2 删除", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(function, 0x12, @"F3 查找", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(function, 0x13, @"F4 修改", kWQXKeyButtonNormal);

    return @[machine, sound, function];
}

// Landscape side panel is narrow: keep the portrait group order but lay each
// group out in 4 columns (wider buttons) and concatenate the resulting rows.
- (NSMutableArray *)nc3000LandscapeRows {
    NSMutableArray *rows = [[NSMutableArray alloc] init];
    for (NSArray *group in [self nc3000GroupedItems]) {
        [rows addObjectsFromArray:[self rowsFromItems:group columns:4]];
    }
    return rows;
}

// Portrait shows each role group as a single full-width row.
- (NSMutableArray *)nc3000PortraitRows {
    NSMutableArray *rows = [[NSMutableArray alloc] init];
    for (NSArray *group in [self nc3000GroupedItems]) {
        [rows addObject:[group mutableCopy]];
    }
    return rows;
}

@end
