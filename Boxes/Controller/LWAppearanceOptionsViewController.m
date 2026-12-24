//
//  LWAppearanceOptionsViewController.m
//  Boxes
//

#import "LWAppearanceOptionsViewController.h"
#import "LWAutolayout.h"

@interface LWAppearanceOptionsViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) UITableView *tableview;
@property (nonatomic, copy) NSString *identifierPrefix;
@property (nonatomic, copy) NSArray<NSString *> *options;
@property (nonatomic, copy, nullable) NSArray<NSString *> *details;
@property (nonatomic, copy) NSInteger (^selectedIndex)(void);
@property (nonatomic, copy) void (^onSelect)(NSInteger row);
@property (nonatomic, assign) BOOL observesExternalChanges;

@end

@implementation LWAppearanceOptionsViewController

- (instancetype)initWithTitle:(NSString *)title
             identifierPrefix:(NSString *)identifierPrefix
                      options:(NSArray<NSString *> *)options
                      details:(nullable NSArray<NSString *> *)details
               selectedIndex:(NSInteger (^)(void))selectedIndex
                   onSelect:(void (^)(NSInteger row))onSelect
        changeNotification:(nullable NSNotificationName)changeNotification {
    if (self = [super initWithNibName:nil bundle:nil]) {
        self.title = title;
        _identifierPrefix = [identifierPrefix copy];
        _options = [options copy];
        _details = [details copy];
        _selectedIndex = [selectedIndex copy];
        _onSelect = [onSelect copy];
        _observesExternalChanges = (changeNotification != nil);
        if (changeNotification) {
            [NSNotificationCenter.defaultCenter addObserver:self
                                                   selector:@selector(optionsDidChange:)
                                                       name:changeNotification
                                                     object:nil];
        }
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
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
    self.tableview.accessibilityIdentifier = [self.identifierPrefix stringByAppendingString:@".table"];
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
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
    return self.options.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *identifier = self.details ? @"AppearanceOptionCellValue1" : @"AppearanceOptionCellDefault";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:(self.details ? UITableViewCellStyleValue1 : UITableViewCellStyleDefault)
                                   reuseIdentifier:identifier];
    }
    cell.textLabel.text = self.options[indexPath.row];
    cell.detailTextLabel.text = (self.details && indexPath.row < self.details.count)
        ? self.details[indexPath.row] : nil;
    cell.accessoryType = indexPath.row == self.selectedIndex()
        ? UITableViewCellAccessoryCheckmark
        : UITableViewCellAccessoryNone;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"%@.row.%ld",
                                    self.identifierPrefix, (long)indexPath.row];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    self.onSelect(indexPath.row);
    // With a change notification, optionsDidChange: already reloads the table.
    if (!self.observesExternalChanges) {
        [tableView reloadData];
    }
}

- (void)optionsDidChange:(NSNotification *)notification {
    // LWThemeManager posts on the caller's thread; UIKit must be touched on main.
    if ([NSThread isMainThread]) {
        [self.tableview reloadData];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.tableview reloadData];
        });
    }
}

@end
