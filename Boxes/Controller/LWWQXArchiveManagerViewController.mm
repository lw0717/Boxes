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
#import "LWWQXRootViewController.h"
#import "LWRealMachineDisplayViewController.h"

@interface LWWQXArchiveManagerViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) LWTableView *tableview;

@end

@implementation LWWQXArchiveManagerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    [self.navigationController.navigationBar setHidden:NO];
    self.title = @"模拟器";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];

    [self setupUI];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Restore the bar in step with the pop transition from a full-screen
    // emulator, so it slides back in instead of snapping.  Directly on a plain
    // appearance (no coordinator), e.g. the initial launch.
    UINavigationController *nav = self.navigationController;
    id<UIViewControllerTransitionCoordinator> coordinator = self.transitionCoordinator;
    if (coordinator) {
        [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
            [nav.navigationBar setHidden:NO];
        } completion:nil];
    } else {
        [nav.navigationBar setHidden:NO];
    }
    [self.tableview reloadData];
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
        label;
    });
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];

    // Template rendering lets the adaptive tint color follow light/dark mode.
    UIImage *addImage = [[UIImage imageNamed:@"add"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    UIBarButtonItem *addItem = [[UIBarButtonItem alloc] initWithImage:addImage style:UIBarButtonItemStylePlain target:self action:@selector(addItemOnClick:)];
    addItem.tintColor = [UIColor labelColor];
    self.navigationItem.rightBarButtonItem = addItem;

    UIImage *settingImage = [[UIImage imageNamed:@"setting"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    UIBarButtonItem *settingItem = [[UIBarButtonItem alloc] initWithImage:settingImage style:UIBarButtonItemStylePlain target:self action:@selector(settingItemOnClick:)];
    settingItem.tintColor = [UIColor labelColor];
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
    return [LWWQXArchiveManager sharedInstance].archives.count;
}

- (nonnull UITableViewCell *)tableView:(nonnull UITableView *)tableView cellForRowAtIndexPath:(nonnull NSIndexPath *)indexPath {
    static NSString * const cellReuseIdentifier = @"ArchiveCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellReuseIdentifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellReuseIdentifier];
    }
    NSString *name = [LWWQXArchiveManager sharedInstance].archives.allKeys[indexPath.row];
    cell.textLabel.text = name;
    cell.accessoryType = UITableViewCellAccessoryNone;

    // Per-emulator edit button. Tapping it does not trigger didSelectRowAtIndexPath,
    // so the cell body still launches the emulator as before.
    UIButton *editButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [editButton setTitle:@"编辑" forState:UIControlStateNormal];
    editButton.titleLabel.font = [UIFont systemFontOfSize:14.0];
    editButton.tintColor = [UIColor labelColor];
    editButton.tag = indexPath.row;
    [editButton addTarget:self action:@selector(editButtonOnClick:) forControlEvents:UIControlEventTouchUpInside];
    [editButton sizeToFit];
    cell.accessoryView = editButton;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *name = [LWWQXArchiveManager sharedInstance].archives.allKeys[indexPath.row];
    LWWQXArchive *archive = [[LWWQXArchiveManager sharedInstance] archiveWithName:name];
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
    NSArray *names = [LWWQXArchiveManager sharedInstance].archives.allKeys;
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
