//
//  LWSpecialKeyboardView.m
//  NC1020
//

#import "LWSpecialKeyboardView.h"
#import "LWKeyItem.h"
#import "LWWQXArchive.h"

@implementation LWSpecialKeyboardView

// NC1020 and NC3000 share the same seven actions in the same order; only the
// power keycode differs (NC1020 0x0F is ON/OFF, NC3000 uses its own code).
- (NSArray *)specialItemsForMachine:(LWWQXMachineType)machine {
    // NC1020 power 0x0F, NC3000 its own code, BBK4980 KEY_ON_OFF 0x00.
    NSInteger powerCode = 0x0F;
    if (machine == LWWQXMachineTypeNC3000) powerCode = kWQXNC3000KeyPower;
    else if (machine == LWWQXMachineTypeBK4980) powerCode = 0x00;
    return @[
        [[LWKeyItem alloc] initWithTitle:@"电源" andKeyCode:powerCode andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"读档" andKeyCode:kWQXCustomKeyCodeLoad andButtonStyle:kWQXKeyButtonSystem],
        [[LWKeyItem alloc] initWithTitle:@"原速" andKeyCode:kWQXCustomKeyCodeSpeedReset andButtonStyle:kWQXKeyButtonSystem],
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

- (instancetype)initWithFrame:(CGRect)frame machine:(LWWQXMachineType)machine landscape:(BOOL)landscape {
    NSArray *items = [self specialItemsForMachine:machine];
    NSMutableArray *rows;
    if (landscape) {
        // Landscape: power sits on its own row; the other six use a 2-column grid.
        rows = [[NSMutableArray alloc] init];
        [rows addObject:[[NSMutableArray alloc] initWithObjects:items.firstObject, nil]];
        NSArray *rest = [items subarrayWithRange:NSMakeRange(1, items.count - 1)];
        [rows addObjectsFromArray:[self rowsFromItems:rest columns:2]];
    } else {
        // Portrait: iPhone and iPad share the same layout — all seven in one row.
        rows = [[NSMutableArray alloc] initWithObjects:[items mutableCopy], nil];
    }
    return [super initWithFrame:frame andRows:rows];
}

@end
