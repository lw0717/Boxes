//
//  LWHardwareInputControllerTests.m
//  BoxesTests
//
//  Verifies HID keyboard press routing, deduplication and held-key cleanup
//  without synthesizing private UIKey objects.
//

#import <XCTest/XCTest.h>
#import "LWHardwareInputController.h"

@interface LWHardwareInputDelegateSpy : NSObject <LWHardwareInputControllerDelegate>
@property (nonatomic, strong) NSMutableArray<NSNumber *> *downCodes;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *upCodes;
@end

@implementation LWHardwareInputDelegateSpy
- (instancetype)init {
    if (self = [super init]) {
        _downCodes = [NSMutableArray array];
        _upCodes = [NSMutableArray array];
    }
    return self;
}
- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyDown:(NSInteger)keyCode {
    (void)controller;
    [self.downCodes addObject:@(keyCode)];
}
- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyUp:(NSInteger)keyCode {
    (void)controller;
    [self.upCodes addObject:@(keyCode)];
}
@end

@interface LWHardwareInputControllerTests : XCTestCase
@property (nonatomic, strong) LWHardwareInputDelegateSpy *spy;
@property (nonatomic, strong) LWHardwareInputController *controller;
@end

@implementation LWHardwareInputControllerTests

- (void)setUp {
    [super setUp];
    self.spy = [[LWHardwareInputDelegateSpy alloc] init];
    self.controller = [[LWHardwareInputController alloc] initWithMachine:0];
    self.controller.delegate = self.spy;
}

- (void)tearDown {
    [self.controller stop];
    self.controller = nil;
    self.spy = nil;
    [super tearDown];
}

- (void)testHIDPressDownUpDispatchAndDedup {
    XCTAssertTrue([self.controller handleHIDUsage:0x04 down:YES]);  // A -> 0x28 on NC1020
    XCTAssertEqualObjects(self.spy.downCodes, @[@(0x28)]);
    XCTAssertFalse([self.controller handleHIDUsage:0x04 down:YES], @"duplicate down must be ignored");
    XCTAssertEqualObjects(self.spy.downCodes, @[@(0x28)]);

    XCTAssertTrue([self.controller handleHIDUsage:0x04 down:NO]);
    XCTAssertEqualObjects(self.spy.upCodes, @[@(0x28)]);
    XCTAssertFalse([self.controller handleHIDUsage:0x04 down:NO], @"duplicate up must be ignored");
    XCTAssertEqualObjects(self.spy.upCodes, @[@(0x28)]);
}

- (void)testUnmappedUsageIsIgnored {
    XCTAssertFalse([self.controller handleHIDUsage:0xFF down:YES]);
    XCTAssertFalse([self.controller handleHIDUsage:0xFF down:NO]);
    XCTAssertEqual(self.spy.downCodes.count, 0);
    XCTAssertEqual(self.spy.upCodes.count, 0);
}

- (void)testUsesMachineSpecificMapping {
    LWHardwareInputController *bk = [[LWHardwareInputController alloc] initWithMachine:2];
    bk.delegate = self.spy;
    XCTAssertTrue([bk handleHIDUsage:0x04 down:YES]);  // A -> 0x18 on BBK4980
    XCTAssertEqualObjects(self.spy.downCodes, @[@(0x18)]);
    XCTAssertTrue([bk handleHIDUsage:0x04 down:NO]);
    XCTAssertEqualObjects(self.spy.upCodes, @[@(0x18)]);
}

- (void)testStopReleasesAllHeldKeys {
    [self.controller start];
    XCTAssertTrue([self.controller handleHIDUsage:0x04 down:YES]);  // A -> 0x28
    XCTAssertTrue([self.controller handleHIDUsage:0x14 down:YES]);  // Q -> 0x20
    [self.controller stop];

    XCTAssertEqual(self.spy.upCodes.count, 2);
    XCTAssertTrue([self.spy.upCodes containsObject:@(0x28)]);
    XCTAssertTrue([self.spy.upCodes containsObject:@(0x20)]);
    XCTAssertFalse([self.controller handleHIDUsage:0x04 down:NO],
                   @"stop already cleared held keys");
    XCTAssertEqual(self.spy.upCodes.count, 2);
}

@end
