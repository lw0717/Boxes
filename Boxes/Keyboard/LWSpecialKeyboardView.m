//
//  LWSpecialKeyboardView.m
//  NC1020
//

#import "LWSpecialKeyboardView.h"
#import "LWKeyItem.h"

#define ADD_ITEM_TO_ROW(row, keyCode, title, style) [row addObject:[[LWKeyItem alloc] initWithTitle:title andKeyCode:keyCode andButtonStyle:style]];

@implementation LWSpecialKeyboardView

- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape {
    NSMutableArray *rows;
    if (machine == 1) {
        rows = [self nc3000Rows];
    } else {
        rows = landscape ? [self nc1020LandscapeRows] : [self nc1020PortraitRows];
    }
    return [super initWithFrame:frame andRows:rows];
}

#pragma mark - NC1020

// F1..F4 now belong to the function area.  ON/OFF is a real NC1020 key but
// its effect here is "exit emulator", so it sits with the emulator buttons.
- (NSArray *)nc1020SpecialItems {
    // 排列顺序：电源 - 保存 - 读档 - 还原原速 - 加速 - 静音 - 切换
    return @[
        [[LWKeyItem alloc] initWithTitle:@"电源" andKeyCode:0x0F andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"读档" andKeyCode:kWQXCustomKeyCodeLoad andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"还原" andKeyCode:kWQXCustomKeyCodeSpeedReset andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"加速" andKeyCode:kWQXCustomKeyCodeSeppdup andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"静音" andKeyCode:kWQXCustomKeyCodeMute andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"切换" andKeyCode:kWQXCustomKeyCodeSwitch andButtonStyle:kWQXKeyButtonSystem]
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
    return [self rowsFromItems:[self nc1020SpecialItems] columns:4];
}

// Landscape: 2 columns in the right panel.
- (NSMutableArray *)nc1020LandscapeRows {
    return [self rowsFromItems:[self nc1020SpecialItems] columns:2];
}

#pragma mark - NC3000

// NC3000 system buttons: emulator actions plus ON/OFF, matching NC1020's
// special area.  All other real machine keys stay in the function area.
- (NSMutableArray *)nc3000Rows {
    NSMutableArray *rows = [[NSMutableArray alloc] init];
    NSMutableArray *row;

    // 排列顺序：电源/保存、读档/还原原速、加速/静音、切换，横屏侧栏每行 2 个。
    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, kWQXNC3000KeyPower, @"电源", kWQXKeyButtonSystem);
    ADD_ITEM_TO_ROW(row, kWQXCustomKeyCodeSave, @"保存", kWQXKeyButtonSystem);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, kWQXCustomKeyCodeLoad, @"读档", kWQXKeyButtonSystem);
    ADD_ITEM_TO_ROW(row, kWQXCustomKeyCodeSpeedReset, @"还原", kWQXKeyButtonSystem);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, kWQXCustomKeyCodeSeppdup, @"加速", kWQXKeyButtonSystem);
    ADD_ITEM_TO_ROW(row, kWQXCustomKeyCodeMute, @"静音", kWQXKeyButtonSystem);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, kWQXCustomKeyCodeSwitch, @"切换", kWQXKeyButtonSystem);
    [rows addObject:row];
    return rows;
}

@end
