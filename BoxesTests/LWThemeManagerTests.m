//
//  LWThemeManagerTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWThemeManager.h"

static NSString * const LWThemeModeDefaultsKey = @"LWThemeMode";

@interface LWThemeManagerTests : XCTestCase
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) id savedDefaultsValue;
@property (nonatomic, assign) LWThemeMode savedMode;
@end

@implementation LWThemeManagerTests

- (void)setUp {
    [super setUp];
    self.savedDefaultsValue = [NSUserDefaults.standardUserDefaults objectForKey:LWThemeModeDefaultsKey];
    self.savedMode = [LWThemeManager sharedManager].mode;
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    [self.window makeKeyAndVisible];
}

- (void)tearDown {
    [[LWThemeManager sharedManager] setMode:self.savedMode];
    if (self.savedDefaultsValue) {
        [NSUserDefaults.standardUserDefaults setObject:self.savedDefaultsValue forKey:LWThemeModeDefaultsKey];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:LWThemeModeDefaultsKey];
    }
    [NSUserDefaults.standardUserDefaults synchronize];
    self.window.hidden = YES;
    self.window.rootViewController = nil;
    self.window = nil;
    [super tearDown];
}

- (void)testSetModeFromBackgroundThreadAppliesUIOnMainThread {
    [[LWThemeManager sharedManager] setMode:LWThemeModeLight];

    XCTestExpectation *done = [self expectationWithDescription:@"background setMode applied"];
    __block BOOL notifiedOnMain = NO;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:LWThemeDidChangeNotification
                                                                 object:nil
                                                                  queue:nil
                                                             usingBlock:^(NSNotification *note) {
                                                                 notifiedOnMain = [NSThread isMainThread];
                                                             }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [[LWThemeManager sharedManager] setMode:LWThemeModeDark];
        dispatch_async(dispatch_get_main_queue(), ^{
            [done fulfill];
        });
    });
    [self waitForExpectationsWithTimeout:3.0 handler:nil];
    [NSNotificationCenter.defaultCenter removeObserver:observer];

    XCTAssertTrue(notifiedOnMain, @"theme change notification must be posted on main thread");
    XCTAssertEqual([LWThemeManager sharedManager].mode, LWThemeModeDark);
    XCTAssertEqual([NSUserDefaults.standardUserDefaults integerForKey:LWThemeModeDefaultsKey], LWThemeModeDark);
}

- (void)testApplyToWindowReflectsSelectedMode {
    LWThemeManager *manager = [LWThemeManager sharedManager];

    [manager setMode:LWThemeModeDark];
    [manager applyToWindow:self.window];
    XCTAssertEqual(self.window.overrideUserInterfaceStyle, UIUserInterfaceStyleDark);

    [manager setMode:LWThemeModeLight];
    [manager applyToWindow:self.window];
    XCTAssertEqual(self.window.overrideUserInterfaceStyle, UIUserInterfaceStyleLight);

    [manager setMode:LWThemeModeSystem];
    [manager applyToWindow:self.window];
    XCTAssertEqual(self.window.overrideUserInterfaceStyle, UIUserInterfaceStyleUnspecified);
}

@end
