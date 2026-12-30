//
//  LWWQXMachineBackendFactoryTests.m
//  BoxesTests
//
//  Verifies backend factory dispatch, power-key codes, LCD geometry and
//  initial speed flag without initializing any emulator core.
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXNC1020Machine.h"
#import "LWWQXNC3000Machine.h"
#import "LWWQXBK4980Machine.h"
#import "LWKeyItem.h"

@interface LWWQXMachineBackendFactoryTests : XCTestCase
@end

@implementation LWWQXMachineBackendFactoryTests

- (LWWQXArchive *)archiveWithMachine:(LWWQXMachineType)machine {
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"factory_test" directory:@"nc1020"];
    archive.machine = machine;
    return archive;
}

- (void)testFactorySelectsOneBackendPerMachine {
    XCTAssertTrue([[LWWQXMachineBackend machineWithArchive:[self archiveWithMachine:0]]
                   isKindOfClass:[LWWQXNC1020Machine class]]);
    XCTAssertTrue([[LWWQXMachineBackend machineWithArchive:[self archiveWithMachine:1]]
                   isKindOfClass:[LWWQXNC3000Machine class]]);
    XCTAssertTrue([[LWWQXMachineBackend machineWithArchive:[self archiveWithMachine:2]]
                   isKindOfClass:[LWWQXBK4980Machine class]]);
    XCTAssertTrue([[LWWQXMachineBackend machineWithArchive:[self archiveWithMachine:99]]
                   isKindOfClass:[LWWQXNC1020Machine class]],
                  @"unknown machine codes should default to NC1020");
}

- (void)testPowerKeyCodesAreMachineSpecific {
    XCTAssertTrue([LWWQXMachineBackend isPowerKeyCode:0x0F machine:0]);
    XCTAssertFalse([LWWQXMachineBackend isPowerKeyCode:0x44 machine:0]);
    XCTAssertFalse([LWWQXMachineBackend isPowerKeyCode:0x00 machine:0]);

    XCTAssertTrue([LWWQXMachineBackend isPowerKeyCode:0x44 machine:1]);
    XCTAssertFalse([LWWQXMachineBackend isPowerKeyCode:0x0F machine:1],
                   @"0x0F is voice pause on NC3000, not power");
    XCTAssertFalse([LWWQXMachineBackend isPowerKeyCode:0x00 machine:1]);

    XCTAssertTrue([LWWQXMachineBackend isPowerKeyCode:0x00 machine:2]);
    XCTAssertFalse([LWWQXMachineBackend isPowerKeyCode:0x0F machine:2]);
    XCTAssertFalse([LWWQXMachineBackend isPowerKeyCode:0x44 machine:2]);
}

- (void)testPowerKeyCodeForMachineIsSingleSourceOfTruth {
    XCTAssertEqual([LWWQXMachineBackend powerKeyCodeForMachine:0], 0x0F);
    XCTAssertEqual([LWWQXMachineBackend powerKeyCodeForMachine:1], 0x44);
    XCTAssertEqual([LWWQXMachineBackend powerKeyCodeForMachine:2], 0x00);
    XCTAssertEqual([LWWQXMachineBackend powerKeyCodeForMachine:99], 0x0F,
                   @"unknown machine codes should default to NC1020");
    XCTAssertEqual([LWWQXMachineBackend powerKeyCodeForMachine:1], kWQXNC3000KeyPower,
                   @"NC3000 power code must stay in sync with LWKeyItem.h");
    for (NSNumber *machine in @[@(0), @(1), @(2)]) {
        uint8_t code = [LWWQXMachineBackend powerKeyCodeForMachine:machine.integerValue];
        XCTAssertTrue([LWWQXMachineBackend isPowerKeyCode:code machine:machine.integerValue]);
    }
}

- (void)testLcdPixelSizesMatchHardware {
    XCTAssertEqualObjects(NSStringFromCGSize([[LWWQXMachineBackend machineWithArchive:[self archiveWithMachine:0]] lcdPixelSize]),
                          NSStringFromCGSize(CGSizeMake(160, 80)));
    XCTAssertEqualObjects(NSStringFromCGSize([[LWWQXMachineBackend machineWithArchive:[self archiveWithMachine:1]] lcdPixelSize]),
                          NSStringFromCGSize(CGSizeMake(160, 80)));
    XCTAssertEqualObjects(NSStringFromCGSize([[LWWQXMachineBackend machineWithArchive:[self archiveWithMachine:2]] lcdPixelSize]),
                          NSStringFromCGSize(CGSizeMake(159, 96)));
}

- (void)testSpeedUpComesFromArchive {
    LWWQXArchive *archive = [self archiveWithMachine:0];
    archive.speedUp = YES;
    LWWQXMachineBackend *backend = [[LWWQXMachineBackend alloc] initWithArchive:archive];
    XCTAssertTrue(backend.isSpeedUp);
    [backend setSpeedUp:NO];
    XCTAssertFalse(backend.isSpeedUp);
}

@end
