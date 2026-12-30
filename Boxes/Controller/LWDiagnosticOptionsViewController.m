//
//  LWDiagnosticOptionsViewController.m
//  Boxes
//

#import "LWDiagnosticOptionsViewController.h"
#import "LWDiagnosticExporter.h"
#import "LWDiagnosticLog.h"
#import "LWAutolayout.h"

@interface LWDiagnosticOptionsViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) UITableView *tableview;

@end

@implementation LWDiagnosticOptionsViewController

- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    if (self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil]) {
        self.title = @"诊断";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];
    [self setupUI];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableview reloadData];
}

- (void)setupUI {
    self.tableview = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableview.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableview.delegate = self;
    self.tableview.dataSource = self;
    self.tableview.rowHeight = UITableViewAutomaticDimension;
    self.tableview.estimatedRowHeight = 64.0;
    self.tableview.accessibilityIdentifier = @"diagnosticOptions.table";
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker *make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];
}

#pragma mark - UITableView

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"诊断记录仅保存在本机，需要时手动导出，不会自动上传。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString * const exportIdentifier = @"DiagnosticExportCell";
    static NSString * const toggleIdentifier = @"DiagnosticToggleCell";
    if (indexPath.row == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:exportIdentifier];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                       reuseIdentifier:exportIdentifier];
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        }
        cell.textLabel.text = @"导出诊断包";
        cell.detailTextLabel.text = @"打包日志、配置与运行快照供分享，不含 ROM、固件与存档";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityIdentifier = @"diagnosticOptions.row.0";
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:toggleIdentifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                   reuseIdentifier:toggleIdentifier];
        cell.detailTextLabel.numberOfLines = 0;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        UISwitch *toggle = [[UISwitch alloc] initWithFrame:CGRectZero];
        [toggle addTarget:self action:@selector(detailedDiagnosticsChanged:)
         forControlEvents:UIControlEventValueChanged];
        toggle.accessibilityIdentifier = @"diagnosticOptions.switch.detailedDiagnostics";
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    cell.textLabel.text = @"详细诊断";
    cell.detailTextLabel.text = @"记录核心输出并加密集采样，排查问题时再开启";
    ((UISwitch *)cell.accessoryView).on = [LWDiagnosticLog detailedDiagnosticsEnabled];
    cell.accessibilityIdentifier = @"diagnosticOptions.row.1";
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row != 0) return;
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    [LWDiagnosticExporter shareDiagnosticPackageFromViewController:self sourceView:cell];
}

- (void)detailedDiagnosticsChanged:(UISwitch *)sender {
    [LWDiagnosticLog setDetailedDiagnosticsEnabled:sender.on];
}

@end
