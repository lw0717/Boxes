//
//  LWWQXPoolFilePickerViewController.m
//  nc1020
//

#import "LWWQXPoolFilePickerViewController.h"
#import "LWWQXRomPool.h"
#import "LWAutolayout.h"

@interface LWWQXPoolFilePickerViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, copy) NSString *slot;
@property (nonatomic, assign) LWWQXMachineType machine;
@property (nonatomic, weak) id<LWWQXPoolFilePickerDelegate> delegate;
@property (nonatomic, copy) NSArray<NSDictionary *> *entries;
@property (nonatomic, strong) UITableView *tableview;
@property (nonatomic, strong) UILabel *emptyLabel;

@end

@implementation LWWQXPoolFilePickerViewController

- (instancetype)initWithSlot:(NSString *)slot machine:(LWWQXMachineType)machine delegate:(id<LWWQXPoolFilePickerDelegate>)delegate {
    if (self = [super init]) {
        self.slot = slot;
        self.machine = machine;
        self.delegate = delegate;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"从 ROM 池选择";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];

    self.tableview = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableview.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableview.delegate = self;
    self.tableview.dataSource = self;
    self.tableview.rowHeight = 56.0;
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];

    self.emptyLabel = [[UILabel alloc] init];
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.textColor = [UIColor secondaryLabelColor];
    self.emptyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    [self.view addSubview:self.emptyLabel];
    [self.emptyLabel lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.center.equalTo(self.view);
        make.left.right.equalTo(self.view).inset(24);
    }];

    self.entries = [LWWQXRomPool availableEntriesForSlot:self.slot machine:self.machine];
    self.emptyLabel.hidden = self.entries.count > 0;
    self.tableview.hidden = self.entries.count == 0;
    if (!self.entries.count) {
        self.emptyLabel.text = @"ROM 池里还没有这个文件\n可以从系统文件中选择一次，之后会自动进池共用";
        UIBarButtonItem *systemItem = [[UIBarButtonItem alloc] initWithTitle:@"从系统选择"
                                                                      style:UIBarButtonItemStylePlain
                                                                     target:self
                                                                     action:@selector(useSystemFiles)];
        self.navigationItem.rightBarButtonItem = systemItem;
    }
    [self.tableview reloadData];
}

- (void)useSystemFiles {
    if ([self.delegate respondsToSelector:@selector(poolFilePickerDidRequestSystemFiles:)]) {
        [self.delegate poolFilePickerDidRequestSystemFiles:self];
    }
}

/// Look up an entry with bounds checks, matching the ROM pool management list.
- (nullable NSDictionary *)entryAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 0 || indexPath.row < 0 || indexPath.row >= self.entries.count) return nil;
    return self.entries[indexPath.row];
}

#pragma mark - UITableView
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.entries.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"选择一份已导入的固件（相同固件只存一份）";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString * const identifier = @"PoolFileCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    }
    NSDictionary *entry = [self entryAtIndexPath:indexPath];
    NSString *name = entry[@"name"] ?: @"";
    NSString *kind = entry[@"kind"] ?: @"固件文件";
    NSNumber *size = entry[@"size"] ?: @0;
    NSArray *owners = entry[@"archiveNames"] ?: @[];

    // entries comes from availableEntriesForSlot:machine:, which already
    // filters by model, so no model prefix is needed here.
    NSString *hash = name.stringByDeletingPathExtension;
    if (hash.length > 8) hash = [hash substringToIndex:8];
    NSString *sizeText = [NSByteCountFormatter stringFromByteCount:size.longLongValue
                                                         countStyle:NSByteCountFormatterCountStyleFile];
    cell.textLabel.text = hash.length ? [NSString stringWithFormat:@"%@ (%@)", kind, hash] : kind;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · 被 %lu 个模拟器使用：%@",
        sizeText, (unsigned long)owners.count,
        owners.count ? [owners componentsJoinedByString:@"、"] : @"无"];
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *entry = [self entryAtIndexPath:indexPath];
    NSString *poolName = entry[@"name"];
    if (!poolName.length) return;
    if ([self.delegate respondsToSelector:@selector(poolFilePicker:didPickPoolName:)]) {
        [self.delegate poolFilePicker:self didPickPoolName:poolName];
    }
}

@end
