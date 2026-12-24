//
//  LWAddWQXArchiveViewController.m
//  NC1020
//
//  Created by lw0717 on 2024/4/21.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import "LWAddWQXArchiveViewController.h"
#import "MBProgressHUD+LW.h"
#import "LWFileTools.h"
#import "LWAutolayout.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXRomPool.h"
#import "LWWQXPoolFilePickerViewController.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#define AddCellReuseIdentifier @"AddCellReuseIdentifier"

static BOOL LWFileSizeAtPath(NSString *path, unsigned long long *outSize) {
    if (!path.length) return NO;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    // Only regular files have a meaningful payload size; a directory's
    // attributes report a small allocation size that could pass .gam checks.
    if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) return NO;
    if (outSize) *outSize = [attrs[NSFileSize] unsignedLongLongValue];
    return YES;
}

@interface LWAddWQXArchiveViewController () <UITableViewDelegate, UITableViewDataSource, UIDocumentPickerDelegate, LWWQXPoolFilePickerDelegate>

@property (nonatomic, strong) UIDocumentPickerViewController *documentPickerVC;
@property (nonatomic, strong) UITableView *tableview;
@property (nonatomic, strong) UITextField *textField;
@property (nonatomic, strong) LWWQXArchive *archive;
/// 编辑模式下的原始名字（config.json 的 key）；为空表示新增模式。
@property (nonatomic, copy) NSString *originalName;
/// 切换机型时暂存各机型的文件名配置，切回来不会丢失用户自定义文件名。
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSDictionary *> *machineConfigs;

@property (nonatomic, assign) BOOL addRom;
@property (nonatomic, assign) BOOL addSecond;
@property (nonatomic, assign) BOOL addGam;
@property (nonatomic, assign) BOOL addNand0;
@property (nonatomic, assign) BOOL addDsp;
@property (nonatomic, assign) NSInteger selectedFileSlot;
@property (nonatomic, strong) UISegmentedControl *machineControl;
@property (nonatomic, strong) UISwitch *realMachineSwitch;
@property (nonatomic, strong) UISwitch *speedUpSwitch;
@property (nonatomic, strong) UISwitch *mutedSwitch;

@end

@implementation LWAddWQXArchiveViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        // Work on a copy so cancelling the edit leaves the stored archive untouched.
        self.archive = [[LWWQXArchive alloc] initWithDictionary:archive.toDictionary];
        self.originalName = archive.name;
        self.machineConfigs = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.originalName.length ? @"编辑模拟器" : @"添加 Rom";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationController.navigationBar.tintColor = [UIColor labelColor];
    if (!self.archive) {
        self.archive = [[LWWQXArchive alloc] init];
        self.archive.directory = [NSUUID UUID].UUIDString;
        self.machineConfigs = [NSMutableDictionary dictionary];
        BOOL isDirectory = NO;
        NSString *documentPath = [LWFileTools documentDirectoryPath];
        NSString *directoryPath = [documentPath stringByAppendingPathComponent:self.archive.directory];
        if (![LWFileTools fileExistsAtPath:directoryPath isDirectory:&isDirectory]) {
            [LWFileTools createDirectoryAtPath:directoryPath error:nil];
        }
    }
    self.selectedFileSlot = 0;
    self.textField = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 300, 44)];
    self.textField.placeholder = @"请输入名字";
    self.textField.textAlignment = NSTextAlignmentRight;
    self.textField.text = self.archive.name;
    self.textField.accessibilityIdentifier = @"archive.add.name";

    [self setupUI];
    if (self.originalName.length) {
        [self syncFileSelectionFlags];
    }
}

/// 编辑模式下从已有文件反推各槽位的“已选择”状态。
- (void)syncFileSelectionFlags {
    NSString *basePath = [LWFileTools documentDirectoryPath];
    BOOL isDirectory = NO;
    LWWQXMachineType m = self.archive.machine;
    NSString *romPath = m == LWWQXMachineTypeBK4980 ? self.archive.bk8Path : self.archive.romPath;
    NSString *secondPath = m == LWWQXMachineTypeNC3000 ? self.archive.nandPath : (m == LWWQXMachineTypeBK4980 ? self.archive.bkEPath : self.archive.flsPath);
    self.addRom = romPath.length > 0 && [LWFileTools fileExistsAtPath:[basePath stringByAppendingPathComponent:romPath] isDirectory:&isDirectory];
    self.addSecond = secondPath.length > 0 && [LWFileTools fileExistsAtPath:[basePath stringByAppendingPathComponent:secondPath] isDirectory:&isDirectory];
    self.addGam = m == LWWQXMachineTypeBK4980 && self.archive.gamPath.length > 0 && [LWFileTools fileExistsAtPath:[basePath stringByAppendingPathComponent:self.archive.gamPath] isDirectory:&isDirectory];
    self.addNand0 = self.archive.nand0Name.length > 0 && [LWFileTools fileExistsAtPath:[basePath stringByAppendingPathComponent:self.archive.nand0Path] isDirectory:&isDirectory];
    self.addDsp = self.archive.dspFirmwareName.length > 0 && [LWFileTools fileExistsAtPath:[basePath stringByAppendingPathComponent:self.archive.dspFirmwarePath] isDirectory:&isDirectory];
}

- (void)setupUI {
    self.tableview = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableview.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableview.delegate = self;
    self.tableview.dataSource = self;
    self.tableview.accessibilityIdentifier = @"archive.add.table";
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];

    UIBarButtonItem *finishItem = [[UIBarButtonItem alloc] initWithTitle:@"完成" style:UIBarButtonItemStylePlain target:self action:@selector(finishItemOnClick:)];
    finishItem.tintColor = [UIColor labelColor];
    finishItem.accessibilityIdentifier = @"archive.add.finish";
    self.navigationItem.rightBarButtonItem = finishItem;

    UIBarButtonItem *cancelItem = [[UIBarButtonItem alloc] initWithTitle:@"取消" style:UIBarButtonItemStylePlain target:self action:@selector(cancelItemOnClick:)];
    cancelItem.tintColor = [UIColor labelColor];
    cancelItem.accessibilityIdentifier = @"archive.add.cancel";
    self.navigationItem.leftBarButtonItem = cancelItem;
}

- (void)finishItemOnClick:(UIBarButtonItem *)item {
    NSString *name = self.textField.text;
    if (name.length == 0) {
        [MBProgressHUD lw_showMessageThenHide:@"请先输入名字" toView:self.view];
        return;
    }
    if (![name isEqualToString:self.originalName] &&
        [[LWWQXArchiveManager sharedInstance] archiveWithName:name]) {
        [MBProgressHUD lw_showMessageThenHide:@"该名字已存在" toView:self.view];
        return;
    }
    self.archive.name = name;
    BOOL isDirectory = NO;
    NSString *documentPath = [LWFileTools documentDirectoryPath];
    LWWQXMachineType m = self.archive.machine;
    NSString *firstPath, *secondPath, *firstFile, *secondFile;
    if (m == LWWQXMachineTypeBK4980) {
        firstPath = [documentPath stringByAppendingPathComponent:self.archive.bk8Path];
        secondPath = [documentPath stringByAppendingPathComponent:self.archive.bkEPath];
        firstFile = @"8.BIN 字体 ROM";
        secondFile = @"E.BIN 系统 ROM";
    } else {
        firstPath = [documentPath stringByAppendingPathComponent:self.archive.romPath];
        firstFile = m == LWWQXMachineTypeNC3000 ? @"NOR 文件" : @"Rom 文件";
        secondPath = m == LWWQXMachineTypeNC3000
            ? [documentPath stringByAppendingPathComponent:self.archive.nandPath]
            : [documentPath stringByAppendingPathComponent:self.archive.flsPath];
        secondFile = m == LWWQXMachineTypeNC3000 ? @"NAND 文件" : @"fls 文件";
    }
    if (![LWFileTools fileExistsAtPath:firstPath isDirectory:&isDirectory]) {
        [self handleMissingRequiredFileNamed:firstFile];
        return;
    }
    if (![LWFileTools fileExistsAtPath:secondPath isDirectory:&isDirectory]) {
        [self handleMissingRequiredFileNamed:secondFile];
        return;
    }
    if (m == LWWQXMachineTypeBK4980) {
        unsigned long long size = 0;
        if (!LWFileSizeAtPath(firstPath, &size) || size != 0x200000) {
            [self handleInvalidRequiredFileNamed:firstFile];
            return;
        }
        if (!LWFileSizeAtPath(secondPath, &size) || size != 0x200000) {
            [self handleInvalidRequiredFileNamed:secondFile];
            return;
        }
        if (!self.originalName.length) {
            NSString *gamRel = self.archive.gamPath;
            if (gamRel.length) {
                NSString *gamPath = [documentPath stringByAppendingPathComponent:gamRel];
                unsigned long long gamSize = 0;
                if (!LWFileSizeAtPath(gamPath, &gamSize) ||
                    gamSize < 0x46 || gamSize > 0x1e0000) {
                    [MBProgressHUD lw_showMessageThenHide:@"游戏资料 .gam 大小无效（需 70 B～1920 KiB）"
                                                   toView:self.view];
                    return;
                }
            }
        }
    }
    BOOL saved = NO;
    if (self.originalName.length) {
        saved = [[LWWQXArchiveManager sharedInstance] updateArchive:self.archive
                                                           oldName:self.originalName];
    } else {
        saved = [[LWWQXArchiveManager sharedInstance] addArchive:self.archive];
    }
    if (!saved) {
        [MBProgressHUD lw_showMessageThenHide:@"保存失败，请重试" toView:self.view];
        return;
    }
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)cancelItemOnClick:(UIBarButtonItem *)item {
    // 编辑模式复用已有目录，取消时绝不能删除用户文件。
    if (!self.originalName.length) {
        NSString *documentPath = [LWFileTools documentDirectoryPath];
        NSString *directoryPath = [documentPath stringByAppendingPathComponent:self.archive.directory];
        [LWFileTools removeItemAtPath:directoryPath error:nil];
    }
    [self.navigationController popViewControllerAnimated:YES];
}

#pragma mark - Private
/// 新建时提示先去选择固件；编辑时文件行已锁定，改为提供一键删除该模拟器的入口。
- (void)handleMissingRequiredFileNamed:(NSString *)fileName {
    if (!self.originalName.length) {
        [MBProgressHUD lw_showMessageThenHide:[NSString stringWithFormat:@"请先选择 %@", fileName] toView:self.view];
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"缺少固件文件"
                         message:[NSString stringWithFormat:@"「%@」缺少 %@，无法保存。删除该模拟器后可重新创建。", self.originalName, fileName]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除模拟器" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [weakSelf deleteEditedArchive];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// 编辑模式下固件文件存在但大小不对（例如被截断的 8.BIN / E.BIN）。
- (void)handleInvalidRequiredFileNamed:(NSString *)fileName {
    NSString *reason = [NSString stringWithFormat:@"%@ 必须为 2 MiB（2097152 字节）", fileName];
    if (!self.originalName.length) {
        [MBProgressHUD lw_showMessageThenHide:reason toView:self.view];
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"固件文件不可用"
                         message:[NSString stringWithFormat:@"「%@」的 %@，无法保存。删除该模拟器后可重新创建。",
                                  self.originalName, reason]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除模拟器" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [weakSelf deleteEditedArchive];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// 一键删除当前正在编辑的档案并返回列表。
- (void)deleteEditedArchive {
    if (!self.originalName.length) return;
    if (![[LWWQXArchiveManager sharedInstance] removeArchiveNamed:self.originalName]) {
        [MBProgressHUD lw_showMessageThenHide:@"删除失败，配置未能保存" toView:self.view];
        return;
    }
    [self.navigationController popViewControllerAnimated:YES];
}

- (UIDocumentPickerViewController *)documentPickerVC {
    if (_documentPickerVC == nil) {
        self.documentPickerVC = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData]];
        _documentPickerVC.delegate = self;
        _documentPickerVC.modalPresentationStyle = UIModalPresentationFormSheet;
    }
    return _documentPickerVC;
}

#pragma mark - UITableView
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(nonnull UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 5;
    if (section == 1) {
        if (self.archive.machine == LWWQXMachineTypeNC3000) return 4;
        if (self.archive.machine == LWWQXMachineTypeBK4980) return 3;  // 8.BIN / E.BIN / .gam(optional)
        return 2;
    }
    return 0;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return 44.0;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1 && self.archive.machine == LWWQXMachineTypeBK4980) {
        return @"带 .gam 时启动会直接进入游戏，不经过学习机系统菜单（功能区也会隐藏）；不带 .gam 则以完整学习机启动。";
    }
    return nil;
}

/// 文件行的右侧说明。编辑模式下文件不可更换，缺失时不再显示可点击的“选择”；
/// 可选文件缺失显示“未添加”，必填 ROM 缺失显示“缺失”。
- (NSString *)fileRowDetailTextForSelected:(BOOL)selected optional:(BOOL)optional {
    if (self.originalName.length) {
        if (selected) return @"已选择";
        return optional ? @"未添加" : @"缺失";
    }
    return selected ? @"已选择" : @"选择";
}

- (nonnull UITableViewCell *)tableView:(nonnull UITableView *)tableView cellForRowAtIndexPath:(nonnull NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:AddCellReuseIdentifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:AddCellReuseIdentifier];
    }
    // Accessory views are owned by this VC and reattached below; clear them
    // so a reused cell never shows another row's control.
    cell.accessoryView = nil;
    cell.textLabel.text = nil;
    cell.detailTextLabel.text = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"名字";
            cell.accessoryView = self.textField;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"机型";
            if (self.machineControl == nil) {
                self.machineControl = [[UISegmentedControl alloc] initWithItems:@[
                    LWWQXMachineDisplayName(LWWQXMachineTypeNC1020),
                    LWWQXMachineDisplayName(LWWQXMachineTypeNC3000),
                    LWWQXMachineDisplayName(LWWQXMachineTypeBK4980),
                ]];
                self.machineControl.accessibilityIdentifier = @"archive.add.machine";
                [self.machineControl addTarget:self action:@selector(machineChanged:) forControlEvents:UIControlEventValueChanged];
            }
            self.machineControl.selectedSegmentIndex = self.archive.machine;
            // 已有模拟器的机型绑定其 ROM 文件，编辑时不允许修改。
            self.machineControl.enabled = (self.originalName.length == 0);
            cell.accessoryView = self.machineControl;
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"真机显示";
            if (self.realMachineSwitch == nil) {
                self.realMachineSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
                self.realMachineSwitch.accessibilityIdentifier = @"archive.add.realMachine";
                [self.realMachineSwitch addTarget:self action:@selector(realMachineDisplayChanged:) forControlEvents:UIControlEventValueChanged];
            }
            self.realMachineSwitch.on = self.archive.realMachineDisplay;
            cell.accessoryView = self.realMachineSwitch;
        } else if (indexPath.row == 3) {
            cell.textLabel.text = @"默认加速";
            if (self.speedUpSwitch == nil) {
                self.speedUpSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
                self.speedUpSwitch.accessibilityIdentifier = @"archive.add.speedUp";
                [self.speedUpSwitch addTarget:self action:@selector(speedUpChanged:) forControlEvents:UIControlEventValueChanged];
            }
            self.speedUpSwitch.on = self.archive.speedUp;
            cell.accessoryView = self.speedUpSwitch;
        } else {
            cell.textLabel.text = @"静音";
            if (self.mutedSwitch == nil) {
                self.mutedSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
                self.mutedSwitch.accessibilityIdentifier = @"archive.add.muted";
                [self.mutedSwitch addTarget:self action:@selector(mutedChanged:) forControlEvents:UIControlEventValueChanged];
            }
            self.mutedSwitch.on = self.archive.muted;
            cell.accessoryView = self.mutedSwitch;
        }
    } else if (indexPath.section == 1) {
        if (self.originalName.length) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        if (indexPath.row == 0) {
            if (self.archive.machine == LWWQXMachineTypeBK4980) cell.textLabel.text = @"8.BIN 字体 ROM";
            else cell.textLabel.text = self.archive.machine == LWWQXMachineTypeNC3000 ? @"NOR 文件 (*.nor)" : @"bin 文件 (*.bin)";
            cell.detailTextLabel.text = [self fileRowDetailTextForSelected:self.addRom optional:NO];
        } else if (indexPath.row == 1) {
            if (self.archive.machine == LWWQXMachineTypeBK4980) cell.textLabel.text = @"E.BIN 系统 ROM";
            else cell.textLabel.text = self.archive.machine == LWWQXMachineTypeNC3000 ? @"NAND 文件 (*.nand)" : @"fls 文件 (*.fls)";
            cell.detailTextLabel.text = [self fileRowDetailTextForSelected:self.addSecond optional:NO];
        } else if (indexPath.row == 2) {
            if (self.archive.machine == LWWQXMachineTypeBK4980) {
                cell.textLabel.text = @"游戏资料 .gam（可选）";
                cell.detailTextLabel.text = [self fileRowDetailTextForSelected:self.addGam optional:YES];
            } else {
                cell.textLabel.text = @"nand0 文件（可选）";
                cell.detailTextLabel.text = [self fileRowDetailTextForSelected:self.addNand0 optional:YES];
            }
        } else if (indexPath.row == 3) {
            cell.textLabel.text = @"061 固件（可选，发音）";
            cell.detailTextLabel.text = [self fileRowDetailTextForSelected:self.addDsp optional:YES];
        }
    }
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"archive.add.row.%ld.%ld",
                                    (long)indexPath.section, (long)indexPath.row];
    return cell;
}

#pragma mark - UIScrollViewDelegate
// Dropping the keyboard as soon as the list starts scrolling keeps the whole
// table visible and avoids the keyboard covering rows while dragging.
- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    [self.view endEditing:YES];
}

#pragma mark - UITableViewDelegate
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            [self.textField becomeFirstResponder];
        } else if (indexPath.row == 2) {
            // Don't resign the text field here: dismissing the keyboard adds a
            // visible delay when toggling a switch while the name is being
            // typed.  The user may want to keep typing right after toggling.
            [self.realMachineSwitch setOn:!self.realMachineSwitch.isOn animated:YES];
            [self realMachineDisplayChanged:self.realMachineSwitch];
        } else if (indexPath.row == 3) {
            [self.speedUpSwitch setOn:!self.speedUpSwitch.isOn animated:YES];
            [self speedUpChanged:self.speedUpSwitch];
        } else if (indexPath.row == 4) {
            [self.mutedSwitch setOn:!self.mutedSwitch.isOn animated:YES];
            [self mutedChanged:self.mutedSwitch];
        }
    } else if (indexPath.section == 1) {
        // 编辑模式下固件与 .gam 均绑定在档案上，不允许更换。
        if (self.originalName.length) {
            [MBProgressHUD lw_showMessageThenHide:@"编辑模式不能更换文件" toView:self.view];
            return;
        }
        [self.textField resignFirstResponder];
        if (self.textField.text.length == 0) {
            [MBProgressHUD lw_showMessageThenHide:@"请先输入名字" toView:self.view];
            return;
        }
        self.selectedFileSlot = indexPath.row;
        NSString *poolSlot = [self poolSlotForFileRow:indexPath.row];
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"选择固件来源"
                                                                      message:nil
                                                               preferredStyle:UIAlertControllerStyleActionSheet];
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        if (poolSlot) {
            [sheet addAction:[UIAlertAction actionWithTitle:@"从 ROM 池选择" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                LWWQXPoolFilePickerViewController *picker =
                    [[LWWQXPoolFilePickerViewController alloc] initWithSlot:poolSlot
                                                                   machine:self.archive.machine
                                                                  delegate:self];
                [self.navigationController pushViewController:picker animated:YES];
            }]];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:@"从系统文件选择" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            [self presentViewController:self.documentPickerVC animated:YES completion:nil];
        }]];
        sheet.popoverPresentationController.sourceView = [tableView cellForRowAtIndexPath:indexPath];
        sheet.popoverPresentationController.sourceRect = [tableView cellForRowAtIndexPath:indexPath].bounds;
        [self presentViewController:sheet animated:YES completion:nil];
    }
}

/// Map a file-section row to a pool slot.  Returns nil for the NC1020 fls row,
/// which is writable flash and never lives in the pool.
- (nullable NSString *)poolSlotForFileRow:(NSInteger)row {
    if (self.archive.machine == LWWQXMachineTypeBK4980) {
        if (row == 0) return LWWQXRomSlotBK8;
        if (row == 1) return LWWQXRomSlotBKE;
        if (row == 2) return LWWQXRomSlotGAM;
        return nil;
    }
    if (self.archive.machine == LWWQXMachineTypeNC3000) {
        switch (row) {
            case 0: return LWWQXRomSlotROM;
            case 1: return LWWQXRomSlotNAND;
            case 2: return LWWQXRomSlotNAND0;
            case 3: return LWWQXRomSlotDSP;
        }
    } else {
        return row == 0 ? LWWQXRomSlotROM : nil;
    }
    return nil;
}

#pragma mark - LWWQXPoolFilePickerDelegate
- (void)poolFilePicker:(LWWQXPoolFilePickerViewController *)picker didPickPoolName:(NSString *)poolName {
    NSString *slot = [self poolSlotForFileRow:self.selectedFileSlot];
    if (!slot || !poolName.length) {
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    NSString *poolPath = [[LWFileTools documentDirectoryPath] stringByAppendingPathComponent:
        [[LWWQXRomPool poolDirectoryName] stringByAppendingPathComponent:poolName]];
    unsigned long long size = 0;
    BOOL sizeOK = LWFileSizeAtPath(poolPath, &size);
    NSString *invalidMessage = nil;
    if ([slot isEqualToString:LWWQXRomSlotBK8] || [slot isEqualToString:LWWQXRomSlotBKE]) {
        if (!sizeOK || size != 0x200000) invalidMessage = @"8.BIN / E.BIN 必须为 2 MiB（2097152 字节）";
    } else if ([slot isEqualToString:LWWQXRomSlotGAM]) {
        if (!sizeOK || size < 0x46 || size > 0x1e0000) {
            invalidMessage = @"游戏资料 .gam 大小无效（需 70 B～1920 KiB）";
        }
    }
    if (invalidMessage) {
        [MBProgressHUD lw_showMessageThenHide:invalidMessage toView:self.view];
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    [self.archive setPoolName:poolName forSlot:slot];
    if ([slot isEqualToString:LWWQXRomSlotGAM]) self.archive.gamName = poolName;
    [self markSlotSelected:self.selectedFileSlot];
    [self.tableview reloadData];
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)poolFilePickerDidRequestSystemFiles:(LWWQXPoolFilePickerViewController *)picker {
    // Pop back to this VC first; presenting on the next run loop avoids a
    // present-over-pop transition conflict.
    [self.navigationController popViewControllerAnimated:YES];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self presentViewController:self.documentPickerVC animated:YES completion:nil];
    });
}

- (void)markSlotSelected:(NSInteger)row {
    switch (row) {
        case 0: self.addRom = YES; break;
        case 1: self.addSecond = YES; break;
        case 2: if (self.archive.machine == LWWQXMachineTypeBK4980) self.addGam = YES; else self.addNand0 = YES; break;
        case 3: self.addDsp = YES; break;
    }
}

- (void)realMachineDisplayChanged:(UISwitch *)sender {
    self.archive.realMachineDisplay = sender.isOn;
}

- (void)speedUpChanged:(UISwitch *)sender {
    self.archive.speedUp = sender.isOn;
}

- (void)mutedChanged:(UISwitch *)sender {
    self.archive.muted = sender.isOn;
}

- (void)machineChanged:(UISegmentedControl *)sender {
    LWWQXMachineType oldMachine = self.archive.machine;
    if (!self.machineConfigs[@(oldMachine)]) {
        self.machineConfigs[@(oldMachine)] = [self.archive.toDictionary copy];
    }
    self.archive.machine = (LWWQXMachineType)sender.selectedSegmentIndex;

    NSDictionary *savedConfig = self.machineConfigs[@(self.archive.machine)];
    if (savedConfig) {
        // 编辑时切回原机型：恢复用户原本的文件名，避免指向不存在的文件。
        LWWQXArchive *restored = [[LWWQXArchive alloc] initWithDictionary:savedConfig];
        self.archive.romName = restored.romName;
        self.archive.romPoolRefs = [restored.romPoolRefs mutableCopy];
        self.archive.flsName = restored.flsName;
        self.archive.norFlashName = restored.norFlashName;
        self.archive.statesName = restored.statesName;
        self.archive.nandName = restored.nandName;
        self.archive.nand0Name = restored.nand0Name;
        self.archive.dspFirmwareName = restored.dspFirmwareName;
        self.archive.gamName = restored.gamName;
    } else if (self.archive.machine == LWWQXMachineTypeNC3000) {
        self.archive.romName = @"nc3000.nor";
        self.archive.romPoolRefs = [NSMutableDictionary dictionary];
        self.archive.nandName = @"nc3000.nand";
        self.archive.nand0Name = @"nc3000.nand0";
        self.archive.dspFirmwareName = @"061.dat";
        self.archive.statesName = @"archive_nc3000.sts";
        self.archive.gamName = nil;
    } else if (self.archive.machine == LWWQXMachineTypeBK4980) {
        self.archive.romPoolRefs = [NSMutableDictionary dictionary];
        self.archive.statesName = @"archive_4980.sts";
        self.archive.gamName = nil;  // don't inherit a game from another machine
    } else {
        self.archive.romName = @"obj_lu.bin";
        self.archive.romPoolRefs = [NSMutableDictionary dictionary];
        self.archive.flsName = @"obj_nc1020.fls";
        self.archive.norFlashName = @"archive_nc1020.fls";
        self.archive.statesName = @"archive_nc1020.sts";
        self.archive.gamName = nil;
    }
    [self syncFileSelectionFlags];
    [self.tableview reloadData];
}

#pragma mark - UIDocumentPickerDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *sourceURL = urls.firstObject;
    BOOL authorized = [sourceURL startAccessingSecurityScopedResource];
    if (!authorized) {
        [MBProgressHUD lw_showMessageThenHide:@"授权失败" toView:self.view];
        return;
    }

    [MBProgressHUD lw_showLoading:@"正在导入文件" toView:self.view];
    NSError *coordinationError = nil;
    __block BOOL imported = NO;
    __block NSString *failureMessage = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] init];
    [coordinator coordinateReadingItemAtURL:sourceURL options:0 error:&coordinationError byAccessor:^(NSURL *newURL) {
        NSError *readError = nil;
        NSData *fileData = [NSData dataWithContentsOfURL:newURL options:NSDataReadingMappedIfSafe error:&readError];
        if (!fileData || readError) {
            NSLog(@"lw0717: ROM import read failed: %@", readError);
            return;
        }

        NSString *basePath = [LWFileTools documentDirectoryPath];
        BOOL ok = NO;
        BOOL isNC3000 = self.archive.machine == LWWQXMachineTypeNC3000;
        BOOL isBK4980 = self.archive.machine == LWWQXMachineTypeBK4980;

        // BBK4980 font/system ROMs must be exactly 2 MiB. A wrong file would
        // otherwise be imported and the core would read garbage past EOF.
        if (isBK4980 && (self.selectedFileSlot == 0 || self.selectedFileSlot == 1)) {
            const NSUInteger expected = 0x200000;
            if (fileData.length != expected) {
                NSLog(@"lw0717: BK4980 ROM size mismatch slot=%zd got=%lu expected=%lu",
                      (long)self.selectedFileSlot, (unsigned long)fileData.length,
                      (unsigned long)expected);
                failureMessage = @"8.BIN / E.BIN 必须为 2 MiB（2097152 字节）";
                return;
            }
        }
        // .gam is optional, but a file the core will reject at launch should
        // not be imported silently (LoadGameFromFile needs 0x46..0x1e0000).
        if (isBK4980 && self.selectedFileSlot == 2 &&
            (fileData.length < 0x46 || fileData.length > 0x1e0000)) {
            NSLog(@"lw0717: BK4980 .gam size mismatch got=%lu", (unsigned long)fileData.length);
            failureMessage = @"游戏资料 .gam 大小无效（需 70 B～1920 KiB）";
            return;
        }

        // Firmware that is immutable during emulation is registered by content
        // hash in the global pool so identical dumps share one file.  NC1020
        // pools only the ROM; NC3000 pools all four firmware dumps (NOR boot,
        // NAND body, nand0 synth area, 061 DSP).  NC1020's fls/NOR-RAM and all
        // state files stay private to the archive.
        NSString *poolSlot = nil;
        NSString *poolLogicalName = nil;
        if (isBK4980) {
            if (self.selectedFileSlot == 0) { poolSlot = LWWQXRomSlotBK8; poolLogicalName = @"8.BIN"; }
            else if (self.selectedFileSlot == 1) { poolSlot = LWWQXRomSlotBKE; poolLogicalName = @"E.BIN"; }
            else if (self.selectedFileSlot == 2) { poolSlot = LWWQXRomSlotGAM; poolLogicalName = sourceURL.lastPathComponent; }
        } else if (self.selectedFileSlot == 0) {
            poolSlot = LWWQXRomSlotROM;
            poolLogicalName = self.archive.romName;
        } else if (isNC3000 && self.selectedFileSlot == 1) {
            poolSlot = LWWQXRomSlotNAND;
            poolLogicalName = self.archive.nandName;
        } else if (isNC3000 && self.selectedFileSlot == 2) {
            poolSlot = LWWQXRomSlotNAND0;
            poolLogicalName = self.archive.nand0Name;
        } else if (isNC3000 && self.selectedFileSlot == 3) {
            poolSlot = LWWQXRomSlotDSP;
            poolLogicalName = self.archive.dspFirmwareName;
        }

        if (poolSlot) {
            NSError *poolError = nil;
            NSString *poolName = [LWWQXRomPool registerRomData:fileData
                                                   originalName:poolLogicalName
                                                          slot:poolSlot
                                                      outCopied:NULL
                                                          error:&poolError];
            if (poolName) {
                [self.archive setPoolName:poolName forSlot:poolSlot];
                if ([poolSlot isEqualToString:LWWQXRomSlotGAM]) self.archive.gamName = poolName;
                ok = YES;
            } else {
                NSLog(@"lw0717: firmware import to pool failed (%@): %@", poolSlot, poolError);
            }
        } else {
            // NC1020 fls slot: writable NOR backup, stays in the private dir.
            NSString *filePath = nil;
            if (self.selectedFileSlot == 1) {
                filePath = [basePath stringByAppendingPathComponent:self.archive.flsPath];
            }
            ok = filePath.length > 0 && [fileData writeToFile:filePath atomically:YES];
        }
        // NC1020 shares the imported fls with the writable NOR slot.  A
        // failure here must not be reported as a successful import.
        if (ok && self.selectedFileSlot == 1 && self.archive.machine == LWWQXMachineTypeNC1020) {
            NSString *norFlashPath = [basePath stringByAppendingPathComponent:self.archive.norFlashPath];
            ok = [fileData writeToFile:norFlashPath atomically:YES];
            if (!ok) NSLog(@"lw0717: ROM import NOR copy failed: %@", norFlashPath);
        }
        if (!ok) return;

        if (self.selectedFileSlot == 0) self.addRom = YES;
        else if (self.selectedFileSlot == 1) self.addSecond = YES;
        else if (self.selectedFileSlot == 2) {
            if (self.archive.machine == LWWQXMachineTypeBK4980) self.addGam = YES; else self.addNand0 = YES;
        }
        else if (self.selectedFileSlot == 3) self.addDsp = YES;
        [self.tableview reloadData];
        imported = YES;
    }];
    [sourceURL stopAccessingSecurityScopedResource];

    if (coordinationError) NSLog(@"lw0717: ROM import coordination failed: %@", coordinationError);
    NSString *message = imported ? @"导入文件成功" : (failureMessage ?: @"获取文件失败");
    if (imported && urls.count > 1) {
        message = [message stringByAppendingString:@"（一次仅支持一个文件）"];
    }
    // Reuses the loading HUD and always hides it, including on early failures.
    [MBProgressHUD lw_showMessageThenHide:message toView:self.view];
    [self dismissViewControllerAnimated:YES completion:NULL];
}

@end
