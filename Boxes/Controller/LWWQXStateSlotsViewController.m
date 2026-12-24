//
//  LWWQXStateSlotsViewController.m
//  nc1020
//

#import "LWWQXStateSlotsViewController.h"
#import "LWWQXArchive.h"
#import "LWWQXMachineBackend.h"
#import "LWAutolayout.h"
#import "LWFileTools.h"
#import "MBProgressHUD+LW.h"

// Shared integrity checks from the three C++ cores (C linkage, so no C++
// headers are needed here). A missing flash sidecar is valid (legacy saves).
extern bool LWBK4980StateLooksValid(const char *path);
extern bool LWBK4980FlashLooksValid(const char *path);
extern bool LWNC1020StateLooksValid(const char *path);
extern bool LWNC1020NorLooksValid(const char *path);
extern bool LWNC3000StateLooksValid(const char *path);
extern bool LWNC3000FlashOverlayLooksValid(const char *path);

@interface LWWQXStateSlotsViewController () <UITableViewDelegate, UITableViewDataSource>

@property (nonatomic, strong) LWWQXArchive *archive;
@property (nonatomic, strong) LWWQXMachineBackend *backend;
@property (nonatomic, strong) UITableView *tableView;

@end

@implementation LWWQXStateSlotsViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive
                        backend:(LWWQXMachineBackend *)backend {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _archive = archive;
        _backend = backend;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"存档 / 读档";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(doneItemOnClick:)];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableView.delegate = self;
    self.tableView.dataSource = self;
    self.tableView.rowHeight = 56.0;
    [self.view addSubview:self.tableView];
    [self.tableView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];
}

- (void)doneItemOnClick:(id)sender {
    if (self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

- (NSString *)formattedDate:(nullable NSDate *)date {
    if (!date) return @"空";
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateStyle = NSDateFormatterShortStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    return [formatter stringFromDate:date];
}

- (void)showResult:(NSString *)message {
    [MBProgressHUD lw_showMessageThenHide:message toView:self.view];
}

/// Close the snapshot manager (after a successful save/load) and show the
/// toast on the host view so it survives the dismissal.
- (void)finishWithMessage:(NSString *)message {
    UIView *hostView = self.navigationController.presentingViewController.view
        ?: self.presentingViewController.view
        ?: self.view.window
        ?: self.view;
    [self dismissViewControllerAnimated:YES completion:^{
        if (message.length) [MBProgressHUD lw_showMessageThenHide:message toView:hostView];
    }];
}

/// Detect a truncated/corrupt state or flash/NOR companion file for any of
/// the three machines so the list warns instead of showing a normal date.
/// Returns nil for empty or healthy slots; a missing sidecar (legacy state-
/// only save / pristine flash) is left alone.
- (nullable NSString *)corruptionWarningForStatePath:(NSString *)statePath {
    if (!statePath.length) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *stateAbs = [base stringByAppendingPathComponent:statePath];
    if (![fm attributesOfItemAtPath:stateAbs error:nil]) return nil;  // empty slot

    const char *stateCPath = stateAbs.UTF8String;
    if (self.archive.machine == LWWQXMachineTypeBK4980) {
        NSString *sidecarRel = [self.archive flashOverlayPathForStatePath:statePath];
        NSString *sidecarAbs = [base stringByAppendingPathComponent:sidecarRel];
        if (!LWBK4980StateLooksValid(stateCPath)) return @"存档文件损坏";
        if (!LWBK4980FlashLooksValid(sidecarAbs.UTF8String)) return @"闪存文件损坏";
    } else if (self.archive.machine == LWWQXMachineTypeNC1020) {
        NSString *norAbs = [stateAbs stringByAppendingString:@".nor"];
        if (!LWNC1020StateLooksValid(stateCPath)) return @"存档文件损坏";
        if (!LWNC1020NorLooksValid(norAbs.UTF8String)) return @"NOR 备份文件损坏";
    } else if (self.archive.machine == LWWQXMachineTypeNC3000) {
        NSString *sidecarRel = [self.archive flashOverlayPathForStatePath:statePath];
        NSString *sidecarAbs = [base stringByAppendingPathComponent:sidecarRel];
        if (!LWNC3000StateLooksValid(stateCPath)) return @"存档文件损坏";
        if (!LWNC3000FlashOverlayLooksValid(sidecarAbs.UTF8String)) return @"闪存差异文件损坏";
    }
    return nil;
}

#pragma mark - Actions

- (void)restoreAuto {
    NSError *error = nil;
    if ([self.backend loadAutoStateWithError:&error]) {
        [self finishWithMessage:@"已回到上次进度"];
    } else {
        [self showResult:error.localizedDescription ?: @"读档失败"];
    }
}

- (void)confirmRestoreAuto {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"回到上次进度？"
                                                                   message:[self.archive loadStateWarningMessage]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"恢复" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self restoreAuto];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmAutoActionsFromCell:(UITableViewCell *)cell {
    BOOL hasAuto = [self.archive hasAutoState];
    BOOL hasData = [self.archive hasAutoSnapshotData];
    NSString *warning = hasAuto
        ? [self corruptionWarningForStatePath:self.archive.autoStatesPath] : nil;
    NSString *message;
    if (!hasAuto) {
        message = @"自动存档文件缺失，仅残留闪存附属文件，可删除清理。";
    } else if (warning) {
        message = [NSString stringWithFormat:@"上次保存：%@（%@）",
                   [self formattedDate:[self.archive autoStateDate]], warning];
    } else {
        message = [NSString stringWithFormat:@"上次保存：%@",
                   [self formattedDate:[self.archive autoStateDate]]];
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"自动存档"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    if (hasAuto) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"读取自动存档"
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction * _Nonnull action) {
            [self confirmRestoreAuto];
        }]];
    }
    if (hasData) {
        [sheet addAction:[UIAlertAction actionWithTitle:(hasAuto ? @"删除自动存档" : @"删除残留文件")
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction * _Nonnull action) {
            [self confirmDeleteAutoSnapshot];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (popover) {
        popover.sourceView = cell ?: self.view;
        popover.sourceRect = cell ? cell.bounds : self.view.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirmDeleteAutoSnapshot {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除自动存档？"
                                                                   message:@"删除后无法恢复。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self.archive deleteAutoSnapshot];
        [self.tableView reloadData];
        [self showResult:@"已删除"];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showActionsForSlot:(NSUInteger)slot fromCell:(UITableViewCell *)cell {
    NSString *title = [NSString stringWithFormat:@"存档 %lu", (unsigned long)(slot + 1)];
    BOOL exists = [self.archive hasManualStateForSlot:slot];
    BOOL hasData = [self.archive hasManualSnapshotDataForSlot:slot];
    NSString *warning = exists
        ? [self corruptionWarningForStatePath:[self.archive manualStatePathForSlot:slot]] : nil;
    NSString *message;
    if (!exists) {
        message = hasData ? @"存档文件缺失，仅残留闪存附属文件，可删除清理。" : @"此存档位为空";
    } else if (warning) {
        message = [NSString stringWithFormat:@"上次保存：%@（%@）",
                   [self formattedDate:[self.archive manualStateDateForSlot:slot]], warning];
    } else {
        message = [NSString stringWithFormat:@"上次保存：%@",
                   [self formattedDate:[self.archive manualStateDateForSlot:slot]]];
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:(exists ? @"保存到此处（覆盖）" : @"保存到此处")
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction * _Nonnull action) {
        [self saveToSlot:slot];
    }]];
    if (exists) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"读取此存档"
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction * _Nonnull action) {
            [self confirmLoadSlot:slot];
        }]];
    }
    if (hasData) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"删除此存档"
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction * _Nonnull action) {
            [self confirmDeleteSlot:slot];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (popover) {
        popover.sourceView = cell ?: self.view;
        popover.sourceRect = cell ? cell.bounds : self.view.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)saveToSlot:(NSUInteger)slot {
    NSString *path = [self.archive manualStatePathForSlot:slot];
    NSError *error = nil;
    if ([self.backend saveStateToRelativePath:path error:&error]) {
        [self finishWithMessage:[NSString stringWithFormat:@"已保存到存档 %lu", (unsigned long)(slot + 1)]];
    } else {
        [self showResult:error.localizedDescription ?: @"保存失败"];
    }
}

- (void)confirmLoadSlot:(NSUInteger)slot {
    NSString *title = [NSString stringWithFormat:@"读取存档 %lu？", (unsigned long)(slot + 1)];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:[self.archive loadStateWarningMessage]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"读档" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        NSError *error = nil;
        if ([self.backend loadStateFromRelativePath:[self.archive manualStatePathForSlot:slot]
                                              error:&error]) {
            [self finishWithMessage:[NSString stringWithFormat:@"已读取存档 %lu", (unsigned long)(slot + 1)]];
        } else {
            [self showResult:error.localizedDescription ?: @"读档失败"];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmDeleteSlot:(NSUInteger)slot {
    NSString *title = [NSString stringWithFormat:@"删除存档 %lu？", (unsigned long)(slot + 1)];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:@"删除后无法恢复。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self.archive deleteManualStateForSlot:slot];
        [self.tableView reloadData];
        [self showResult:@"已删除"];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.onResetMachine ? 3 : 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return LWWQXManualStateSlotCount;
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"自动存档";
    if (section == 1) return @"手动存档";
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == (self.onResetMachine ? 2 : 1)) {
        return @"每次保存都会同时写入 CPU 状态与机器内闪存；读取会覆盖当前未保存的进度。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const cellID = @"LWWQXStateSlotCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:cellID];
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    if (indexPath.section == 0) {
        BOOL hasAuto = [self.archive hasAutoState];
        BOOL hasData = [self.archive hasAutoSnapshotData];
        NSString *warning = hasAuto
            ? [self corruptionWarningForStatePath:self.archive.autoStatesPath] : nil;
        BOOL orphan = !hasAuto && hasData;
        cell.textLabel.text = @"上次进度";
        cell.detailTextLabel.text = warning ?: (orphan ? @"存档文件缺失"
                                                      : [self formattedDate:[self.archive autoStateDate]]);
        cell.detailTextLabel.textColor = (warning || orphan) ? [UIColor systemRedColor]
                                                             : [UIColor secondaryLabelColor];
        cell.selectionStyle = hasData ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        cell.accessoryType = hasData ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        cell.textLabel.textColor = (hasAuto && !warning) ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    } else if (indexPath.section == 1) {
        NSUInteger slot = (NSUInteger)indexPath.row;
        BOOL exists = [self.archive hasManualStateForSlot:slot];
        BOOL hasData = [self.archive hasManualSnapshotDataForSlot:slot];
        NSString *path = [self.archive manualStatePathForSlot:slot];
        NSString *warning = exists ? [self corruptionWarningForStatePath:path] : nil;
        BOOL orphan = !exists && hasData;
        cell.textLabel.text = [NSString stringWithFormat:@"存档 %lu", (unsigned long)(slot + 1)];
        cell.detailTextLabel.text = warning ?: (orphan ? @"存档文件缺失"
                                                      : [self formattedDate:[self.archive manualStateDateForSlot:slot]]);
        cell.detailTextLabel.textColor = (warning || orphan) ? [UIColor systemRedColor]
                                                             : [UIColor secondaryLabelColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.textColor = (exists && !warning) ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    } else {
        cell.textLabel.text = @"重新开始（清除本机进度）";
        cell.textLabel.textColor = [UIColor systemRedColor];
    }
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    if (indexPath.section == 0) {
        if ([self.archive hasAutoSnapshotData]) [self confirmAutoActionsFromCell:cell];
    } else if (indexPath.section == 1) {
        [self showActionsForSlot:(NSUInteger)indexPath.row fromCell:cell];
    } else if (self.onResetMachine) {
        self.onResetMachine();
    }
}

@end
