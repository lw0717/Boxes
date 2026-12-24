//
//  LWWQXArchiveManagerViewController.m
//  NC1020
//
//  Created by lw0717 on 2024/4/16.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import "LWWQXArchiveManagerViewController.h"
#import "LWAddWQXArchiveViewController.h"
#import "LWAboutViewController.h"
#import "MBProgressHUD+LW.h"
#import "LWAutolayout.h"
#import "LWTableView.h"
#import "LWFileTools.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXBackupManager.h"
#import "LWFirstLaunchGuide.h"
#import "LWWQXRootViewController.h"
#import "LWRealMachineDisplayViewController.h"
#import "LWArchiveSortSettings.h"

@interface LWWQXArchiveManagerViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) LWTableView *tableview;
@property (nonatomic, strong) UIBarButtonItem *sortItem;
/// Ordered dictionary keys matching the current sort settings.  Snapshot used
/// by every data-source callback so rows never drift from dictionary order.
@property (nonatomic, copy) NSArray<NSString *> *sortedNames;

@end

@implementation LWWQXArchiveManagerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    [self.navigationController setNavigationBarHidden:NO animated:NO];
    self.title = @"模拟器";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];

    [self setupUI];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(romPoolMigrationDidFinish:)
                                               name:LWWQXArchiveMigrationDidFinishNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(restoreDidFinish:)
                                               name:LWWQXArchiveBackupDidRestoreNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(sortSettingsDidChange:)
                                               name:LWArchiveSortSettingsDidChangeNotification
                                             object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)romPoolMigrationDidFinish:(NSNotification *)notification {
    [self reloadSortedData];
}

- (void)restoreDidFinish:(NSNotification *)notification {
    [self reloadSortedData];
}

- (void)sortSettingsDidChange:(NSNotification *)notification {
    [self reloadSortedData];
}

- (void)reloadSortedData {
    self.sortedNames = [[LWArchiveSortSettings sharedSettings]
                        sortedNamesFromArchives:[LWWQXArchiveManager sharedInstance].archives];
    self.sortItem.menu = [self buildSortMenu];
    [self.tableview reloadData];
}

- (UIMenu *)buildSortMenu {
    LWArchiveSortSettings *settings = [LWArchiveSortSettings sharedSettings];
    NSMutableArray<UIMenuElement *> *modeActions = [NSMutableArray array];
    NSArray<NSNumber *> *modes = @[@(LWArchiveSortModeName), @(LWArchiveSortModeMachine), @(LWArchiveSortModeRecent)];
    for (NSNumber *modeNum in modes) {
        LWArchiveSortMode mode = (LWArchiveSortMode)modeNum.integerValue;
        UIAction *action = [UIAction actionWithTitle:[LWArchiveSortSettings titleForMode:mode]
                                               image:nil
                                          identifier:nil
                                             handler:^(__kindof UIAction * _Nonnull action) {
            [[LWArchiveSortSettings sharedSettings] setMode:mode];
        }];
        action.state = (settings.mode == mode) ? UIMenuElementStateOn : UIMenuElementStateOff;
        [modeActions addObject:action];
    }
    UIMenu *modeMenu = [UIMenu menuWithTitle:@"排序方式"
                                      image:nil
                                 identifier:nil
                                    options:(UIMenuOptionsDisplayInline | UIMenuOptionsSingleSelection)
                                   children:[modeActions copy]];

    UIAction *ascendingAction = [UIAction actionWithTitle:[LWArchiveSortSettings titleForAscending:YES mode:settings.mode]
                                                     image:nil
                                                identifier:nil
                                                   handler:^(__kindof UIAction * _Nonnull action) {
        [[LWArchiveSortSettings sharedSettings] setAscending:YES];
    }];
    ascendingAction.state = settings.ascending ? UIMenuElementStateOn : UIMenuElementStateOff;

    UIAction *descendingAction = [UIAction actionWithTitle:[LWArchiveSortSettings titleForAscending:NO mode:settings.mode]
                                                      image:nil
                                                 identifier:nil
                                                    handler:^(__kindof UIAction * _Nonnull action) {
        [[LWArchiveSortSettings sharedSettings] setAscending:NO];
    }];
    descendingAction.state = settings.ascending ? UIMenuElementStateOff : UIMenuElementStateOn;

    UIMenu *directionMenu = [UIMenu menuWithTitle:@"排列顺序"
                                            image:nil
                                       identifier:nil
                                          options:UIMenuOptionsDisplayInline
                                         children:@[ascendingAction, descendingAction]];
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil options:0 children:@[modeMenu, directionMenu]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Restore the bar in step with the pop transition from a full-screen
    // emulator.  Use the controller API rather than setting UIView.hidden on
    // the bar, so UINavigationController's internal hidden state stays in sync.
    UINavigationController *nav = self.navigationController;
    id<UIViewControllerTransitionCoordinator> coordinator = self.transitionCoordinator;
    if (coordinator) {
        [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
            [nav setNavigationBarHidden:NO animated:NO];
        } completion:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
            // The emulator hides the status bar, so on pop the 20pt status bar
            // only comes back after the transition.  Refresh appearance and
            // force the nav controller to re-layout its bar; otherwise the bar
            // stays at y=0 and the title appears shifted up by one status bar.
            [self setNeedsStatusBarAppearanceUpdate];
            dispatch_async(dispatch_get_main_queue(), ^{
                [nav.view setNeedsLayout];
                [nav.view layoutIfNeeded];
            });
        }];
    } else {
        [nav setNavigationBarHidden:NO animated:NO];
    }
    [self reloadSortedData];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Present only after the controller is in the window hierarchy.  Doing it
    // in viewWillAppear leaves it detached, which logs a warning and may
    // become a hard exception.
    [self maybeShowFirstLaunchGuide];
}

- (void)maybeShowFirstLaunchGuide {
    NSUInteger count = [LWWQXArchiveManager sharedInstance].archives.count;
    if (![LWFirstLaunchGuide needsShowWithArchiveCount:count defaults:NSUserDefaults.standardUserDefaults]) return;
    if (self.presentedViewController) return;

    UIAlertController *guide = [UIAlertController alertControllerWithTitle:@"第一次使用？"
                                                                   message:[LWFirstLaunchGuide message]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [guide addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [LWFirstLaunchGuide markShownInDefaults:NSUserDefaults.standardUserDefaults];
    }]];
    [guide addAction:[UIAlertAction actionWithTitle:@"去添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [LWFirstLaunchGuide markShownInDefaults:NSUserDefaults.standardUserDefaults];
        LWAddWQXArchiveViewController *addVC = [[LWAddWQXArchiveViewController alloc] init];
        [self.navigationController pushViewController:addVC animated:YES];
    }]];
    [self presentViewController:guide animated:YES completion:nil];
}

- (void)setupUI {
    self.tableview = [[LWTableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableview.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableview.delegate = self;
    self.tableview.dataSource = self;
    self.tableview.placeholderView = ({
        UILabel *label = [[UILabel alloc] init];
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        label.textColor = [UIColor secondaryLabelColor];
        label.text = @"还没有模拟器\n点击右上角 + 添加 ROM";
        label.accessibilityIdentifier = @"archive.emptyHint";
        label;
    });
    self.tableview.accessibilityIdentifier = @"archive.list";
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];

    // SF Symbols are template images, so tintColor follows light/dark mode.
    UIImage *addImage = [UIImage systemImageNamed:@"plus"];
    UIBarButtonItem *addItem = [[UIBarButtonItem alloc] initWithImage:addImage style:UIBarButtonItemStylePlain target:self action:@selector(addItemOnClick:)];
    addItem.tintColor = [UIColor labelColor];
    addItem.accessibilityIdentifier = @"archive.add";

    UIImage *sortImage = [UIImage systemImageNamed:@"arrow.up.arrow.down"];
    UIBarButtonItem *sortItem = [[UIBarButtonItem alloc] initWithImage:sortImage
                                                                  menu:[self buildSortMenu]];
    sortItem.tintColor = [UIColor labelColor];
    sortItem.accessibilityIdentifier = @"archive.sort";
    self.sortItem = sortItem;
    self.navigationItem.rightBarButtonItems = @[addItem, sortItem];

    UIImage *settingImage = [UIImage systemImageNamed:@"gearshape"];
    UIBarButtonItem *settingItem = [[UIBarButtonItem alloc] initWithImage:settingImage style:UIBarButtonItemStylePlain target:self action:@selector(settingItemOnClick:)];
    settingItem.tintColor = [UIColor labelColor];
    settingItem.accessibilityIdentifier = @"archive.settings";
    self.navigationItem.leftBarButtonItem = settingItem;
}

#pragma mark - Action
- (void)addItemOnClick:(UIBarButtonItem *)item {
    LWAddWQXArchiveViewController *addVC = [[LWAddWQXArchiveViewController alloc] init];
    [self.navigationController pushViewController:addVC animated:YES];
}

- (void)settingItemOnClick:(UIBarButtonItem *)item {
    LWAboutViewController *settingVc = [[LWAboutViewController alloc] init];
    [self.navigationController pushViewController:settingVc animated:YES];
}

#pragma mark -
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(nonnull UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.sortedNames.count;
}

- (nonnull UITableViewCell *)tableView:(nonnull UITableView *)tableView cellForRowAtIndexPath:(nonnull NSIndexPath *)indexPath {
    static NSString * const cellReuseIdentifier = @"ArchiveSubtitleCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellReuseIdentifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellReuseIdentifier];
    }
    if (indexPath.row >= (NSInteger)self.sortedNames.count) {
        return [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    }
    NSString *name = self.sortedNames[indexPath.row];
    cell.textLabel.text = name;
    // Subtitle shows the emulator model.
    LWWQXArchive *archive = [[LWWQXArchiveManager sharedInstance] archiveWithName:name];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"型号: %@",
                                 LWWQXMachineDisplayName(archive.machine)];
    cell.accessibilityIdentifier = [@"archive.cell." stringByAppendingString:name];
    cell.accessoryType = UITableViewCellAccessoryNone;

    // Per-emulator edit button. Tapping it does not trigger didSelectRowAtIndexPath,
    // so the cell body still launches the emulator as before.
    UIButton *editButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [editButton setTitle:@"编辑" forState:UIControlStateNormal];
    editButton.titleLabel.font = [UIFont systemFontOfSize:14.0];
    editButton.tintColor = [UIColor labelColor];
    editButton.tag = indexPath.row;
    editButton.accessibilityIdentifier = [@"archive.edit." stringByAppendingString:name];
    [editButton addTarget:self action:@selector(editButtonOnClick:) forControlEvents:UIControlEventTouchUpInside];
    [editButton sizeToFit];
    cell.accessoryView = editButton;
    return cell;
}

#pragma mark - Swipe to delete
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return YES;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleDelete;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    NSArray *names = self.sortedNames;
    if (indexPath.row >= (NSInteger)names.count) return;
    NSString *name = names[indexPath.row];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除模拟器？"
                                                                   message:[NSString stringWithFormat:@"「%@」的存档和设置会被删除；共享的 ROM 固件会保留在 ROM 池里（可在设置中清理）。此操作不可恢复。", name]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction * _Nonnull action) {
        // Restore the row that iOS already visually swiped away.
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        if (![[LWWQXArchiveManager sharedInstance] removeArchiveNamed:name]) {
            [MBProgressHUD lw_showMessageThenHide:@"删除失败，配置未能保存" toView:self.view];
        }
        // Snapshot can shrink after removal; rebuild and reload all.
        [self reloadSortedData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    // Ignore taps while a simulator page is already on screen.  A double tap
    // (or a second selection during the push animation) used to stack two
    // simulator pages, each with its own backend/runner driving the one
    // process-global emulator core — that concurrency caused an illegal-opcode
    // assert crash.  The visible page is always the topViewController.
    UIViewController *top = self.navigationController.topViewController;
    if ([top isKindOfClass:[LWWQXRootViewController class]] ||
        [top isKindOfClass:[LWRealMachineDisplayViewController class]]) {
        return;
    }
    if (indexPath.row >= (NSInteger)self.sortedNames.count) return;
    NSString *name = self.sortedNames[indexPath.row];
    LWWQXArchive *archive = [[LWWQXArchiveManager sharedInstance] archiveWithName:name];
    if (!archive) return;
    // Record launch time for the 最近使用 sort order (best-effort save).
    archive.lastOpenedDate = [NSDate date];
    [[LWWQXArchiveManager sharedInstance] save];
    UIViewController *vc;
    if (archive.realMachineDisplay) {
        vc = [[LWRealMachineDisplayViewController alloc] initWithArchive:archive];
    } else {
        vc = [[LWWQXRootViewController alloc] initWithArchive:archive];
    }
    [self.navigationController pushViewController:vc animated:YES];
}

#pragma mark - Action
- (void)editButtonOnClick:(UIButton *)button {
    NSArray *names = self.sortedNames;
    if (button.tag < 0 || (NSUInteger)button.tag >= names.count) {
        return;
    }
    LWWQXArchive *archive = [[LWWQXArchiveManager sharedInstance] archiveWithName:names[button.tag]];
    if (!archive) {
        return;
    }
    LWAddWQXArchiveViewController *editVC = [[LWAddWQXArchiveViewController alloc] initWithArchive:archive];
    [self.navigationController pushViewController:editVC animated:YES];
}

@end
