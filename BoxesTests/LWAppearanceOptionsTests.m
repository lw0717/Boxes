//
//  LWAppearanceOptionsTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWAppearanceOptionsViewController.h"

static NSNotificationName const LWTestOptionsDidChangeNotification = @"LWTestOptionsDidChangeNotification";

@interface LWAppearanceOptionsTests : XCTestCase
@property (nonatomic, strong) UIWindow *window;
@end

@implementation LWAppearanceOptionsTests

- (void)setUp {
    [super setUp];
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    [self.window makeKeyAndVisible];
}

- (void)tearDown {
    self.window.hidden = YES;
    self.window.rootViewController = nil;
    self.window = nil;
    [super tearDown];
}

- (LWAppearanceOptionsViewController *)presentOptionsWithOptions:(NSArray<NSString *> *)options
                                                         details:(nullable NSArray<NSString *> *)details
                                                   selectedIndex:(NSInteger (^)(void))selectedIndex
                                                       onSelect:(void (^)(NSInteger row))onSelect
                                                changeNotification:(nullable NSNotificationName)changeNotification
                                                           table:(UITableView **)outTable {
    LWAppearanceOptionsViewController *vc = [[LWAppearanceOptionsViewController alloc]
        initWithTitle:@"测试选项"
     identifierPrefix:@"testOptions"
             options:options
             details:details
      selectedIndex:selectedIndex
          onSelect:onSelect
   changeNotification:changeNotification];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    self.window.rootViewController = nav;
    [vc.view layoutIfNeeded];
    *outTable = (UITableView *)[self viewWithIdentifier:@"testOptions.table" inView:vc.view];
    XCTAssertNotNil(*outTable);
    return vc;
}

- (UIView *)viewWithIdentifier:(NSString *)identifier inView:(UIView *)root {
    if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
    for (UIView *subview in root.subviews) {
        UIView *found = [self viewWithIdentifier:identifier inView:subview];
        if (found) return found;
    }
    return nil;
}

- (UITableViewCell *)cellInTable:(UITableView *)table row:(NSInteger)row {
    return [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
}

- (void)testSelectionCheckmarkAndCallback {
    __block NSInteger selected = 1;
    __block NSInteger lastTapped = -1;
    UITableView *table = nil;
    [self presentOptionsWithOptions:@[@"跟随系统", @"浅色模式", @"深色模式"]
                           details:nil
                     selectedIndex:^NSInteger(void) { return selected; }
                         onSelect:^(NSInteger row) {
                             lastTapped = row;
                             selected = row;
                         }
              changeNotification:nil
                         table:&table];

    XCTAssertEqual([table numberOfRowsInSection:0], 3);
    XCTAssertEqual([self cellInTable:table row:0].accessoryType, UITableViewCellAccessoryNone);
    XCTAssertEqual([self cellInTable:table row:1].accessoryType, UITableViewCellAccessoryCheckmark);
    XCTAssertEqualObjects([self cellInTable:table row:1].textLabel.text, @"浅色模式");
    XCTAssertEqualObjects([self cellInTable:table row:2].accessibilityIdentifier, @"testOptions.row.2");

    [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:0]];
    XCTAssertEqual(lastTapped, 2);
    XCTAssertEqual([self cellInTable:table row:1].accessoryType, UITableViewCellAccessoryNone);
    XCTAssertEqual([self cellInTable:table row:2].accessoryType, UITableViewCellAccessoryCheckmark);
}

- (void)testDetailsAndNotificationRefresh {
    __block NSInteger selected = 0;
    UITableView *table = nil;
    [self presentOptionsWithOptions:@[@"原版像素", @"MMPX 2×"]
                           details:@[@"最忠实", @"字体保方角"]
                     selectedIndex:^NSInteger(void) { return selected; }
                         onSelect:^(NSInteger row) { selected = row; }
              changeNotification:LWTestOptionsDidChangeNotification
                         table:&table];

    XCTAssertEqualObjects([self cellInTable:table row:0].detailTextLabel.text, @"最忠实");
    XCTAssertEqualObjects([self cellInTable:table row:1].detailTextLabel.text, @"字体保方角");
    XCTAssertEqual([self cellInTable:table row:0].accessoryType, UITableViewCellAccessoryCheckmark);

    selected = 1;
    [NSNotificationCenter.defaultCenter postNotificationName:LWTestOptionsDidChangeNotification object:nil];
    XCTAssertEqual([self cellInTable:table row:0].accessoryType, UITableViewCellAccessoryNone);
    XCTAssertEqual([self cellInTable:table row:1].accessoryType, UITableViewCellAccessoryCheckmark);
}

- (void)testLayoutHasNoAmbiguity {
    UITableView *table = nil;
    LWAppearanceOptionsViewController *vc = [self presentOptionsWithOptions:@[@"A", @"B"]
                                                                   details:nil
                                                             selectedIndex:^NSInteger(void) { return 0; }
                                                                 onSelect:^(NSInteger row) { (void)row; }
                                                      changeNotification:nil
                                                                 table:&table];
    XCTAssertFalse(vc.view.hasAmbiguousLayout);
    XCTAssertFalse(table.hasAmbiguousLayout);
    XCTAssertGreaterThan(table.frame.size.width, 0);
    XCTAssertGreaterThan(table.frame.size.height, 0);
}

@end
