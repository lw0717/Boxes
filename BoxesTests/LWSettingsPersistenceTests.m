//
//  LWSettingsPersistenceTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"

@interface LWSettingsPersistenceTests : XCTestCase
@end

@implementation LWSettingsPersistenceTests

- (void)testSpeedAndMuteArePerArchiveAndRoundTrip {
    LWWQXArchive *first = [[LWWQXArchive alloc] initWithName:@"first" directory:@"dir1"];
    LWWQXArchive *second = [[LWWQXArchive alloc] initWithName:@"second" directory:@"dir2"];
    XCTAssertFalse(first.speedUp);
    XCTAssertFalse(first.muted);

    first.speedUp = YES;
    first.muted = YES;
    // Settings are per archive: enabling on one must not affect another.
    XCTAssertFalse(second.speedUp);
    XCTAssertFalse(second.muted);

    NSDictionary *dict = first.toDictionary;
    XCTAssertEqualObjects(dict[@"speed_up"], @YES);
    XCTAssertEqualObjects(dict[@"muted"], @YES);

    LWWQXArchive *restored = [[LWWQXArchive alloc] initWithDictionary:dict];
    XCTAssertTrue(restored.speedUp);
    XCTAssertTrue(restored.muted);
}

- (void)testSettingsDefaultOffForOldConfigs {
    LWWQXArchive *legacy = [[LWWQXArchive alloc] initWithDictionary:@{@"name": @"old"}];
    XCTAssertFalse(legacy.speedUp);
    XCTAssertFalse(legacy.muted);
}

@end
