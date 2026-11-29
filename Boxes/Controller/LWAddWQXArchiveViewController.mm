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

#define AddCellReuseIdentifier @"AddCellReuseIdentifier"

@interface LWAddWQXArchiveViewController () <UITableViewDelegate, UITableViewDataSource, UIDocumentPickerDelegate>

@property (nonatomic, strong) UIDocumentPickerViewController *documentPickerVC;
@property (nonatomic, strong) UITableView *tableview;
@property (nonatomic, strong) UITextField *textField;
@property (nonatomic, strong) LWWQXArchive *archive;

@property (nonatomic, assign) BOOL addRom;
@property (nonatomic, assign) BOOL addSecond;
@property (nonatomic, assign) BOOL addNand0;
@property (nonatomic, assign) BOOL addDsp;
@property (nonatomic, assign) NSInteger selectedFileSlot;
@property (nonatomic, strong) UISegmentedControl *machineControl;

@end

@implementation LWAddWQXArchiveViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"添加 Rom";
    self.view.backgroundColor = [UIColor whiteColor];
    self.navigationController.navigationBar.tintColor = [UIColor blackColor];
    self.archive = [[LWWQXArchive alloc] init];
    self.archive.directory = [NSUUID UUID].UUIDString;
    self.selectedFileSlot = 0;
    BOOL isDirectory = NO;
    NSString *documentPath = [LWFileTools documentDirectoryPath];
    NSString *directoryPath = [documentPath stringByAppendingPathComponent:self.archive.directory];
    if (![LWFileTools fileExistsAtPath:directoryPath isDirectory:&isDirectory]) {
        [LWFileTools createDirectoryAtPath:directoryPath error:nil];
    }
    [self setupUI];
}

- (void)setupUI {
    self.tableview = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableview.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableview.delegate = self;
    self.tableview.dataSource = self;
    [self.view addSubview:self.tableview];
    [self.tableview lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.left.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];

    UIBarButtonItem *finishItem = [[UIBarButtonItem alloc] initWithTitle:@"完成" style:UIBarButtonItemStyleDone target:self action:@selector(finishItemOnClick:)];
    finishItem.tintColor = [UIColor blackColor];
    self.navigationItem.rightBarButtonItem = finishItem;

    UIBarButtonItem *cancelItem = [[UIBarButtonItem alloc] initWithTitle:@"取消" style:UIBarButtonItemStyleDone target:self action:@selector(cancelItemOnClick:)];
    cancelItem.tintColor = [UIColor blackColor];
    self.navigationItem.leftBarButtonItem = cancelItem;
}

- (void)finishItemOnClick:(UIBarButtonItem *)item {
    if (self.textField.text.length == 0) {
        [MBProgressHUD lw_showMessageThenHide:@"请先输入名字" toView:self.view];
        return;
    }
    self.archive.name = self.textField.text;
    BOOL isDirectory = NO;
    NSString *documentPath = [LWFileTools documentDirectoryPath];
    NSString *romPath = [documentPath stringByAppendingPathComponent:self.archive.romPath];
    if (![LWFileTools fileExistsAtPath:romPath isDirectory:&isDirectory]) {
        [MBProgressHUD lw_showMessageThenHide:self.archive.machine == 1 ? @"请先选择 NOR 文件" : @"请先选择 Rom 文件" toView:self.view];
        return;
    }
    NSString *secondPath = self.archive.machine == 1
        ? [documentPath stringByAppendingPathComponent:self.archive.nandPath]
        : [documentPath stringByAppendingPathComponent:self.archive.flsPath];
    if (![LWFileTools fileExistsAtPath:secondPath isDirectory:&isDirectory]) {
        [MBProgressHUD lw_showMessageThenHide:self.archive.machine == 1 ? @"请先选择 NAND 文件" : @"请先选择 fls 文件" toView:self.view];
        return;
    }
    [[LWWQXArchiveManager sharedInstance] addArchive:self.archive];
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)cancelItemOnClick:(UIBarButtonItem *)item {
    NSString *documentPath = [LWFileTools documentDirectoryPath];
    NSString *directoryPath = [documentPath stringByAppendingPathComponent:self.archive.directory];
    [LWFileTools removeItemAtPath:directoryPath error:nil];
    [self.navigationController popViewControllerAnimated:YES];
}

#pragma mark - Private
- (UIDocumentPickerViewController *)documentPickerVC {
    if (_documentPickerVC == nil) {
        self.documentPickerVC = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.data"]
                                                                                       inMode:UIDocumentPickerModeOpen];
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
    if (section == 0) return 2;
    if (section == 1) return self.archive.machine == 1 ? 4 : 2;
    return 0;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return 44.0;
}

- (nonnull UITableViewCell *)tableView:(nonnull UITableView *)tableView cellForRowAtIndexPath:(nonnull NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:AddCellReuseIdentifier];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"名字";
            if (self.textField == nil) {
                self.textField = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 300, 44)];
                self.textField.placeholder = @"请输入名字";
                self.textField.textAlignment = NSTextAlignmentRight;
            }
            cell.accessoryView = self.textField;
        } else {
            cell.textLabel.text = @"机型";
            if (self.machineControl == nil) {
                self.machineControl = [[UISegmentedControl alloc] initWithItems:@[@"NC1020", @"NC3000"]];
                [self.machineControl addTarget:self action:@selector(machineChanged:) forControlEvents:UIControlEventValueChanged];
            }
            self.machineControl.selectedSegmentIndex = self.archive.machine;
            cell.accessoryView = self.machineControl;
        }
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            cell.textLabel.text = self.archive.machine == 1 ? @"NOR 文件 (*.nor)" : @"bin 文件 (*.bin)";
            cell.detailTextLabel.text = self.addRom ? @"已选择" : @"选择";
        } else if (indexPath.row == 1) {
            cell.textLabel.text = self.archive.machine == 1 ? @"NAND 文件 (*.nand)" : @"fls 文件 (*.fls)";
            cell.detailTextLabel.text = self.addSecond ? @"已选择" : @"选择";
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"nand0 文件（可选）";
            cell.detailTextLabel.text = self.addNand0 ? @"已选择" : @"选择";
        } else if (indexPath.row == 3) {
            cell.textLabel.text = @"061 固件（可选，发音）";
            cell.detailTextLabel.text = self.addDsp ? @"已选择" : @"选择";
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) [self.textField becomeFirstResponder];
    } else if (indexPath.section == 1) {
        [self.textField resignFirstResponder];
        if (self.textField.text.length > 0) {
            self.selectedFileSlot = indexPath.row;
            [self presentViewController:self.documentPickerVC animated:YES completion:nil];
        } else {
            [MBProgressHUD lw_showMessageThenHide:@"请先输入名字" toView:self.view];
        }
    }
}

- (void)machineChanged:(UISegmentedControl *)sender {
    self.archive.machine = sender.selectedSegmentIndex;
    self.addRom = NO;
    self.addSecond = NO;
    self.addNand0 = NO;
    self.addDsp = NO;
    if (self.archive.machine == 1) {
        self.archive.romName = @"nc3000.nor";
        self.archive.nandName = @"nc3000.nand";
        self.archive.nand0Name = @"nc3000.nand0";
        self.archive.dspFirmwareName = @"061.dat";
        self.archive.statesName = @"archive_nc3000.sts";
    } else {
        self.archive.romName = @"obj_lu.bin";
        self.archive.flsName = @"obj_nc1020.fls";
        self.archive.norFlashName = @"archive_nc1020.fls";
        self.archive.statesName = @"archive_nc1020.sts";
    }
    [self.tableview reloadData];
}

#pragma mark - UIDocumentPickerDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    BOOL authorized = [urls.firstObject startAccessingSecurityScopedResource];
    if (!authorized) {
        [MBProgressHUD lw_showMessageThenHide:@"授权失败" toView:self.view];
        return;
    }
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] init];
    NSError *error = nil;
    [MBProgressHUD lw_showLoading:@"正在导入文件" toView:self.view];
    [coordinator coordinateReadingItemAtURL:urls.firstObject options:0 error:&error byAccessor:^(NSURL *newURL) {
        NSError *readError = nil;
        NSData *fileData = [NSData dataWithContentsOfURL:newURL options:NSDataReadingMappedIfSafe error:&readError];
        if (readError) {
            [MBProgressHUD lw_showMessageThenHide:@"获取文件失败" toView:self.view];
        } else {
            NSString *basePath = [LWFileTools documentDirectoryPath];
            NSString *filePath = nil;
            switch (self.selectedFileSlot) {
                case 0: filePath = [basePath stringByAppendingPathComponent:self.archive.romPath]; break;
                case 1: filePath = self.archive.machine == 1
                    ? [basePath stringByAppendingPathComponent:self.archive.nandPath]
                    : [basePath stringByAppendingPathComponent:self.archive.flsPath]; break;
                case 2: filePath = [basePath stringByAppendingPathComponent:self.archive.nand0Path]; break;
                case 3: filePath = [basePath stringByAppendingPathComponent:self.archive.dspFirmwarePath]; break;
            }
            BOOL ok = filePath.length > 0 && [fileData writeToFile:filePath atomically:YES];
            if (self.selectedFileSlot == 1 && self.archive.machine == 0) {
                NSString *norFlashPath = [basePath stringByAppendingPathComponent:self.archive.norFlashPath];
                [fileData writeToFile:norFlashPath atomically:YES];
            }
            if (ok) {
                if (self.selectedFileSlot == 0) self.addRom = YES;
                else if (self.selectedFileSlot == 1) self.addSecond = YES;
                else if (self.selectedFileSlot == 2) self.addNand0 = YES;
                else if (self.selectedFileSlot == 3) self.addDsp = YES;
                [self.tableview reloadData];
                [MBProgressHUD lw_showMessageThenHide:@"导入文件成功" toView:self.view];
            } else {
                [MBProgressHUD lw_showMessageThenHide:@"获取文件失败" toView:self.view];
            }
        }
        [self dismissViewControllerAnimated:YES completion:NULL];
    }];
    [urls.firstObject stopAccessingSecurityScopedResource];
}

@end
