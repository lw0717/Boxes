//
//  LWHardwareInputMappingTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "../Boxes/Utils/Input/LWHardwareInputMapping.h"
#import "LWKeyItem.h"

@interface LWHardwareInputMappingTests : XCTestCase
@end

@implementation LWHardwareInputMappingTests

- (void)testKeyboardHIDMapping {
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x04 machine:0], 0x28);  // A
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x14 machine:0], 0x20);  // Q
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x1E machine:0], 0x34);  // 1
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x27 machine:0], 0x3C);  // 0
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x52 machine:0], 0x1A);  // Up
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x3E machine:0], kWQXCustomKeyCodeSave);  // F5
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0xFF machine:0], -1);
}

- (void)testGamepadMappingIsCaseInsensitive {
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"DPad.Up" machine:0], 0x1A);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"button.a" machine:0], 0x1D);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"shoulder.l" machine:0], 0x37);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"nope" machine:0], -1);
}

- (void)testBK4980KeyboardHIDMapping {
    // gam4980 keycode enum (src/libretro.c): letters/digits are not shared
    // with NC1020/NC3000's matrix positions.
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x14 machine:2], 0x10);  // Q
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x04 machine:2], 0x18);  // A
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x1D machine:2], 0x21);  // Z
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x1E machine:2], 0x08);  // 1
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x27 machine:2], 0x31);  // 0
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x28 machine:2], 0x2F);  // Return -> 输入
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x29 machine:2], 0x2E);  // Esc -> 跳出
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x2A machine:2], 0x2D);  // Backspace -> 删除
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x2C machine:2], 0x36);  // Space -> 空格
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x52 machine:2], 0x35);  // Up
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x51 machine:2], 0x38);  // Down
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x50 machine:2], 0x37);  // Left
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x4F machine:2], 0x39);  // Right
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x4B machine:2], 0x3A);  // PgUp
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x4E machine:2], 0x3B);  // PgDn
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x3A machine:2], 0x29);  // F1 -> 帮助
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x3D machine:2], 0x2C);  // F4 -> 修改
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0x3E machine:2], kWQXCustomKeyCodeSave);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForHIDUsage:0xFF machine:2], -1);
}

- (void)testBK4980GamepadMapping {
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"DPad.Up" machine:2], 0x35);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"dpad.down" machine:2], 0x38);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"dpad.left" machine:2], 0x37);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"dpad.right" machine:2], 0x39);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"button.a" machine:2], 0x2F);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"button.b" machine:2], 0x2E);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"button.x" machine:2], 0x29);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"button.y" machine:2], 0x2A);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"shoulder.l" machine:2], 0x3A);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"shoulder.r" machine:2], 0x3B);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"button.menu" machine:2], kWQXCustomKeyCodeSave);
    XCTAssertEqual([LWHardwareInputMapping keyCodeForGamepadButton:@"nope" machine:2], -1);
}

- (void)testBK4980HIDMapHasNoDuplicateOrOutOfRangeKeycodes {
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (uint16_t usage = 0; usage <= 0xFF; ++usage) {
        NSInteger code = [LWHardwareInputMapping keyCodeForHIDUsage:usage machine:2];
        if (code < 0 || code >= kWQXCustomKeyCodeBegin) continue;
        XCTAssertGreaterThanOrEqual(code, 0x01, @"HID 0x%02x", usage);
        XCTAssertLessThanOrEqual(code, 0x3B, @"HID 0x%02x", usage);
        XCTAssertFalse([seen containsObject:@(code)], @"duplicate keycode 0x%02lx for HID 0x%02x",
                       (unsigned long)code, usage);
        [seen addObject:@(code)];
    }
    XCTAssertEqual(seen.count, 50);
}

- (void)testBK4980HelpTextIsMachineSpecific {
    XCTAssertNotEqualObjects([LWHardwareInputMapping helpTextForMachine:2],
                             [LWHardwareInputMapping helpTextForMachine:0]);
    XCTAssertNotEqualObjects([LWHardwareInputMapping helpTextForMachine:2],
                             [LWHardwareInputMapping helpTextForMachine:1]);
}

@end
