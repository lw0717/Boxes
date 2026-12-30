//
//  LWAboutViewController.m
//  NC1020
//
//  Created by lw0717 on 2024/4/20.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import "LWAboutViewController.h"
#import "LWAppearanceOptionsViewController.h"
#import "LWGMUDDisplayOptionsViewController.h"
#import "LWDiagnosticOptionsViewController.h"
#import "LWAutolayout.h"
#import "LWThemeManager.h"
#import "LWDisplaySettings.h"
#import "LWWQXRomPool.h"
#import "LWWQXRomPoolViewController.h"
#import "LWTipViewController.h"

@interface LWAboutViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) UITableView *tableview;

@property (nonatomic, strong) NSArray <NSArray *>*titles;
@property (nonatomic, strong) NSArray <NSString *>*headerTitles;
@property (nonatomic, strong) NSDictionary *values;

@end

static NSArray<NSNumber *> *LWThemeModes(void) {
    return @[@(LWThemeModeSystem), @(LWThemeModeLight), @(LWThemeModeDark)];
}

static NSArray<NSNumber *> *LWDisplayModes(void) {
    return @[@(LWLCDRenderModePixel), @(LWLCDRenderModeScale2x),
             @(LWLCDRenderModeScale3x), @(LWLCDRenderModeMMPX)];
}

@implementation LWAboutViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"设置";
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];
    [self setupUI];
    [self setupData];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(appearanceDidChange:)
                                               name:LWThemeDidChangeNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(appearanceDidChange:)
                                               name:LWLCDRenderModeDidChangeNotification
                                             object:nil];
    for (NSNotificationName name in @[LWGmudLCDScaleDidChangeNotification,
                                      LWGmudLCDDoubleTapDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(appearanceDidChange:)
                                                   name:name
                                                 object:nil];
    }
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
    self.headerTitles = @[@"外观", @"存储与诊断", @"支持", @"关于"];
    self.titles = @[
        @[
            @"主题",
            @"显示效果",
            @"游戏界面 LCD",
        ], @[
            @"ROM 池",
            @"诊断",
        ], @[
            @"支持开发者",
        ], @[
            @"项目简介",
            @"隐私策略",
            @"演示视频",
            @"开源地址",
            @"联系我们",
            @"版本号",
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
    BOOL isAppearanceRow = (indexPath.section == 0);
    static NSString * const identifier = @"SettingCellValue1";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                   reuseIdentifier:identifier];
    }
    cell.textLabel.text = title;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"settings.row.%ld.%ld",
                                    (long)indexPath.section, (long)indexPath.row];
    cell.detailTextLabel.text = nil;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;

    if (isAppearanceRow) {
        if (indexPath.row == 0) {
            cell.detailTextLabel.text = [LWThemeManager titleForMode:[LWThemeManager sharedManager].mode];
        } else if (indexPath.row == 1) {
            cell.detailTextLabel.text = [LWDisplaySettings titleForMode:[LWDisplaySettings sharedManager].renderMode];
        } else {
            LWDisplaySettings *settings = [LWDisplaySettings sharedManager];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld%% · 双击%@",
                (long)llround(settings.gmudLCDScale * 100.0),
                settings.gmudLCDDoubleTapEnabled ? @"开" : @"关"];
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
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
    if ([title isEqualToString:@"诊断"]) {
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
        if (indexPath.row == 0) {
            [self pushThemeOptions];
        } else if (indexPath.row == 1) {
            [self pushDisplayOptions];
        } else {
            LWGMUDDisplayOptionsViewController *vc = [[LWGMUDDisplayOptionsViewController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
        return;
    }

    NSString *title = self.titles[indexPath.section][indexPath.row];
    if ([title isEqualToString:@"ROM 池"]) {
        LWWQXRomPoolViewController *poolVC = [[LWWQXRomPoolViewController alloc] init];
        [self.navigationController pushViewController:poolVC animated:YES];
        return;
    }
    if ([title isEqualToString:@"诊断"]) {
        LWDiagnosticOptionsViewController *vc = [[LWDiagnosticOptionsViewController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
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

    // 版本号只是展示，不响应点击；其余「关于」条目都是可打开的链接。
    if ([title isEqualToString:@"版本号"]) return;
    if (value) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:value]
                                         options:@{}
                               completionHandler:nil];
    }
}

#pragma mark - Private
- (void)pushThemeOptions {
    NSArray<NSNumber *> *modes = LWThemeModes();
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:modes.count];
    for (NSNumber *mode in modes) {
        [titles addObject:[LWThemeManager titleForMode:(LWThemeMode)mode.integerValue]];
    }
    LWAppearanceOptionsViewController *optionsVC = [[LWAppearanceOptionsViewController alloc]
        initWithTitle:@"主题"
     identifierPrefix:@"themeOptions"
             options:titles
             details:nil
      selectedIndex:^NSInteger(void) {
          NSUInteger index = [modes indexOfObject:@([LWThemeManager sharedManager].mode)];
          return index == NSNotFound ? 0 : (NSInteger)index;
      }
          onSelect:^(NSInteger row) {
              if (row >= 0 && row < (NSInteger)modes.count) {
                  [[LWThemeManager sharedManager] setMode:(LWThemeMode)modes[row].integerValue];
              }
          }
   changeNotification:LWThemeDidChangeNotification];
    [self.navigationController pushViewController:optionsVC animated:YES];
}

- (void)pushDisplayOptions {
    NSArray<NSNumber *> *modes = LWDisplayModes();
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:modes.count];
    NSMutableArray<NSString *> *details = [NSMutableArray arrayWithCapacity:modes.count];
    for (NSNumber *mode in modes) {
        LWLCDRenderMode renderMode = (LWLCDRenderMode)mode.integerValue;
        [titles addObject:[LWDisplaySettings titleForMode:renderMode]];
        [details addObject:[LWDisplaySettings detailForMode:renderMode]];
    }
    LWAppearanceOptionsViewController *optionsVC = [[LWAppearanceOptionsViewController alloc]
        initWithTitle:@"显示效果"
     identifierPrefix:@"displayOptions"
             options:titles
             details:details
      selectedIndex:^NSInteger(void) {
          NSUInteger index = [modes indexOfObject:@([LWDisplaySettings sharedManager].renderMode)];
          return index == NSNotFound ? 0 : (NSInteger)index;
      }
          onSelect:^(NSInteger row) {
              if (row >= 0 && row < (NSInteger)modes.count) {
                  [[LWDisplaySettings sharedManager] setRenderMode:(LWLCDRenderMode)modes[row].integerValue];
              }
          }
   changeNotification:LWLCDRenderModeDidChangeNotification];
    [self.navigationController pushViewController:optionsVC animated:YES];
}

- (void)appearanceDidChange:(NSNotification *)notification {
    // Managers may post from a background thread; UIKit must run on main.
    if ([NSThread isMainThread]) {
        [self.tableview reloadData];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.tableview reloadData];
        });
    }
}

@end
