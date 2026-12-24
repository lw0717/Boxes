//
//  BoxesUITests.m
//  BoxesUITests
//
//  UI smoke tests that run in the iOS Simulator without ROM dumps.
//  Relies on accessibilityIdentifier values set in the app's controllers.
//

#import <XCTest/XCTest.h>

@interface BoxesUITests : XCTestCase
@property (nonatomic, strong) XCUIApplication *app;
@end

@implementation BoxesUITests

- (void)setUp {
    [super setUp];
    self.continueAfterFailure = NO;
    self.app = [[XCUIApplication alloc] init];
    [self.app launch];
    [self dismissFirstLaunchGuideIfPresent];
}

- (void)dismissFirstLaunchGuideIfPresent {
    XCUIElement *guide = self.app.alerts[@"第一次使用？"];
    if ([guide waitForExistenceWithTimeout:2.0]) {
        [guide.buttons[@"知道了"] tap];
    }
}

- (void)testArchiveListAndAddFormSmoke {
    XCUIApplication *app = self.app;
    XCTAssertTrue([app.tables[@"archive.list"] waitForExistenceWithTimeout:5.0]);
    XCTAssertTrue(app.staticTexts[@"archive.emptyHint"].exists || app.tables[@"archive.list"].cells.count > 0);

    [app.navigationBars.buttons[@"archive.add"] tap];
    XCTAssertTrue([app.textFields[@"archive.add.name"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.tables[@"archive.add.table"].exists);
    XCTAssertTrue(app.segmentedControls[@"archive.add.machine"].exists);
    XCTAssertTrue(app.navigationBars.buttons[@"archive.add.finish"].exists);
    XCTAssertTrue(app.navigationBars.buttons[@"archive.add.cancel"].exists);

    // Empty name must be rejected and keep the user on the form.
    [app.navigationBars.buttons[@"archive.add.finish"] tap];
    XCTAssertTrue([app.staticTexts[@"请先输入名字"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.textFields[@"archive.add.name"].exists);

    [app.navigationBars.buttons[@"archive.add.cancel"] tap];
    XCTAssertTrue([app.tables[@"archive.list"] waitForExistenceWithTimeout:3.0]);
}

- (XCUIElement *)sortMenuElementWithLabel:(NSString *)label {
    XCUIApplication *app = self.app;
    XCUIElement *button = app.buttons[label];
    if (button.exists) return button;
    XCUIElement *menuItem = app.menuItems[label];
    if (menuItem.exists) return menuItem;
    return app.staticTexts[label];
}

- (void)testArchiveSortMenuRoundTrip {
    XCUIApplication *app = self.app;
    XCTAssertTrue([app.tables[@"archive.list"] waitForExistenceWithTimeout:5.0]);
    XCUIElement *sortButton = app.navigationBars.buttons[@"archive.sort"];
    XCTAssertTrue([sortButton waitForExistenceWithTimeout:3.0], @"home list must expose the sort bar button");

    [sortButton tap];
    XCUIElement *nameAction = [self sortMenuElementWithLabel:@"名称"];
    XCTAssertTrue([nameAction waitForExistenceWithTimeout:3.0], @"tapping sort button should present the sort menu");
    XCTAssertTrue([self sortMenuElementWithLabel:@"机型"].exists);
    XCTAssertTrue([self sortMenuElementWithLabel:@"最近使用"].exists);
    XCTAssertTrue([self sortMenuElementWithLabel:@"升序"].exists);

    [[self sortMenuElementWithLabel:@"机型"] tap];
    XCTAssertTrue(sortButton.exists);

    // Switch to 最近使用 and verify direction labels become 最近优先 / 最早优先.
    [sortButton tap];
    XCTAssertTrue([[self sortMenuElementWithLabel:@"最近使用"] waitForExistenceWithTimeout:3.0]);
    [[self sortMenuElementWithLabel:@"最近使用"] tap];
    [sortButton tap];
    XCTAssertTrue([[self sortMenuElementWithLabel:@"最近优先"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue([self sortMenuElementWithLabel:@"最早优先"].exists);
    [[self sortMenuElementWithLabel:@"最早优先"] tap];

    // Restore default sort (名称 + 升序) so other tests see deterministic order.
    [sortButton tap];
    XCTAssertTrue([[self sortMenuElementWithLabel:@"名称"] waitForExistenceWithTimeout:3.0]);
    [[self sortMenuElementWithLabel:@"名称"] tap];
    [sortButton tap];
    XCTAssertTrue([[self sortMenuElementWithLabel:@"升序"] waitForExistenceWithTimeout:3.0]);
    [[self sortMenuElementWithLabel:@"升序"] tap];
    XCTAssertTrue(sortButton.exists);
}

- (void)testMachineSelectionUpdatesRomSlotLabels {
    XCUIApplication *app = self.app;
    [app.navigationBars.buttons[@"archive.add"] tap];
    XCUIElement *machine = app.segmentedControls[@"archive.add.machine"];
    XCTAssertTrue([machine waitForExistenceWithTimeout:3.0]);

    [machine.buttons[@"4980"] tap];
    XCTAssertTrue([app.cells[@"archive.add.row.1.0"].staticTexts[@"8.BIN 字体 ROM"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.cells[@"archive.add.row.1.1"].staticTexts[@"E.BIN 系统 ROM"].exists);
    XCTAssertTrue(app.cells[@"archive.add.row.1.2"].staticTexts[@"游戏资料 .gam（可选）"].exists);

    [app.navigationBars.buttons[@"archive.add.cancel"] tap];
}

- (void)testSettingsAndRomPoolNavigation {
    XCUIApplication *app = self.app;
    [app.navigationBars.buttons[@"archive.settings"] tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.cells[@"settings.row.0.0"].exists);
    XCTAssertTrue(app.cells[@"settings.row.1.0"].staticTexts[@"ROM 池"].exists);

    [app.cells[@"settings.row.1.0"] tap];
    XCTAssertTrue([app.tables[@"romPool.table"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.navigationBars[@"ROM 池"].exists);

    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);
}

- (void)testThemeSwitchRoundTrip {
    XCUIApplication *app = self.app;
    [app.navigationBars.buttons[@"archive.settings"] tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.cells[@"settings.row.0.0"].staticTexts[@"主题"].exists);
    XCTAssertTrue(app.cells[@"settings.row.0.1"].staticTexts[@"显示效果"].exists);

    [app.cells[@"settings.row.0.0"] tap];
    XCTAssertTrue([app.tables[@"themeOptions.table"] waitForExistenceWithTimeout:3.0]);

    [app.cells[@"themeOptions.row.1"] tap];  // 浅色模式
    XCTAssertTrue([app.cells[@"themeOptions.row.1"] waitForExistenceWithTimeout:3.0]);
    [app.cells[@"themeOptions.row.2"] tap];  // 深色模式
    XCTAssertTrue([app.cells[@"themeOptions.row.2"] waitForExistenceWithTimeout:3.0]);

    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.cells[@"settings.row.0.0"].staticTexts[@"深色模式"].exists);

    [app.cells[@"settings.row.0.0"] tap];
    XCTAssertTrue([app.tables[@"themeOptions.table"] waitForExistenceWithTimeout:3.0]);
    [app.cells[@"themeOptions.row.0"] tap];  // 跟随系统（恢复）
    XCTAssertTrue([app.cells[@"themeOptions.row.0"] waitForExistenceWithTimeout:3.0]);

    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.cells[@"settings.row.0.0"].staticTexts[@"跟随系统"].exists);
    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"archive.list"] waitForExistenceWithTimeout:3.0]);
}

- (void)testDisplayModeSelectionRoundTrip {
    XCUIApplication *app = self.app;
    [app.navigationBars.buttons[@"archive.settings"] tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);

    [app.cells[@"settings.row.0.1"] tap];
    XCTAssertTrue([app.tables[@"displayOptions.table"] waitForExistenceWithTimeout:3.0]);

    XCTAssertTrue(app.cells[@"displayOptions.row.0"].staticTexts[@"原版像素"].exists);
    XCTAssertTrue(app.cells[@"displayOptions.row.1"].staticTexts[@"边缘锐化 2×2"].exists);
    XCTAssertTrue(app.cells[@"displayOptions.row.2"].staticTexts[@"边缘锐化 3×3"].exists);
    XCTAssertTrue(app.cells[@"displayOptions.row.3"].staticTexts[@"MMPX 2×"].exists);

    [app.cells[@"displayOptions.row.1"] tap];  // 边缘锐化 2×2
    XCTAssertTrue([app.cells[@"displayOptions.row.1"] waitForExistenceWithTimeout:3.0]);
    [app.cells[@"displayOptions.row.2"] tap];  // 边缘锐化 3×3
    XCTAssertTrue([app.cells[@"displayOptions.row.2"] waitForExistenceWithTimeout:3.0]);
    [app.cells[@"displayOptions.row.3"] tap];  // MMPX 2×
    XCTAssertTrue([app.cells[@"displayOptions.row.3"] waitForExistenceWithTimeout:3.0]);

    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.cells[@"settings.row.0.1"].staticTexts[@"MMPX 2×"].exists);

    [app.cells[@"settings.row.0.1"] tap];
    XCTAssertTrue([app.tables[@"displayOptions.table"] waitForExistenceWithTimeout:3.0]);
    [app.cells[@"displayOptions.row.0"] tap];  // 恢复默认原版像素
    XCTAssertTrue([app.cells[@"displayOptions.row.0"] waitForExistenceWithTimeout:3.0]);

    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"settings.table"] waitForExistenceWithTimeout:3.0]);
    XCTAssertTrue(app.cells[@"settings.row.0.1"].staticTexts[@"原版像素"].exists);
    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"archive.list"] waitForExistenceWithTimeout:3.0]);
}

- (void)testArchiveEditButtonAndDeleteFlow {
    // Debug-only launch argument seeds a ROM-less archive so the list edit /
    // delete UI can be exercised without importing firmware.
    [self.app terminate];
    self.app.launchArguments = @[@"-UITestSeedArchive"];
    [self.app launch];
    [self dismissFirstLaunchGuideIfPresent];

    XCUIApplication *app = self.app;
    XCUIElement *cell = app.cells[@"archive.cell.UI Smoke"];
    XCTAssertTrue([cell waitForExistenceWithTimeout:5.0]);

    [app.buttons[@"archive.edit.UI Smoke"] tap];
    XCTAssertTrue([app.textFields[@"archive.add.name"] waitForExistenceWithTimeout:3.0]);
    XCTAssertEqualObjects(app.textFields[@"archive.add.name"].value, @"UI Smoke");
    [app.navigationBars.buttons[@"archive.add.cancel"] tap];
    XCTAssertTrue([cell waitForExistenceWithTimeout:3.0]);

    // Drag left past the accessory "编辑" button to reveal the delete action.
    XCUICoordinate *start = [cell coordinateWithNormalizedOffset:CGVectorMake(0.85, 0.5)];
    XCUICoordinate *end = [cell coordinateWithNormalizedOffset:CGVectorMake(0.05, 0.5)];
    [start pressForDuration:0.05 thenDragToCoordinate:end];
    XCUIElement *alert = app.alerts[@"删除模拟器？"];
    XCTAssertTrue([alert waitForExistenceWithTimeout:3.0]);
    [alert.buttons[@"删除"] tap];
    XCTAssertTrue([app.staticTexts[@"archive.emptyHint"] waitForExistenceWithTimeout:3.0],
                  @"deleted archive must leave an empty list");

    // Re-seed the ROM-less archive and delete it from the edit screen: saving
    // an edit with a missing required ROM offers a one-tap delete action.
    [self.app terminate];
    [self.app launch];
    XCTAssertTrue([app.cells[@"archive.cell.UI Smoke"] waitForExistenceWithTimeout:5.0]);
    [app.buttons[@"archive.edit.UI Smoke"] tap];
    XCTAssertTrue([app.textFields[@"archive.add.name"] waitForExistenceWithTimeout:3.0]);
    [app.navigationBars.buttons[@"archive.add.finish"] tap];
    XCUIElement *missingAlert = app.alerts[@"缺少固件文件"];
    XCTAssertTrue([missingAlert waitForExistenceWithTimeout:3.0]);
    [missingAlert.buttons[@"删除模拟器"] tap];
    XCTAssertTrue([app.staticTexts[@"archive.emptyHint"] waitForExistenceWithTimeout:3.0],
                  @"one-tap delete from edit must leave an empty list");
}

@end
