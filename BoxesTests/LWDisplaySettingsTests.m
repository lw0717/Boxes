//
//  LWDisplaySettingsTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWDisplaySettings.h"

@interface LWDisplaySettingsTests : XCTestCase
@property (nonatomic, strong) NSNumber *originalValue;
@property (nonatomic, assign) LWLCDRenderMode originalMode;
@end

@implementation LWDisplaySettingsTests

- (void)setUp {
    [super setUp];
    self.originalValue = [NSUserDefaults.standardUserDefaults objectForKey:@"LWLCDRenderMode"];
    self.originalMode = LWDisplaySettings.sharedManager.renderMode;
    [LWDisplaySettings.sharedManager setRenderMode:LWLCDRenderModePixel];
}

- (void)tearDown {
    // Restore the singleton too: UserDefaults alone does not reset an in-memory mode.
    [LWDisplaySettings.sharedManager setRenderMode:self.originalMode];
    if (self.originalValue) {
        [NSUserDefaults.standardUserDefaults setObject:self.originalValue forKey:@"LWLCDRenderMode"];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LWLCDRenderMode"];
    }
    [NSUserDefaults.standardUserDefaults synchronize];
    [super tearDown];
}

- (void)testDefaultModeIsPixelWhenNeverSet {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LWLCDRenderMode"];
    LWDisplaySettings *settings = [[LWDisplaySettings alloc] init];
    XCTAssertEqual(settings.renderMode, LWLCDRenderModePixel);
}

- (void)testStoredModesAreRestoredAndRemovedModesFallBackToPixel {
    [NSUserDefaults.standardUserDefaults setInteger:LWLCDRenderModeMMPX forKey:@"LWLCDRenderMode"];
    XCTAssertEqual([[LWDisplaySettings alloc] init].renderMode, LWLCDRenderModeMMPX);

    [NSUserDefaults.standardUserDefaults setInteger:LWLCDRenderModeScale3x forKey:@"LWLCDRenderMode"];
    XCTAssertEqual([[LWDisplaySettings alloc] init].renderMode, LWLCDRenderModeScale3x);

    for (NSNumber *legacy in @[@1, @2, @6, @7, @99]) {
        [NSUserDefaults.standardUserDefaults setInteger:legacy.integerValue forKey:@"LWLCDRenderMode"];
        XCTAssertEqual([[LWDisplaySettings alloc] init].renderMode, LWLCDRenderModePixel);
    }
}

- (void)testSetModePersistsAndPostsNotification {
    LWDisplaySettings *settings = LWDisplaySettings.sharedManager;
    LWLCDRenderMode before = settings.renderMode;
    __block NSInteger notificationCount = 0;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:LWLCDRenderModeDidChangeNotification
                                                                   object:nil
                                                                    queue:nil
                                                               usingBlock:^(NSNotification *note) {
        notificationCount++;
    }];

    [settings setRenderMode:LWLCDRenderModeMMPX];
    XCTAssertEqual(settings.renderMode, LWLCDRenderModeMMPX);
    XCTAssertEqual(notificationCount, 1);
    XCTAssertEqual([NSUserDefaults.standardUserDefaults integerForKey:@"LWLCDRenderMode"],
                   LWLCDRenderModeMMPX);

    // Repeating the same mode or setting a removed mode is a no-op.
    [settings setRenderMode:LWLCDRenderModeMMPX];
    [settings setRenderMode:(LWLCDRenderMode)2];
    XCTAssertEqual(notificationCount, 1);

    [settings setRenderMode:before];
    [NSNotificationCenter.defaultCenter removeObserver:observer];
}

- (void)testSetModeFromBackgroundThreadDeliversNotificationOnMainThread {
    LWDisplaySettings *settings = LWDisplaySettings.sharedManager;
    LWLCDRenderMode before = settings.renderMode;
    XCTestExpectation *expectation = [self expectationWithDescription:@"display mode changed"];
    __block BOOL notifiedOnMain = NO;
    __block NSInteger notifyCount = 0;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:LWLCDRenderModeDidChangeNotification
                                                                   object:nil
                                                                    queue:nil
                                                               usingBlock:^(NSNotification *note) {
        if (++notifyCount == 1) {
            notifiedOnMain = [NSThread isMainThread];
            [expectation fulfill];
        }
    }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [settings setRenderMode:LWLCDRenderModeScale2x];
    });
    [self waitForExpectationsWithTimeout:3.0 handler:nil];
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    XCTAssertTrue(notifiedOnMain);
    XCTAssertEqual(settings.renderMode, LWLCDRenderModeScale2x);

    [settings setRenderMode:before];
}

- (void)testTitlesAndDetailsCoverAllModes {
    NSArray *modes = @[@(LWLCDRenderModePixel), @(LWLCDRenderModeScale2x),
                       @(LWLCDRenderModeScale3x), @(LWLCDRenderModeMMPX)];
    for (NSNumber *mode in modes) {
        XCTAssertTrue([LWDisplaySettings titleForMode:mode.integerValue].length > 0);
        XCTAssertTrue([LWDisplaySettings detailForMode:mode.integerValue].length > 0);
    }
}

@end
