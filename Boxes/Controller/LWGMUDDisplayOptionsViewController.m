//
//  LWGMUDDisplayOptionsViewController.m
//  Boxes
//

#import "LWGMUDDisplayOptionsViewController.h"
#import "LWDisplaySettings.h"
#import "LWAutolayout.h"
#import <math.h>

@interface LWGMUDDisplayOptionsViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) UITableView *tableview;
@property (nonatomic, copy) NSArray<NSNumber *> *scaleOptions;

@end

static NSArray<NSNumber *> *LWGMUDScaleOptions(void) {
    NSMutableArray<NSNumber *> *scales = [NSMutableArray array];
    NSInteger maxPercent = (NSInteger)llround(LWGMUDMaxLCDScale * 100.0);
    NSInteger minPercent = (NSInteger)llround(LWGMUDMinLCDScale * 100.0);
    NSInteger stepPercent = (NSInteger)llround(LWGMUDLCDScaleStep * 100.0);
    for (NSInteger percent = maxPercent; percent >= minPercent; percent -= stepPercent) {
        [scales addObject:@([LWDisplaySettings clampedGmudLCDScale:percent / 100.0])];
    }
    return scales;
}

@implementation LWGMUDDisplayOptionsViewController

- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    if (self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil]) {
        self.title = @"游戏界面 LCD";
        self.scaleOptions = LWGMUDScaleOptions();
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];
    [self setupUI];

    for (NSNotificationName name in @[LWGmudLCDScaleDidChangeNotification,
                                      LWGmudLCDDoubleTapDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(settingsDidChange:)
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
    self.tableview.accessibilityIdentifier = @"gmudSettings.table";
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker *make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];
}

- (void)settingsDidChange:(NSNotification *)notification {
    if ([NSThread isMainThread]) {
        [self.tableview reloadData];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.tableview reloadData];
        });
    }
}

#pragma mark - UITableView

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"交互" : @"默认显示比例";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : self.scaleOptions.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString * const toggleIdentifier = @"GMUDDisplayToggleCell";
    static NSString * const scaleIdentifier = @"GMUDDisplayScaleCell";
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:toggleIdentifier];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                       reuseIdentifier:toggleIdentifier];
            UISwitch *toggle = [[UISwitch alloc] initWithFrame:CGRectZero];
            [toggle addTarget:self action:@selector(doubleTapChanged:)
             forControlEvents:UIControlEventValueChanged];
            toggle.accessibilityIdentifier = @"gmudSettings.switch.doubleTap";
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.textLabel.text = @"双击切换显示";
        ((UISwitch *)cell.accessoryView).on =
            [LWDisplaySettings sharedManager].gmudLCDDoubleTapEnabled;
        cell.accessibilityIdentifier = @"gmudSettings.row.doubleTap";
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:scaleIdentifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                   reuseIdentifier:scaleIdentifier];
    }
    CGFloat scale = self.scaleOptions[indexPath.row].doubleValue;
    cell.textLabel.text = [NSString stringWithFormat:@"%ld%%", (long)llround(scale * 100.0)];
    cell.accessoryType = (fabs([LWDisplaySettings sharedManager].gmudLCDScale - scale) < 0.001)
        ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"gmudSettings.row.%ld",
                                    (long)indexPath.row];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1) return;
    CGFloat scale = self.scaleOptions[indexPath.row].doubleValue;
    [[LWDisplaySettings sharedManager] setGmudLCDScale:scale];
}

- (void)doubleTapChanged:(UISwitch *)sender {
    [[LWDisplaySettings sharedManager] setGmudLCDDoubleTapEnabled:sender.on];
}

@end
