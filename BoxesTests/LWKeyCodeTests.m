//
//  LWKeyCodeTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import "LWKeyItem.h"
#import "LWFunctionKeyboardView.h"
#import "LWPracticalKeyboardView.h"
#import "LWSpecialKeyboardView.h"

@interface LWKeyCodeTests : XCTestCase
@end

@implementation LWKeyCodeTests

- (void)collectKeyCodesInView:(UIView *)view into:(NSMutableArray<NSNumber *> *)codes {
    if ([view isKindOfClass:[UIButton class]]) {
        [codes addObject:@(view.tag)];
    }
    for (UIView *sub in view.subviews) {
        [self collectKeyCodesInView:sub into:codes];
    }
}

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

- (void)testBK4980VirtualKeyboardHasSinglePowerKeyAndFullKeycodeCoverage {
    for (NSNumber *landscape in @[@NO, @YES]) {
        NSMutableArray<NSNumber *> *codes = [NSMutableArray array];
        NSArray<UIView *> *keyboards = @[
            [[LWFunctionKeyboardView alloc] initWithFrame:CGRectZero machine:2 landscape:landscape.boolValue],
            [[LWPracticalKeyboardView alloc] initWithFrame:CGRectZero machine:2],
            [[LWSpecialKeyboardView alloc] initWithFrame:CGRectZero machine:2 landscape:landscape.boolValue]
        ];
        for (UIView *keyboard in keyboards) {
            [self collectKeyCodesInView:keyboard into:codes];
        }
        // Exclude the special area's app-level actions (save/load/speed/mute/switch).
        [codes filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSNumber *code, id bindings) {
            (void)bindings;
            return code.integerValue < kWQXCustomKeyCodeBegin;
        }]];
        NSCountedSet<NSNumber *> *counts = [NSCountedSet setWithArray:codes];
        XCTAssertEqual([counts countForObject:@(0x00)], 1,
                       @"4980 ON/OFF must appear only once (特殊区电源), landscape=%@", landscape);
        XCTAssertEqual(counts.count, 60);
        for (NSInteger code = 0; code <= 0x3B; ++code) {
            XCTAssertEqual([counts countForObject:@(code)], 1,
                           @"missing or duplicate 4980 keycode 0x%02lx, landscape=%@", (long)code, landscape);
        }
    }
}

@end
