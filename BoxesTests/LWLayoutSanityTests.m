//
//  LWLayoutSanityTests.m
//  BoxesTests
//
//  Catches Auto Layout regressions (missing/ambiguous constraints, zero-sized
//  views) on the main screens and the real-machine display page in both
//  orientations, without needing ROM dumps.
//

#import <XCTest/XCTest.h>
#import "LWWQXArchiveManagerViewController.h"
#import "LWAddWQXArchiveViewController.h"
#import "LWAboutViewController.h"
#import "LWDiagnosticOptionsViewController.h"
#import "LWDiagnosticLog.h"
#import "LWWQXRomPoolViewController.h"
#import "LWRealMachineDisplayViewController.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWEmulationRunner.h"
#import "LWKeyItem.h"
#include <string.h>

@interface LWLayoutFakeBackend : LWWQXMachineBackend
@end

@implementation LWLayoutFakeBackend
- (BOOL)hasAudioImpl { return NO; }
- (BOOL)isMachineSleepingImpl { return NO; }
- (void)initializeCoreImpl {}
- (void)runTimeSliceImpl:(size_t)milliseconds { (void)milliseconds; }
- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down { (void)keyCode; (void)down; }
- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    (void)outGreyMode;
    memset(buffer, 0, 1600);
    return YES;
}
- (void)loadStateImpl {}
- (void)saveStateImpl {}
- (void)saveStateAutoImpl {}
- (BOOL)hasSavedStateImpl { return NO; }
- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames { (void)out; return frames; }
- (uint32_t)audioSampleRateImpl { return 44100; }
@end

@interface LWLayoutSanityTests : XCTestCase
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) NSDictionary *originalArchives;
@end

@implementation LWLayoutSanityTests

- (void)setUp {
    [super setUp];
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    self.originalArchives = [mgr.archives copy];
    [mgr setValue:[NSMutableDictionary dictionary] forKey:@"archives"];
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    [self.window makeKeyAndVisible];
}

- (void)tearDown {
    [LWEmulationRunner stopAllActiveRunners];
    self.window.hidden = YES;
    self.window.rootViewController = nil;
    self.window = nil;
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    [mgr setValue:[self.originalArchives mutableCopy] forKey:@"archives"];
    [super tearDown];
}

- (NSArray<NSString *> *)ambiguousPathsInView:(UIView *)view prefix:(NSString *)prefix {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSString *path = [prefix stringByAppendingFormat:@"/%@", NSStringFromClass(view.class)];
    if (view.hasAmbiguousLayout) [result addObject:path];
    for (UIView *subview in view.subviews) {
        [result addObjectsFromArray:[self ambiguousPathsInView:subview prefix:path]];
    }
    return result;
}

- (UIView *)viewWithIdentifier:(NSString *)identifier inView:(UIView *)root {
    if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = [self viewWithIdentifier:identifier inView:sub];
        if (found) return found;
    }
    return nil;
}

- (void)checkLayoutOfViewController:(UIViewController *)vc
                    expectedVisible:(UIView *)expectedView {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    self.window.rootViewController = nav;
    [self.window layoutIfNeeded];
    [vc.view layoutIfNeeded];

    NSArray<NSString *> *ambiguous = [self ambiguousPathsInView:vc.view prefix:@""];
    XCTAssertEqual(ambiguous.count, 0, @"ambiguous Auto Layout: %@", ambiguous);
    XCTAssertGreaterThan(expectedView.frame.size.width, 0);
    XCTAssertGreaterThan(expectedView.frame.size.height, 0);
    XCTAssertTrue(CGRectIntersectsRect(expectedView.frame, self.window.bounds),
                  @"%@ must be visible inside the window", NSStringFromClass(expectedView.class));
}

- (void)testArchiveManagerLayout {
    LWWQXArchiveManagerViewController *vc = [[LWWQXArchiveManagerViewController alloc] init];
    [self checkLayoutOfViewController:vc expectedVisible:vc.view];
}

- (void)testAddArchiveFormLayout {
    LWAddWQXArchiveViewController *vc = [[LWAddWQXArchiveViewController alloc] init];
    [self checkLayoutOfViewController:vc expectedVisible:vc.view];
}

- (void)testSettingsLayout {
    LWAboutViewController *vc = [[LWAboutViewController alloc] init];
    [self checkLayoutOfViewController:vc expectedVisible:vc.view];
}

- (void)testDiagnosticOptionsNavigation {
    LWAboutViewController *settings = [[LWAboutViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    self.window.rootViewController = nav;
    [self.window layoutIfNeeded];

    UITableView *settingsTable = (UITableView *)[self viewWithIdentifier:@"settings.table"
                                                                 inView:settings.view];
    XCTAssertNotNil(settingsTable);
    XCTAssertEqual([settingsTable numberOfRowsInSection:1], 2);
    XCTAssertEqualObjects([[settingsTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]]
                           textLabel].text, @"ROM 池");
    XCTAssertEqualObjects([[settingsTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:1]]
                           textLabel].text, @"诊断");

    [(id<UITableViewDelegate>)settings tableView:settingsTable
                       didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:1]];
    LWDiagnosticOptionsViewController *options =
        (LWDiagnosticOptionsViewController *)nav.topViewController;
    XCTAssertTrue([options isKindOfClass:[LWDiagnosticOptionsViewController class]]);
    [options.view layoutIfNeeded];
    XCTAssertEqual([self ambiguousPathsInView:options.view prefix:@""].count, 0);

    UITableView *optionsTable = (UITableView *)[self viewWithIdentifier:@"diagnosticOptions.table"
                                                                inView:options.view];
    XCTAssertNotNil(optionsTable);
    XCTAssertEqual([optionsTable numberOfRowsInSection:0], 2);
    UITableViewCell *exportCell = [optionsTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    UITableViewCell *detailCell = [optionsTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:0]];
    XCTAssertEqualObjects(exportCell.textLabel.text, @"导出诊断包");
    XCTAssertEqualObjects(detailCell.textLabel.text, @"详细诊断");
    XCTAssertTrue([exportCell.detailTextLabel.text containsString:@"不含 ROM"]);
    XCTAssertTrue([detailCell.detailTextLabel.text containsString:@"核心输出"]);
    XCTAssertEqualObjects([optionsTable.dataSource tableView:optionsTable titleForFooterInSection:0],
                          @"诊断记录仅保存在本机，需要时手动导出，不会自动上传。");

    BOOL original = [LWDiagnosticLog detailedDiagnosticsEnabled];
    UISwitch *toggle = (UISwitch *)[self viewWithIdentifier:@"diagnosticOptions.switch.detailedDiagnostics"
                                                    inView:options.view];
    XCTAssertNotNil(toggle);
    toggle.on = !original;
    [toggle sendActionsForControlEvents:UIControlEventValueChanged];
    XCTAssertEqual([LWDiagnosticLog detailedDiagnosticsEnabled], !original);
    [LWDiagnosticLog setDetailedDiagnosticsEnabled:original];
}

- (void)testRomPoolLayout {
    LWWQXRomPoolViewController *vc = [[LWWQXRomPoolViewController alloc] init];
    [self checkLayoutOfViewController:vc expectedVisible:vc.view];
}

- (void)checkRealMachineLayoutWithWindowSize:(CGSize)size {
    self.window.frame = CGRectMake(0, 0, size.width, size.height);
    LWWQXArchive *archive = [[LWWQXArchive alloc] initWithName:@"layout_test" directory:@"nc1020"];
    LWLayoutFakeBackend *backend = [[LWLayoutFakeBackend alloc] initWithArchive:archive];
    LWRealMachineDisplayViewController *vc = [[LWRealMachineDisplayViewController alloc]
                                              initWithArchive:archive backend:backend];
    [self checkLayoutOfViewController:vc expectedVisible:vc.view];

    UIView *toolbar = [self viewWithIdentifier:@"realMachine.toolbar" inView:vc.view];
    XCTAssertNotNil(toolbar);
    XCTAssertGreaterThan(toolbar.frame.size.width, 0);
    XCTAssertGreaterThan(toolbar.frame.size.height, 0);
    for (NSNumber *code in @[@(kWQXCustomKeyCodeSave), @(kWQXCustomKeyCodeLoad),
                             @(kWQXCustomKeyCodeSeppdup), @(kWQXCustomKeyCodeSpeedReset),
                             @(kWQXCustomKeyCodeMute)]) {
        NSString *identifier = [NSString stringWithFormat:@"realMachine.toolbar.%@", code];
        UIView *button = [self viewWithIdentifier:identifier inView:vc.view];
        XCTAssertNotNil(button, @"missing toolbar button %@", identifier);
        XCTAssertGreaterThan(button.frame.size.width, 0, @"%@", identifier);
        XCTAssertGreaterThan(button.frame.size.height, 0, @"%@", identifier);
    }
}

- (void)testRealMachineDisplayLayoutPortrait {
    [self checkRealMachineLayoutWithWindowSize:CGSizeMake(390, 844)];
}

- (void)testRealMachineDisplayLayoutLandscape {
    [self checkRealMachineLayoutWithWindowSize:CGSizeMake(844, 390)];
}

@end
