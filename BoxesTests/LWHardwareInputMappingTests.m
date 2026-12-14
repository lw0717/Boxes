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

@end
