//
//  LWPracticalKeyboardView.m
//  NC1020
//

#import "LWPracticalKeyboardView.h"
#import "LWKeyItem.h"

#define ADD_ITEM_TO_ROW(row, keyCode, title, style) [row addObject:[[LWKeyItem alloc] initWithTitle:title andKeyCode:keyCode andButtonStyle:style]];

@implementation LWPracticalKeyboardView

- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine {
    return [super initWithFrame:frame andRows:[self rowsForMachine:machine]];
}

- (NSMutableArray *)rowsForMachine:(NSInteger)machine {
    return (machine == 1) ? [self nc3000Rows] : [self nc1020Rows];
}

#pragma mark - NC1020

- (NSMutableArray *)nc1020Rows {
    NSMutableArray *rows = [[NSMutableArray alloc] init];
    NSMutableArray *row;

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x20, @"Q", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x21, @"W", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x22, @"E", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x23, @"R", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x24, @"T 7", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x25, @"Y 8", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x26, @"U 9", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x27, @"I", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x18, @"O", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1C, @"P", kWQXKeyButtonNormal);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x28, @"A", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x29, @"S", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2A, @"D", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2B, @"F", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2C, @"G 4", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x2D, @"H 5", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x2E, @"J 6", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x2F, @"K", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x19, @"L", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1D, @"Enter", kWQXKeyButtonPrimary);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x30, @"Z", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x31, @"X", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x32, @"C", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x33, @"V", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x34, @"B 1", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x35, @"N 2", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x36, @"M 3", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x37, @"PgUp", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1A, @"↑", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x1E, @"PgDn", kWQXKeyButtonNormal);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x38, @"Help", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x39, @"Shift", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3A, @"Caps", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3B, @"Esc", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x3C, @"0", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x3D, @".", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3E, @"=", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3F, @"←", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x1B, @"↓", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x1F, @"→", kWQXKeyButtonPrimary);
    [rows addObject:row];
    return rows;
}

#pragma mark - NC3000

// Mirrors the NC3000 front panel: col 4 Q..I, col 5 A..K, col 6 Z..⇞,
// col 7 function row, col 1 O/L/↑/↓/P/输入/⇟/→ on the right-hand side.
- (NSMutableArray *)nc3000Rows {
    NSMutableArray *rows = [[NSMutableArray alloc] init];
    NSMutableArray *row;

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x20, @"Q", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x21, @"W", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x22, @"E", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x23, @"R", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x24, @"T 7", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x25, @"Y 8", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x26, @"U 9", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x27, @"I", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x18, @"O", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1C, @"P", kWQXKeyButtonNormal);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x28, @"A", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x29, @"S", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2A, @"D", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2B, @"F", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2C, @"G 4", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x2D, @"H 5", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x2E, @"J 6", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x2F, @"K", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x19, @"L", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1D, @"输入", kWQXKeyButtonPrimary);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x30, @"Z", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x31, @"X", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x32, @"C", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x33, @"V", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x34, @"B 1", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x35, @"N 2", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x36, @"M 3", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x37, @"⇞", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1A, @"↑", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x1E, @"⇟", kWQXKeyButtonNormal);
    [rows addObject:row];

    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x38, @"求助", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x39, @"中英数", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3A, @"输入法", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3B, @"跳出", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x3C, @"符号 0", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x3D, @".", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3E, @"空格", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3F, @"←", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x1B, @"↓", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x1F, @"→", kWQXKeyButtonPrimary);
    [rows addObject:row];
    return rows;
}

@end
