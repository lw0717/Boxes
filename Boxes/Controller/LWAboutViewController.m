//
//  LWAboutViewController.m
//  NC1020
//
//  Created by lw0717 on 2024/4/20.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import "LWAboutViewController.h"
#import "LWAutolayout.h"
#import "LWThemeManager.h"
#import "LWDisplaySettings.h"
#import "LWWQXRomPool.h"
#import "LWWQXRomPoolViewController.h"
#import "LWTipViewController.h"
#import "LWWQXBackupManager.h"
#import "LWHardwareInputMapping.h"
#import "MBProgressHUD+LW.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface LWAboutViewController () <UITableViewDelegate, UITableViewDataSource, UIDocumentPickerDelegate>

@property (nonatomic, strong) UITableView *tableview;

@property (nonatomic, strong) NSArray <NSArray *>*titles;
@property (nonatomic, strong) NSArray <NSString *>*headerTitles;
@property (nonatomic, strong) NSDictionary *values;

@end

@implementation LWAboutViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"设置";
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];
    [self setupUI];
    [self setupData];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(themeDidChange:)
                                               name:LWThemeDidChangeNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(displayModeDidChange:)
                                               name:LWLCDRenderModeDidChangeNotification
                                             object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableview reloadData];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)setupUI {
    self.tableview = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableview.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableview.delegate = self;
    self.tableview.dataSource = self;
    self.tableview.accessibilityIdentifier = @"settings.table";
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];
}

- (void)setupData {
    self.headerTitles = @[@"外观", @"存储", @"支持", @"关于", @"显示效果"];
    self.titles = @[
        @[
            [LWThemeManager titleForMode:LWThemeModeSystem],
            [LWThemeManager titleForMode:LWThemeModeLight],
            [LWThemeManager titleForMode:LWThemeModeDark],
        ], @[
            @"ROM 池",
        ], @[
            @"支持开发者",
        ], @[
            @"项目简介",
            @"隐私策略",
            @"演示视频",
            @"开源地址",
            @"联系我们",
            @"版本号",
        ], @[
            [LWDisplaySettings titleForMode:LWLCDRenderModePixel],
            [LWDisplaySettings titleForMode:LWLCDRenderModeScale2x],
            [LWDisplaySettings titleForMode:LWLCDRenderModeScale3x],
            [LWDisplaySettings titleForMode:LWLCDRenderModeMMPX],
        ],
    ];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    self.values = @{
        @"项目简介": @"https://boxes.lw0717.com",
        @"隐私策略": @"https://boxes.lw0717.com/privacy.html",
        @"演示视频": @"https://www.bilibili.com/video/BV1gpmSztEqC/",
        @"开源地址": @"https://github.com/lw0717/Boxes",
        @"联系我们": @"boxes.app@outlook.com",
        @"版本号" : [NSString stringWithFormat:@"%@.%@", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"]],
    };
}

#pragma mark -
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.titles.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.titles[section].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section >= self.headerTitles.count) {
        return nil;
    }
    NSString *title = self.headerTitles[section];
    return title.length ? title : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *title = self.titles[indexPath.section][indexPath.row];
    BOOL isThemeRow = (indexPath.section == 0);
    BOOL isDisplayRow = (indexPath.section == self.headerTitles.count - 1);
    NSString *identifier = isThemeRow ? @"SettingCellDefault" : @"SettingCellValue1";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:(isThemeRow ? UITableViewCellStyleDefault : UITableViewCellStyleValue1)
                                   reuseIdentifier:identifier];
    }
    cell.textLabel.text = title;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"settings.row.%ld.%ld",
                                    (long)indexPath.section, (long)indexPath.row];
    cell.detailTextLabel.text = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;

    if (indexPath.section == 0) {
        LWThemeMode selected = [LWThemeManager sharedManager].mode;
        cell.accessoryType = [self themeModeForRow:indexPath.row] == selected
            ? UITableViewCellAccessoryCheckmark
            : UITableViewCellAccessoryNone;
        return cell;
    }

    if (isDisplayRow) {
        LWLCDRenderMode mode = [self displayModeForRow:indexPath.row];
        cell.accessoryType = mode == [LWDisplaySettings sharedManager].renderMode
            ? UITableViewCellAccessoryCheckmark
            : UITableViewCellAccessoryNone;
        cell.detailTextLabel.text = [LWDisplaySettings detailForMode:mode];
        return cell;
    }

    if ([title isEqualToString:@"ROM 池"]) {
        NSArray *entries = [LWWQXRomPool poolEntries];
        NSUInteger unused = 0;
        for (NSDictionary *entry in entries) {
            if (![entry[@"referenced"] boolValue]) unused++;
        }
        cell.detailTextLabel.text = unused > 0
            ? [NSString stringWithFormat:@"%lu 个未使用", (unsigned long)unused]
            : (entries.count ? @"无未使用文件" : @"空");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if ([title isEqualToString:@"导出备份"]) {
        cell.detailTextLabel.text = @"固件与存档";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if ([title isEqualToString:@"导入备份"]) {
        cell.detailTextLabel.text = @"从 zip 恢复";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    NSString *value = self.values[title];
    if (value) {
        cell.detailTextLabel.text = value;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == 0) {
        [[LWThemeManager sharedManager] setMode:[self themeModeForRow:indexPath.row]];
        [tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationAutomatic];
        return;
    }

    if (indexPath.section == self.headerTitles.count - 1) {
        // setRenderMode: posts LWLCDRenderModeDidChangeNotification, which
        // refreshes this table via displayModeDidChange:.
        [[LWDisplaySettings sharedManager] setRenderMode:[self displayModeForRow:indexPath.row]];
        return;
    }

    NSString *title = self.titles[indexPath.section][indexPath.row];
    if ([title isEqualToString:@"ROM 池"]) {
        LWWQXRomPoolViewController *poolVC = [[LWWQXRomPoolViewController alloc] init];
        [self.navigationController pushViewController:poolVC animated:YES];
        return;
    }

    if ([title isEqualToString:@"导出备份"]) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        NSURL *url = [LWWQXBackupManager suggestedBackupURL];
        [MBProgressHUD lw_showLoading:@"正在打包…" toView:self.view];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSError *error = nil;
            BOOL ok = [LWWQXBackupManager createBackupToURL:url error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                [MBProgressHUD lw_closeLoadingView:self.view];
                if (!ok) {
                    [MBProgressHUD lw_showMessageThenHide:(error.localizedDescription ?: @"导出失败")
                                                    toView:self.view];
                    return;
                }
                UIActivityViewController *activity = [[UIActivityViewController alloc]
                    initWithActivityItems:@[url] applicationActivities:nil];
                activity.popoverPresentationController.sourceView = cell;
                activity.popoverPresentationController.sourceRect = cell.bounds;
                [self presentViewController:activity animated:YES completion:nil];
            });
        });
        return;
    }

    if ([title isEqualToString:@"导入备份"]) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeZIP]];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
        return;
    }

    if ([title isEqualToString:@"支持开发者"]) {
        LWTipViewController *tipVC = [[LWTipViewController alloc] init];
        [self.navigationController pushViewController:tipVC animated:YES];
        return;
    }

    NSString *value = self.values[title];
    if ([title isEqualToString:@"联系我们"]) {
        // 邮箱走 mailto，而不是当成普通文本。
        NSURL *mailURL = [NSURL URLWithString:[@"mailto:" stringByAppendingString:value ?: @""]];
        if (mailURL) {
            [UIApplication.sharedApplication openURL:mailURL options:@{} completionHandler:nil];
        }
        return;
    }

    if ([title isEqualToString:@"外接设备按键"]) {
        UIAlertController *help = [UIAlertController alertControllerWithTitle:@"外接设备按键"
                                                                     message:[LWHardwareInputMapping helpTextForMachine:0]
                                                              preferredStyle:UIAlertControllerStyleAlert];
        [help addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:help animated:YES completion:nil];
        return;
    }

    // 版本号只是展示，不响应点击；其余「关于」条目都是可打开的链接。
    if ([title isEqualToString:@"版本号"]) return;
    if (value) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:value]
                                         options:@{}
                               completionHandler:nil];
    }
}

#pragma mark - Private
- (LWThemeMode)themeModeForRow:(NSInteger)row {
    switch (row) {
        case 1: return LWThemeModeLight;
        case 2: return LWThemeModeDark;
        case 0:
        default: return LWThemeModeSystem;
    }
}

- (LWLCDRenderMode)displayModeForRow:(NSInteger)row {
    switch (row) {
        case 0: return LWLCDRenderModePixel;
        case 1: return LWLCDRenderModeScale2x;
        case 2: return LWLCDRenderModeScale3x;
        case 3: return LWLCDRenderModeMMPX;
        default: return LWLCDRenderModePixel;
    }
}

- (void)themeDidChange:(NSNotification *)notification {
    [self.tableview reloadData];
}

- (void)displayModeDidChange:(NSNotification *)notification {
    [self.tableview reloadData];
}

#pragma mark - UIDocumentPickerDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    [MBProgressHUD lw_showLoading:@"正在恢复…" toView:self.view];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        BOOL ok = [LWWQXBackupManager restoreBackupFromURL:url error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (scoped) [url stopAccessingSecurityScopedResource];
            [MBProgressHUD lw_closeLoadingView:self.view];
            [MBProgressHUD lw_showMessageThenHide:(ok ? @"已恢复备份" : (error.localizedDescription ?: @"恢复失败"))
                                            toView:self.view];
        });
    });
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
}

@end
