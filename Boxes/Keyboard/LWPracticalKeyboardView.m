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
    if (machine == 2) return [self bk4980Rows];
    return (machine == 1) ? [self nc3000Rows] : [self nc1020Rows];
}

#pragma mark - BBK4980

// 4980 keycodes come from the vendored core's `_key` enum. Unlike NC1020,
// digits are SEPARATE keycodes (0x08-0x0f = 1..8, 0x30 = 9, 0x31 = 0), not
// overlaid on the letter keys. Each keycode gets its own button so no input
// is unreachable. 0x00 power lives in the special area; 0x01-0x07 and
// 0x2a-0x2d live in the function area.
- (NSMutableArray *)bk4980Rows {
    NSMutableArray *rows = [[NSMutableArray alloc] init];
    NSMutableArray *row;

    // Letters (QWERTY): 0x10-0x17, 0x32(O), 0x33(P)
    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x10, @"Q", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x11, @"W", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x12, @"E", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x13, @"R", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x14, @"T", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x15, @"Y", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x16, @"U", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x17, @"I", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x32, @"O", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x33, @"P", kWQXKeyButtonNormal);
    [rows addObject:row];

    // Letters (ASDF): 0x18-0x1f, 0x34(L), plus Enter 0x2f
    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x18, @"A", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x19, @"S", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1a, @"D", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1b, @"F", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1c, @"G", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1d, @"H", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1e, @"J", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x1f, @"K", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x34, @"L", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2f, @"回车", kWQXKeyButtonPrimary);
    [rows addObject:row];

    // Letters (ZXCVBNM) + 中英/帮助/输入法
    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x21, @"Z", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x22, @"X", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x23, @"C", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x24, @"V", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x25, @"B", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x26, @"N", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x27, @"M", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x28, @"中英", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x29, @"帮助", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x20, @"输入法", kWQXKeyButtonNormal);
    [rows addObject:row];

    // Digits: 1-8 = 0x08-0x0f, 9 = 0x30, 0 = 0x31
    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x08, @"1", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x09, @"2", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x0a, @"3", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x0b, @"4", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x0c, @"5", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x0d, @"6", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x0e, @"7", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x0f, @"8", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x30, @"9", kWQXKeyButtonNumber);
    ADD_ITEM_TO_ROW(row, 0x31, @"0", kWQXKeyButtonNumber);
    [rows addObject:row];

    // Space / arrows / page keys / exit
    row = [[NSMutableArray alloc] init];
    ADD_ITEM_TO_ROW(row, 0x36, @"空格", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x37, @"←", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x35, @"↑", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x38, @"↓", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x39, @"→", kWQXKeyButtonPrimary);
    ADD_ITEM_TO_ROW(row, 0x3a, @"PgUp", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x3b, @"PgDn", kWQXKeyButtonNormal);
    ADD_ITEM_TO_ROW(row, 0x2e, @"跳出", kWQXKeyButtonPrimary);
    [rows addObject:row];
    return rows;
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
