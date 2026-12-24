//
//  LWHardwareInputMapping.m
//  Boxes
//

#import "LWHardwareInputMapping.h"
#import "LWKeyItem.h"
#import "LWWQXArchive.h"

@implementation LWHardwareInputMapping

// App shortcuts shared by every machine's external keyboard.
static void LWAddAppShortcuts(NSMutableDictionary<NSNumber *, NSNumber *> *map) {
    // F5-F8 are app shortcuts, not emulated keys
    map[@(0x3E)] = @(kWQXCustomKeyCodeSave);
    map[@(0x3F)] = @(kWQXCustomKeyCodeLoad);
    map[@(0x40)] = @(kWQXCustomKeyCodeSeppdup);
    map[@(0x41)] = @(kWQXCustomKeyCodeSpeedReset);
}

// HID keyboard usage -> emulated key code.  The NC1020 and NC3000 share the
// same letter/digit matrix positions; BBK4980 has its own keycode table.
static NSDictionary<NSNumber *, NSNumber *> *LWHIDMap(void) {
    static NSDictionary *map;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:@{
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
        }];
        LWAddAppShortcuts(m);
        map = [m copy];
    });
    return map;
}

// BBK4980 uses the gam4980 keycode enum (src/libretro.c:503-567), where digits
// and letters occupy different ranges than NC1020/NC3000's shared matrix.
static NSDictionary<NSNumber *, NSNumber *> *LWBK4980HIDMap(void) {
    static NSDictionary *map;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:@{
            // Q W E R T Y U I O P
            @(0x14): @(0x10), @(0x1A): @(0x11), @(0x08): @(0x12), @(0x15): @(0x13),
            @(0x17): @(0x14), @(0x1C): @(0x15), @(0x18): @(0x16), @(0x0C): @(0x17),
            @(0x12): @(0x32), @(0x13): @(0x33),
            // A S D F G H J K L
            @(0x04): @(0x18), @(0x16): @(0x19), @(0x07): @(0x1A), @(0x09): @(0x1B),
            @(0x0A): @(0x1C), @(0x0B): @(0x1D), @(0x0D): @(0x1E), @(0x0E): @(0x1F),
            @(0x0F): @(0x34),
            // Z X C V B N M
            @(0x1D): @(0x21), @(0x1B): @(0x22), @(0x06): @(0x23), @(0x19): @(0x24),
            @(0x05): @(0x25), @(0x10): @(0x26), @(0x11): @(0x27),
            // Number row: 1-8 = 0x08-0x0f, 9 = 0x30, 0 = 0x31
            @(0x1E): @(0x08), @(0x1F): @(0x09), @(0x20): @(0x0A), @(0x21): @(0x0B),
            @(0x22): @(0x0C), @(0x23): @(0x0D), @(0x24): @(0x0E), @(0x25): @(0x0F),
            @(0x26): @(0x30), @(0x27): @(0x31),
            // Editing / navigation
            @(0x28): @(0x2F),  // Return -> 输入
            @(0x29): @(0x2E),  // Escape -> 跳出
            @(0x2A): @(0x2D),  // Backspace -> 删除
            @(0x2C): @(0x36),  // Space -> 空格
            @(0x52): @(0x35),  // Up
            @(0x51): @(0x38),  // Down
            @(0x50): @(0x37),  // Left
            @(0x4F): @(0x39),  // Right
            @(0x4B): @(0x3A),  // Page Up
            @(0x4E): @(0x3B),  // Page Down
            // F1-F4 -> 帮助 / 查找 / 插入 / 修改 (bottom-row keys on 4980)
            @(0x3A): @(0x29), @(0x3B): @(0x2A), @(0x3C): @(0x2B), @(0x3D): @(0x2C),
        }];
        LWAddAppShortcuts(m);
        map = [m copy];
    });
    return map;
}

+ (NSInteger)keyCodeForHIDUsage:(uint16_t)usage machine:(LWWQXMachineType)machine {
    NSDictionary *map = (machine == LWWQXMachineTypeBK4980) ? LWBK4980HIDMap() : LWHIDMap();
    NSNumber *code = map[@(usage)];
    return code != nil ? code.integerValue : -1;
}

+ (NSInteger)keyCodeForGamepadButton:(NSString *)name machine:(LWWQXMachineType)machine {
    NSString *key = name.lowercaseString;
    if (machine == LWWQXMachineTypeBK4980) {
        if ([key isEqualToString:@"dpad.up"]) return 0x35;
        if ([key isEqualToString:@"dpad.down"]) return 0x38;
        if ([key isEqualToString:@"dpad.left"]) return 0x37;
        if ([key isEqualToString:@"dpad.right"]) return 0x39;
        if ([key isEqualToString:@"button.a"]) return 0x2F;  // 输入
        if ([key isEqualToString:@"button.b"]) return 0x2E;  // 跳出
        if ([key isEqualToString:@"button.x"]) return 0x29;  // 帮助
        if ([key isEqualToString:@"button.y"]) return 0x2A;  // 查找
        if ([key isEqualToString:@"shoulder.l"]) return 0x3A;
        if ([key isEqualToString:@"shoulder.r"]) return 0x3B;
        if ([key isEqualToString:@"button.menu"]) return kWQXCustomKeyCodeSave;
        return -1;
    }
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

+ (NSString *)helpTextForMachine:(LWWQXMachineType)machine {
    if (machine == LWWQXMachineTypeBK4980) {
        return @"外接键盘：字母 / 数字键对应 4980 键盘上的同名键；回车对应「输入」、Esc 对应「跳出」、退格对应「删除」、空格对应「空格」，方向键与 PgUp/PgDn 直接映射；F1–F4 对应「帮助 / 查找 / 插入 / 修改」，F5 保存、F6 读档、F7 加速、F8 原速。\n\n手柄：十字键对应方向，A 输入，B 跳出，X/Y 对应帮助 / 查找，L1/R1 对应 PgUp/PgDn，菜单键保存。\n\n按键请稍作停留，过短的点按可能识别不到。";
    }
    return @"外接键盘：直接按字母 / 数字键对应机器键盘上的同名键；方向键、回车、Esc、空格、PgUp/PgDn 直接映射；F1–F4 对应机器 F1–F4，F5 保存、F6 读档、F7 加速、F8 原速。\n\n手柄：十字键对应方向，A 回车，B 跳出，X/Y 对应 F1/F2，L1/R1 对应 PgUp/PgDn，菜单键保存。\n\n按键请稍作停留，固件需要扫描键盘矩阵，极短的点按可能识别不到。";
}

@end
