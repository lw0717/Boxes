//
//  LWHardwareInputMapping.m
//  Boxes
//

#import "LWHardwareInputMapping.h"
#import "LWKeyItem.h"

@implementation LWHardwareInputMapping

// HID keyboard usage -> emulated key code.  The NC1020 and NC3000 share the
// same letter/digit matrix positions; machine-specific overrides are applied
// below only where they differ.
static NSDictionary<NSNumber *, NSNumber *> *LWHIDMap(void) {
    static NSDictionary *map;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        map = @{
            // Q W E R T Y U I O P
            @(0x14): @(0x20), @(0x1A): @(0x21), @(0x08): @(0x22), @(0x15): @(0x23),
            @(0x17): @(0x24), @(0x1C): @(0x25), @(0x18): @(0x26), @(0x0C): @(0x27),
            @(0x12): @(0x18), @(0x13): @(0x1C),
            // A S D F G H J K L
            @(0x04): @(0x28), @(0x16): @(0x29), @(0x07): @(0x2A), @(0x09): @(0x2B),
            @(0x0A): @(0x2C), @(0x0B): @(0x2D), @(0x0D): @(0x2E), @(0x0E): @(0x2F),
            @(0x0F): @(0x19),
            // Z X C V B N M
            @(0x1D): @(0x30), @(0x1B): @(0x31), @(0x06): @(0x32), @(0x19): @(0x33),
            @(0x05): @(0x34), @(0x10): @(0x35), @(0x11): @(0x36),
            // Number row (shares the letter key positions on the real machine)
            @(0x1E): @(0x34), @(0x1F): @(0x35), @(0x20): @(0x36), @(0x21): @(0x2C),
            @(0x22): @(0x2D), @(0x23): @(0x2E), @(0x24): @(0x24), @(0x25): @(0x25),
            @(0x26): @(0x26), @(0x27): @(0x3C),
            // Editing / navigation
            @(0x28): @(0x1D),  // Return
            @(0x29): @(0x3B),  // Escape
            @(0x2C): @(0x3E),  // Space (NC3000 空格 / NC1020 "=" key)
            @(0x2E): @(0x3E),  // Equal
            @(0x37): @(0x3D),  // Period
            @(0x52): @(0x1A),  // Up
            @(0x51): @(0x1B),  // Down
            @(0x50): @(0x3F),  // Left
            @(0x4F): @(0x1F),  // Right
            @(0x4B): @(0x37),  // Page Up
            @(0x4E): @(0x1E),  // Page Down
            // F1-F4 map to the machine's own function keys
            @(0x3A): @(0x10), @(0x3B): @(0x11), @(0x3C): @(0x12), @(0x3D): @(0x13),
            // F5-F8 are app shortcuts, not emulated keys
            @(0x3E): @(kWQXCustomKeyCodeSave),
            @(0x3F): @(kWQXCustomKeyCodeLoad),
            @(0x40): @(kWQXCustomKeyCodeSeppdup),
            @(0x41): @(kWQXCustomKeyCodeSpeedReset),
        };
    });
    return map;
}

+ (NSInteger)keyCodeForHIDUsage:(uint16_t)usage machine:(NSInteger)machine {
    (void)machine;  // both machines share the same HID-to-matrix table
    NSNumber *code = LWHIDMap()[@(usage)];
    return code != nil ? code.integerValue : -1;
}

+ (NSInteger)keyCodeForGamepadButton:(NSString *)name machine:(NSInteger)machine {
    NSString *key = name.lowercaseString;
    if ([key isEqualToString:@"dpad.up"]) return 0x1A;
    if ([key isEqualToString:@"dpad.down"]) return 0x1B;
    if ([key isEqualToString:@"dpad.left"]) return 0x3F;
    if ([key isEqualToString:@"dpad.right"]) return 0x1F;
    if ([key isEqualToString:@"button.a"]) return 0x1D;
    if ([key isEqualToString:@"button.b"]) return 0x3B;
    if ([key isEqualToString:@"button.x"]) return 0x10;
    if ([key isEqualToString:@"button.y"]) return 0x11;
    if ([key isEqualToString:@"shoulder.l"]) return 0x37;
    if ([key isEqualToString:@"shoulder.r"]) return 0x1E;
    if ([key isEqualToString:@"button.menu"]) return kWQXCustomKeyCodeSave;
    return -1;
}

+ (NSString *)helpTextForMachine:(NSInteger)machine {
    return @"外接键盘：直接按字母 / 数字键对应机器键盘上的同名键；方向键、回车、Esc、空格、PgUp/PgDn 直接映射；F1–F4 对应机器 F1–F4，F5 保存、F6 存档、F7 加速、F8 原速。\n\n手柄：十字键对应方向，A 回车，B 跳出，X/Y 对应 F1/F2，L1/R1 对应 PgUp/PgDn，菜单键保存。\n\n按键请稍作停留，固件需要扫描键盘矩阵，极短的点按可能识别不到。";
}

@end
