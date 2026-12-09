//
//  LWSettingsPersistenceTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWAudioOutput.h"
#import "LWWQXMachineBackend.h"

@interface LWSettingsPersistenceTests : XCTestCase
@end

@implementation LWSettingsPersistenceTests

- (void)testSpeedStatePersists {
    BOOL original = [LWWQXMachineBackend isSpeedUp];
    [LWWQXMachineBackend setSpeedUp:YES];
    XCTAssertTrue([LWWQXMachineBackend isSpeedUp]);
    [LWWQXMachineBackend setSpeedUp:NO];
    XCTAssertFalse([LWWQXMachineBackend isSpeedUp]);
    [LWWQXMachineBackend setSpeedUp:original];
}

- (void)testMuteStatePersists {
    BOOL original = [LWAudioOutput isMuted];
    [LWAudioOutput setMuted:YES];
    XCTAssertTrue([LWAudioOutput isMuted]);
    [LWAudioOutput setMuted:NO];
    XCTAssertFalse([LWAudioOutput isMuted]);
    [LWAudioOutput setMuted:original];
}

@end
