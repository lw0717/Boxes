//
//  LWTipViewController.m
//  Boxes
//

#import "LWTipViewController.h"
#import "LWAutolayout.h"
#import "MBProgressHUD+LW.h"
#import <TipStore/TipStore-Swift.h>

@interface LWTipViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) UITableView *tableview;
@property (nonatomic, copy) NSArray<LWTipProduct *> *products;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, assign) BOOL canPay;

@end

@implementation LWTipViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"支持开发者";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];
    self.products = @[];
    self.canPay = [[LWTipStore shared] canMakePayments];
#ifdef DEBUG
    NSLog(@"[TipVC] viewDidLoad canPay=%d", self.canPay);
#endif

    [self setupUI];
    [self loadProducts];
}

- (void)setupUI {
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

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    [self.view addSubview:self.statusLabel];
    [self.statusLabel lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.center.equalTo(self.view);
        make.left.right.equalTo(self.view).inset(24);
    }];
}

- (void)loadProducts {
    self.canPay = [[LWTipStore shared] canMakePayments];
    if (!self.canPay) {
        self.statusLabel.text = @"当前设备或账户限制了对内购买，无法使用此功能。";
        self.statusLabel.hidden = NO;
        self.tableview.hidden = YES;
        return;
    }

    self.statusLabel.text = @"正在加载商品…";
    self.statusLabel.hidden = NO;

    __weak typeof(self) weakSelf = self;
    [[LWTipStore shared] loadProducts:^(NSArray<LWTipProduct *> * _Nullable products, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.products = error ? @[] : (products ?: @[]);
#ifdef DEBUG
        NSLog(@"[TipVC] loadProducts completion count=%lu error=%@", (unsigned long)strongSelf.products.count, error);
#endif
        strongSelf.statusLabel.hidden = strongSelf.products.count > 0;
        if (strongSelf.products.count == 0 && !error) {
            strongSelf.statusLabel.text = @"暂时没有可购买的商品，请稍后再试。";
        } else if (error) {
            strongSelf.statusLabel.text = @"商品加载失败，请稍后再试。";
        }
        [strongSelf.tableview reloadData];
    }];
}

#pragma mark - UITableView

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.products.count ? 1 : 0;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.products.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"这是一次性的自愿支持，不会解锁任何功能。";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"感谢你帮助这个项目继续更新。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString * const identifier = @"TipProductCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:identifier];
    }
    LWTipProduct *product = self.products[indexPath.row];
    cell.textLabel.text = product.displayName;
    cell.detailTextLabel.text = product.displayPrice;
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= self.products.count) return;

    LWTipProduct *product = self.products[indexPath.row];
    tableView.userInteractionEnabled = NO;
    [MBProgressHUD lw_showLoading:nil toView:self.view];
    __weak typeof(self) weakSelf = self;
    [[LWTipStore shared] purchase:product.identifier completion:^(LWTipPurchaseState state, NSError * _Nullable error) {
        (void)error;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.tableview.userInteractionEnabled = YES;
        if (state == LWTipPurchaseStateSuccess) {
            [MBProgressHUD lw_showMessageThenHide:@"感谢你的支持！"
                                           toView:strongSelf.view
                                           onHide:^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s.navigationController) {
                    [s.navigationController popViewControllerAnimated:YES];
                }
            }];
        } else if (state == LWTipPurchaseStatePending) {
            [MBProgressHUD lw_showMessageThenHide:@"购买已提交，等待批准" toView:strongSelf.view];
        } else if (state == LWTipPurchaseStateFailed) {
            [MBProgressHUD lw_showMessageThenHide:@"购买未完成，请稍后再试" toView:strongSelf.view];
        } else if (state == LWTipPurchaseStateCancelled) {
            [MBProgressHUD lw_closeLoadingView:strongSelf.view];
        }
    }];
}

@end
