//
//  LWWQXRomPoolViewController.m
//  nc1020
//

#import "LWWQXRomPoolViewController.h"
#import "LWWQXArchive.h"
#import "LWWQXRomPool.h"
#import "LWWQXArchiveManager.h"
#import "LWAutolayout.h"
#import "MBProgressHUD+LW.h"

@interface LWWQXRomPoolViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) UITableView *tableview;
@property (nonatomic, copy) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, copy) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) UILabel *emptyLabel;

@end

@implementation LWWQXRomPoolViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"ROM 池";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];

    [self setupUI];
    [self reloadEntries];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(romPoolMigrationDidFinish:)
                                               name:LWWQXArchiveMigrationDidFinishNotification
                                             object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)romPoolMigrationDidFinish:(NSNotification *)notification {
    [self reloadEntries];
}

- (void)setupUI {
    self.tableview = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableview.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableview.delegate = self;
    self.tableview.dataSource = self;
    self.tableview.rowHeight = 56.0;
    self.tableview.accessibilityIdentifier = @"romPool.table";
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];

    self.emptyLabel = [[UILabel alloc] init];
    self.emptyLabel.text = @"ROM 池为空\n添加模拟器并导入固件后，相同的 ROM 会自动共用一份\n\nNC1020：obj_lu.bin\nNC3000：nc3000.nor、nc3000.nand（061.dat 可选，用于发音）\n4980：8.BIN、E.BIN（.gam 可选）";
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.textColor = [UIColor secondaryLabelColor];
    self.emptyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.emptyLabel.accessibilityIdentifier = @"romPool.emptyHint";
    [self.view addSubview:self.emptyLabel];
    [self.emptyLabel lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.center.equalTo(self.view);
        make.left.right.equalTo(self.view).inset(24);
    }];
}

- (void)reloadEntries {
    NSArray<NSDictionary *> *entries = [LWWQXRomPool poolEntries];
    NSArray<NSNumber *> *machines = @[@(LWWQXMachineTypeNC1020), @(LWWQXMachineTypeNC3000),
                                      @(LWWQXMachineTypeBK4980), @(LWWQXMachineTypeUnknown)];
    NSMutableArray<NSArray<NSDictionary *> *> *sections = [NSMutableArray array];
    NSMutableArray<NSString *> *sectionTitles = [NSMutableArray array];
    for (NSNumber *machine in machines) {
        NSMutableArray<NSDictionary *> *group = [NSMutableArray array];
        for (NSDictionary *entry in entries) {
            if ([entry[@"machine"] integerValue] == machine.integerValue) {
                [group addObject:entry];
            }
        }
        if (group.count) {
            [sections addObject:[group copy]];
            [sectionTitles addObject:LWWQXMachineDisplayName((LWWQXMachineType)machine.integerValue)];
        }
    }
    self.sections = [sections copy];
    self.sectionTitles = [sectionTitles copy];
    self.emptyLabel.hidden = entries.count > 0;
    self.tableview.hidden = entries.count == 0;
    [self.tableview reloadData];
}

/// Look up an entry by section + row with bounds checks, so the data source
/// and editing callbacks all resolve the same grouped snapshot.
- (nullable NSDictionary *)entryAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section >= self.sections.count) return nil;
    NSArray<NSDictionary *> *group = self.sections[indexPath.section];
    if (indexPath.row >= group.count) return nil;
    return group[indexPath.row];
}

/// Delete an unreferenced pool file by name, then refresh the grouped list.
- (void)deleteUnreferencedRomNamed:(NSString *)name {
    NSError *error = nil;
    if ([LWWQXRomPool removeUnreferencedRomNamed:name error:&error]) {
        [self reloadEntries];
    } else {
        [MBProgressHUD lw_showMessageThenHide:(error.localizedDescription ?: @"删除失败") toView:self.view];
    }
}

#pragma mark - UITableView
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section < self.sections.count ? self.sections[section].count : 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section < self.sectionTitles.count ? self.sectionTitles[section] : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString * const identifier = @"RomPoolCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    }
    NSDictionary *entry = [self entryAtIndexPath:indexPath];
    NSString *name = entry[@"name"] ?: @"";
    NSString *kind = entry[@"kind"] ?: @"固件文件";
    NSNumber *size = entry[@"size"] ?: @0;
    NSArray *owners = entry[@"archiveNames"] ?: @[];

    // Short hash in the title disambiguates identical firmware types; keep the
    // subtitle for size + users so neither gets truncated by the long hash.
    NSString *hash = name.stringByDeletingPathExtension;
    if (hash.length > 8) hash = [hash substringToIndex:8];
    NSString *sizeText = [NSByteCountFormatter stringFromByteCount:size.longLongValue
                                                         countStyle:NSByteCountFormatterCountStyleFile];
    cell.textLabel.text = hash.length
        ? [NSString stringWithFormat:@"%@ (%@)", kind, hash] : kind;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · 被 %lu 个模拟器使用：%@",
        sizeText, (unsigned long)owners.count,
        owners.count ? [owners componentsJoinedByString:@"、"] : @"无"];
    return cell;
}

/// Only unreferenced files get the delete action.
- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *entry = [self entryAtIndexPath:indexPath];
    if (!entry) return UITableViewCellEditingStyleNone;
    return [entry[@"referenced"] boolValue] ? UITableViewCellEditingStyleNone : UITableViewCellEditingStyleDelete;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    NSDictionary *entry = [self entryAtIndexPath:indexPath];
    if ([entry[@"referenced"] boolValue]) return;
    NSString *name = entry[@"name"];
    if (!name.length) return;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除未使用的 ROM？"
                                                                   message:[NSString stringWithFormat:@"%@ 已没有任何模拟器使用，删除后不可恢复。", name]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self deleteUnreferencedRomNamed:name];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
