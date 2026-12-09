//
//  LWKeyCodeTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWKeyItem.h"

@interface LWKeyCodeTests : XCTestCase
@end

@implementation LWKeyCodeTests

- (void)testCustomKeyCodesAreDistinctAndAboveRegularKeys {
    XCTAssertGreaterThan(kWQXCustomKeyCodeSave, kWQXCustomKeyCodeBegin);
    XCTAssertNotEqual(kWQXCustomKeyCodeLoad, kWQXCustomKeyCodeSave);
    XCTAssertNotEqual(kWQXCustomKeyCodeMute, kWQXCustomKeyCodeSpeedReset);
    XCTAssertGreaterThan(kWQXCustomKeyCodeMute, kWQXCustomKeyCodeSwitch);
}

- (void)testPowerKeyStaysBelowCustomRange {
    XCTAssertLessThan(0x0F, kWQXCustomKeyCodeBegin);
    XCTAssertLessThan(kWQXNC3000KeyPower, kWQXCustomKeyCodeBegin);
}

@end
