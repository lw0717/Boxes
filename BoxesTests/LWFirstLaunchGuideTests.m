//
//  LWFirstLaunchGuideTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "../Boxes/Utils/Onboarding/LWFirstLaunchGuide.h"

@interface LWFirstLaunchGuideTests : XCTestCase
@property (nonatomic, strong) NSUserDefaults *defaults;
@end

@implementation LWFirstLaunchGuideTests

- (void)setUp {
    [super setUp];
    NSString *suite = [NSString stringWithFormat:@"lw_guide_test_%@", [NSUUID UUID].UUIDString];
    self.defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
}

- (void)tearDown {
    [NSUserDefaults resetStandardUserDefaults];
    self.defaults = nil;
    [super tearDown];
}

- (void)testGuideOnlyWhenEmptyAndNotShown {
    XCTAssertTrue([LWFirstLaunchGuide needsShowWithArchiveCount:0 defaults:self.defaults]);
    XCTAssertFalse([LWFirstLaunchGuide needsShowWithArchiveCount:1 defaults:self.defaults]);

    [LWFirstLaunchGuide markShownInDefaults:self.defaults];
    XCTAssertFalse([LWFirstLaunchGuide needsShowWithArchiveCount:0 defaults:self.defaults]);
}

- (void)testMessageListsRequiredFirmware {
    NSString *message = [LWFirstLaunchGuide message];
    XCTAssertTrue([message containsString:@"obj_lu.bin"]);
    XCTAssertTrue([message containsString:@"obj_nc1020.fls"]);
    XCTAssertTrue([message containsString:@"nc3000.nor"]);
    XCTAssertTrue([message containsString:@"nc3000.nand"]);
}

@end
