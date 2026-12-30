//
//  LWWQXRootViewController.m
//  nc1020
//
//  Created by eric on 15/8/20.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXMachineBackend.h"
#import "LWWQXRootViewController.h"
#import "LWWQXScreenView.h"
#import "LWWQXDefaultScreenView.h"
#import "LWWQXGMUDScreenView.h"
#import "LWKeyItem.h"
#import "LWAudioOutput.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWWQXStateSlotsViewController.h"
#import "LWFileTools.h"
#import "MBProgressHUD+LW.h"
#import "UIColor+LW.h"
#import "LWAutolayout.h"
#import "LWEmulationRunner.h"
#import "LWHardwareInputController.h"
#import "LWDiagnosticExporter.h"
#import "LWDiagnosticLog.h"

// SceneDelegate posts these on scene active/resign transitions (declared in
// LWEmulationRunner.h).  Deliberately app-scoped: the emulator lives in the
// visible simulator page.

@interface LWWQXRootViewController () <LWKeyboardViewDelegate, LWHardwareInputControllerDelegate>
{
    // YES only when the user explicitly powered off / popped away; in that case
    // viewWillAppear must NOT restart the emulator.
    BOOL _stoppedForPowerOff;
    // Guards against a shutdown notification and a power/back path both
    // popping this page (which could pop the archive list underneath).
    BOOL _didPopForShutdown;
    // Last style applied to screenView.  Bounds are correct only after layout,
    // so the initial style from viewDidLoad may need correcting later.
    LWScreenStyle _appliedScreenStyle;
    // Diagnostic alert is shown at most once per emulator session.
    BOOL _diagnosticAlertPresented;
}

@property (nonatomic, strong, nullable) NSTimer *diagnosticCheckTimer;

@property (nonatomic, strong) LWWQXArchive *archive;
@property (nonatomic, copy, nullable) NSString *startupWarningMessage;

@property (nonatomic, strong) UIView *safeView;

@property (nonatomic, strong) LWWQXScreenView *screenView;

@property (nonatomic, assign) BOOL defaultScreenView;

@property (nonatomic, strong) LWAudioOutput *audioOutput;

@property (nonatomic, strong) LWWQXMachineBackend *backend;
@property (nonatomic, strong) LWEmulationRunner *emulationRunner;
@property (nonatomic, strong) LWHardwareInputController *hardwareInput;

@end

@implementation LWWQXRootViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        self.archive = archive;
    }
    return self;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

#pragma mark - Hardware keyboard / gamepad
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if ([self.hardwareInput handlePressesBegan:presses]) return;
    [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if ([self.hardwareInput handlePressesEnded:presses]) return;
    [super pressesEnded:presses withEvent:event];
}

- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyDown:(NSInteger)keyCode {
    // The delegate implementation only reads keyCode; nil view is intentional.
    [self keyboardView:nil didKeydown:keyCode];
}

- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyUp:(NSInteger)keyCode {
    [self keyboardView:nil didKeyup:keyCode];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Nav-bar visibility is handled in viewWillAppear so it can ride the push
    // transition; setting it here (before the transition starts) makes it snap.
    self.view.backgroundColor = [UIColor colorWithRGB:0x222222];
    self.safeView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.safeView];
    // Inset the emulator surface from the safe area on all four sides.  Keys
    // sitting flush against the screen edge can miss touches (system edge
    // gestures / bezel), so keep the whole interactive area 20pt inward.
    [self.safeView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.top.left.bottom.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view)
            .insets(UIEdgeInsetsMake(20.0, 20.0, 20.0, 20.0));
    }];

    self.defaultScreenView = YES;
    _appliedScreenStyle = [self getScreenStyle];
    self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:_appliedScreenStyle machine:self.archive.machine hidesFunctionArea:[self shouldHideFunctionArea] delegate:self];
    self.screenView.accessibilityIdentifier = @"emulator.screen";

    // The C++ emulator core is a process-global singleton shared by every
    // simulator page.  A page left on the nav stack may still have a runner
    // driving it; stop all runners before resetting/reloading the core so no
    // stale thread races with Initialize() (which can trip the illegal-opcode
    // tables while they are being rebuilt).
    [LWEmulationRunner stopAllActiveRunners];

    // Select the machine backend once; all core calls below go through it.
    // The core must NOT be re-initialized on resume — its state lives in
    // process-global C++ objects owned by this backend.
    self.backend = [LWWQXMachineBackend machineWithArchive:self.archive];
    [self.backend initializeCore];
    // A configured .gam may be corrupt or unloadable; only hide the system
    // function keys when the core actually loaded it.
    self.screenView.hidesFunctionArea = [self shouldHideFunctionArea];
    if (!self.backend.coreInitialized) {
        LWDiagLog(@"STARTUP_FAILED", @"machine=%ld archive=%@ reason=coreNotInitialized",
                  (long)self.archive.machine, self.archive.name ?: @"(none)");
        // Present an actionable alert (with export) in viewDidAppear instead
        // of a transient HUD that disappears without a recovery path.
        self.startupWarningMessage = nil;
    } else if (self.archive.machine == LWWQXMachineTypeBK4980 &&
               [self.archive hasGamFile] && !self.backend.hasActiveGam) {
        self.startupWarningMessage = @"游戏资料 .gam 加载失败，已按学习机启动";
    }

    __weak typeof(self) weakSelf = self;
    self.emulationRunner = [[LWEmulationRunner alloc] initWithBackend:self.backend redrawBlock:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [[strongSelf.screenView lcdView] setNeedsDisplay];
    }];

    [self startEmulation];

    // iPad 外接键盘 / 手柄：复用屏幕键盘的同一套 keyCode 回调。
    self.hardwareInput = [[LWHardwareInputController alloc] initWithMachine:self.archive.machine];
    self.hardwareInput.delegate = self;
    [self.hardwareInput start];

    // Resume/suspend when the scene enters foreground/background.  Without
    // this, viewDidDisappear stops everything and reappearing left a black
    // screen that never ran again.
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleEmulatorResume:)
                                                 name:LWEmulatorResumeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleEmulatorSuspend:)
                                                 name:LWEmulatorSuspendNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleBackendShutdown:)
                                                 name:LWWQXBackendDidRequestShutdownNotification
                                               object:nil];
}

- (void)handleBackendShutdown:(NSNotification *)notification {
    if (notification.object != self.backend) return;
    [self stopDiagnosticTimer];
    _stoppedForPowerOff = YES;
    [self stopEmulationWithSaveState:NO];
    self.screenView = nil;
    [self popEmulatorPageIfNeeded];
}

/// Pop this simulator page at most once.  A shutdown notification is delivered
/// asynchronously, so a simultaneous power key / back swipe may already have
/// popped the page; popping again would remove the archive list underneath.
- (void)popEmulatorPageIfNeeded {
    if (_didPopForShutdown) return;
    _didPopForShutdown = YES;
    __weak typeof(self) weakSelf = self;
    void (^popBlock)(void) = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.navigationController.topViewController == strongSelf &&
            !strongSelf.isMovingFromParentViewController) {
            [strongSelf.navigationController popViewControllerAnimated:YES];
        }
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:NO completion:popBlock];
    } else {
        popBlock();
    }
}

#pragma mark - Emulation lifecycle (idempotent, main-thread only)

- (void)startEmulation {
    if (self.emulationRunner.running) return;
    _stoppedForPowerOff = NO;
    _didPopForShutdown = NO;

    // Rebuild the screen if it was torn down by a previous disappear.
    if (!self.screenView) {
        BOOL useDefault = self.defaultScreenView;
        self.screenView = useDefault
            ? [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] machine:self.archive.machine hidesFunctionArea:[self shouldHideFunctionArea] delegate:self]
            : [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] machine:self.archive.machine delegate:self];
    }
    [[self.screenView lcdView] setBackend:self.backend];
    [[self.screenView lcdView] setNeedsDisplay];
    [self applyCustomKeyStateTitles];

    if (self.backend.hasAudio && !self.audioOutput) {
        self.audioOutput = [[LWAudioOutput alloc] initWithBackend:self.backend muted:self.archive.muted];
        [self.audioOutput start];
    }

    [self.emulationRunner start];
}

- (void)stopEmulationWithSaveState:(BOOL)saveState {
    if (!self.emulationRunner.running) return;
    [self.emulationRunner stop];

    [self.audioOutput stop];
    self.audioOutput = nil;

    // Persist progress to the AUTO file when suspended/covered, so it never
    // overwrites the manual Save/Load snapshot.  Explicit power off must NOT
    // save: the firmware has already blanked the LCD for shutdown.
    if (saveState) {
        NSError *error = nil;
        if (![self.backend saveStateAutoWithError:&error]) {
            [MBProgressHUD lw_showMessageThenHide:([error.localizedDescription length]
                                                   ? error.localizedDescription
                                                   : @"自动存档失败")
                                           toView:self.safeView];
        }
    }
}

- (void)stopEmulation {
    [self stopEmulationWithSaveState:YES];
}

- (void)handleEmulatorSuspend:(NSNotification *)notification {
    // stopEmulation persists the state; don't save twice.
    if (self.emulationRunner.running) {
        [self stopEmulation];
    }
}

- (void)handleEmulatorResume:(NSNotification *)notification {
    if (!_stoppedForPowerOff && self.view.window) {
        [self startEmulation];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Hide the bar in step with the push animation so it doesn't snap away
    // before the transition starts.  On a plain appearance (no coordinator)
    // apply it immediately.  The archive list reverses this on pop.
    UINavigationController *nav = self.navigationController;
    id<UIViewControllerTransitionCoordinator> coordinator = self.transitionCoordinator;
    if (coordinator) {
        [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
            [nav setNavigationBarHidden:YES animated:NO];
        } completion:nil];
    } else {
        [nav setNavigationBarHidden:YES animated:NO];
    }
    // Resume only if we were suspended by covering/leaving — never after the
    // user explicitly powered off (that path already popped this VC).
    if (!_stoppedForPowerOff) {
        [self startEmulation];
        [[self.screenView lcdView] setNeedsDisplay];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    if (self.startupWarningMessage.length) {
        NSString *message = self.startupWarningMessage;
        self.startupWarningMessage = nil;
        [MBProgressHUD lw_showMessageThenHide:message toView:self.safeView];
    }
    if (!self.backend.coreInitialized) {
        [self presentCoreInitFailureAlert];
    } else {
        [self startDiagnosticTimer];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // The app launches in landscape, but viewDidLoad can run before the
    // window has a final bounds/orientation.  Correct the screen style once
    // real bounds are available, otherwise the landscape window gets the
    // portrait layout (full-width LCD + collapsed keyboard).
    LWScreenStyle style = [self getScreenStyle];
    if (self.screenView && style != _appliedScreenStyle) {
        _appliedScreenStyle = style;
        [self.screenView setStyle:style];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self stopDiagnosticTimer];
    // Stop on disappearance, but keep the screenView so reappearing can reuse
    // it and so the emulator state stays visible during a cover transition.
    [self stopEmulation];
}

- (void)dealloc {
    [self stopDiagnosticTimer];
    [self.hardwareInput stop];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];

    // Use the incoming size, not the current bounds/orientation, which still
    // describe the old layout during the transition.  iPad stays portrait.
    LWScreenStyle style = [self screenStyleForLandscape:(size.width > size.height)];
    _appliedScreenStyle = style;

    // 旋转动画过程中同步更新UI
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self.screenView setStyle:style];
        [self.view layoutIfNeeded];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        // 旋转完成后收尾逻辑
    }];
}

- (void)setScreenView:(LWWQXScreenView *)screenView {
    if (_screenView) {
        [_screenView removeFromSuperview];
    }
    _screenView = screenView;
    if (_screenView) {
        [[_screenView lcdView] setBackend:self.backend];
        // New view: paint the current LCD once instead of waiting for a
        // change in the emulation loop.
        [[_screenView lcdView] setNeedsDisplay];
        [self.safeView addSubview:_screenView];
        [_screenView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.bottom.left.right.equalTo(self.safeView);
        }];
    }
}

- (void)switchScreenLayout {
    self.defaultScreenView = !self.defaultScreenView;
    LWScreenStyle style = [self getScreenStyle];
    _appliedScreenStyle = style;
    if (self.defaultScreenView) {
        self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:style machine:self.archive.machine hidesFunctionArea:[self shouldHideFunctionArea] delegate:self];
    } else {
        self.screenView = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero style:style machine:self.archive.machine delegate:self];
    }
    [self applyCustomKeyStateTitles];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

#pragma mark - Private
/// True only when the running core actually loaded a .gam (BBK4980). Before
/// initializeCore runs, fall back to whether the archive has a .gam file.
- (BOOL)shouldHideFunctionArea {
    return self.backend ? self.backend.hasActiveGam : [self.archive hasGamFile];
}

/// iPad always uses the portrait layout regardless of how the window is sized
/// (Split View, stage manager, etc.).  Only iPhone follows the orientation.
- (LWScreenStyle)screenStyleForLandscape:(BOOL)landscape {
    if ([UIDevice currentDevice].userInterfaceIdiom != UIUserInterfaceIdiomPhone) {
        return LWScreenStylePortrait;
    }
    return landscape ? LWScreenStyleLandscape : LWScreenStylePortrait;
}

- (LWScreenStyle)getScreenStyle {
    // Prefer the actual view aspect ratio.  `windowScene.interfaceOrientation`
    // can still be portrait/unknown at launch even though the only supported
    // orientation is landscape, which used to select the portrait layout.
    CGSize size = self.view.bounds.size;
    if (size.width > 0.0 && size.height > 0.0) {
        return [self screenStyleForLandscape:(size.width > size.height)];
    }
    UIInterfaceOrientation orientation = self.view.window.windowScene.interfaceOrientation;
    BOOL landscape = (orientation == UIInterfaceOrientationLandscapeLeft ||
                      orientation == UIInterfaceOrientationLandscapeRight);
    return [self screenStyleForLandscape:landscape];
}

- (void)orientChange:(NSNotification *)notification {
    [self.screenView setStyle:[self getScreenStyle]];
}

#pragma mark - Custom key state feedback

- (void)setButtonTitle:(NSString *)title forCustomKey:(NSInteger)keyCode {
    UIView *view = [self.screenView viewWithTag:keyCode];
    if ([view isKindOfClass:[UIButton class]]) {
        [(UIButton *)view setTitle:title forState:UIControlStateNormal];
    }
}

- (void)applyCustomKeyStateTitles {
    [self setButtonTitle:(self.archive.muted ? @"取消静音" : @"静音")
            forCustomKey:kWQXCustomKeyCodeMute];
    [self setButtonTitle:(self.archive.speedUp ? @"加速中" : @"加速")
            forCustomKey:kWQXCustomKeyCodeSeppdup];
}

/// Persist a per-archive toggle.  Returns NO and leaves both the model and the
/// runtime unchanged if the config file could not be written.
- (BOOL)setSpeedUpAndPersist:(BOOL)speedUp {
    BOOL previous = self.archive.speedUp;
    self.archive.speedUp = speedUp;
    if (![[LWWQXArchiveManager sharedInstance] save]) {
        self.archive.speedUp = previous;
        [MBProgressHUD lw_showMessageThenHide:@"设置保存失败" toView:self.safeView];
        return NO;
    }
    [self.backend setSpeedUp:speedUp];
    return YES;
}

- (BOOL)setMutedAndPersist:(BOOL)muted {
    BOOL previous = self.archive.muted;
    self.archive.muted = muted;
    if (![[LWWQXArchiveManager sharedInstance] save]) {
        self.archive.muted = previous;
        [MBProgressHUD lw_showMessageThenHide:@"设置保存失败" toView:self.safeView];
        return NO;
    }
    [self.audioOutput setMuted:muted];
    return YES;
}

#pragma mark - LWKeyboardViewDelegate

/// Both 存档 and 读档 open the shared multi-slot snapshot manager.
- (void)showStateSlots {
    // Do not manually stop emulation here: start/stop are paired with
    // viewDidDisappear/viewWillAppear, and stopping on iPad (where a page sheet
    // triggers neither) would leave the runner stopped after dismissing.
    LWWQXStateSlotsViewController *slotsVC =
        [[LWWQXStateSlotsViewController alloc] initWithArchive:self.archive backend:self.backend];
    __weak typeof(self) weakSelf = self;
    slotsVC.onResetMachine = ^{
        [weakSelf dismissViewControllerAnimated:YES completion:^{
            [weakSelf confirmResetMachine];
        }];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:slotsVC];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)confirmResetMachine {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"重新开始？"
                                                                   message:@"会清除手动存档、上次进度以及机器内的下载内容，无法撤销。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"重新开始" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self resetCurrentMachine];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)resetCurrentMachine {
    [self stopEmulation];
    _diagnosticAlertPresented = NO;

    NSString *base = [LWFileTools documentDirectoryPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *relativePaths = [NSMutableArray array];
    [relativePaths addObjectsFromArray:[self.archive allSnapshotRelativePaths]];
    [relativePaths addObject:self.archive.bk4980FlashPath];
    for (NSString *relative in relativePaths) {
        if (!relative.length) continue;
        [fm removeItemAtPath:[base stringByAppendingPathComponent:relative] error:nil];
    }
    // NC1020's writable NOR backup is seeded from the imported FLS dump.
    // BBK4980 has no writable FLS/NOR slot.
    if (self.archive.machine == LWWQXMachineTypeNC1020) {
        NSString *norBackup = [base stringByAppendingPathComponent:self.archive.norFlashPath];
        [fm removeItemAtPath:norBackup error:nil];
        NSString *masterFls = [base stringByAppendingPathComponent:self.archive.flsPath];
        if ([fm fileExistsAtPath:masterFls]) {
            [fm copyItemAtPath:masterFls toPath:norBackup error:nil];
        }
    }

    [self.backend initializeCore];
    self.screenView.hidesFunctionArea = [self shouldHideFunctionArea];
    [self startEmulation];
    [self startDiagnosticTimer];
    [MBProgressHUD lw_showMessageThenHide:@"已重新开始" toView:self.safeView];
}

#pragma mark - Diagnostic alerts (all three machines)

- (void)startDiagnosticTimer {
    if (self.diagnosticCheckTimer.valid) return;
    __weak typeof(self) weakSelf = self;
    self.diagnosticCheckTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                                 repeats:YES
                                                                   block:^(NSTimer * _Nonnull timer) {
        [weakSelf checkBlankScreenDiagnostic];
    }];
}

- (void)stopDiagnosticTimer {
    [self.diagnosticCheckTimer invalidate];
    self.diagnosticCheckTimer = nil;
}

- (NSString *)diagnosticSummaryFromSnapshot:(NSDictionary *)snapshot {
    NSMutableArray *parts = [NSMutableArray array];
    NSString *machine = snapshot[@"machine"];
    if (machine.length) [parts addObject:[NSString stringWithFormat:@"机型：%@", machine]];
    for (NSDictionary *entry in snapshot[@"firmware"] ?: @[]) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        NSString *fp = entry[@"fingerprint"];
        if ([fp isKindOfClass:[NSString class]] && fp.length >= 12) {
            fp = [fp substringFromIndex:fp.length - 12];
        }
        [parts addObject:[NSString stringWithFormat:@"%@=%@", entry[@"slot"] ?: @"?", fp.length ? fp : @"缺失"]];
    }
    NSDictionary *resume = snapshot[@"resume"];
    if ([resume isKindOfClass:[NSDictionary class]] && resume.count) {
        [parts addObject:[resume[@"loaded"] boolValue]
            ? [NSString stringWithFormat:@"恢复存档：%@", resume[@"slot"] ?: @""]
            : @"存档校验未通过"];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (void)checkBlankScreenDiagnostic {
    if (_diagnosticAlertPresented || _stoppedForPowerOff ||
        !self.view.window || self.presentedViewController ||
        !self.emulationRunner.running || !self.backend.coreInitialized) return;
    if (![self.backend hasSuspectedBlankLCD]) return;
    _diagnosticAlertPresented = YES;
    [self stopDiagnosticTimer];
    NSDictionary *snapshot = [self.backend diagnosticSnapshot];
    NSString *summary = [self diagnosticSummaryFromSnapshot:snapshot];
    LWDiagLog(@"DIAG_ALERT", @"kind=blankScreen summary=%@", summary);
    NSString *message = @"屏幕长时间未显示有效画面，可能是固件与存档不匹配。重新开始会清除当前模拟器的存档与机内下载内容。";
    if (summary.length) message = [message stringByAppendingFormat:@"\n\n%@", summary];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"屏幕未正常显示"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"稍后" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"导出诊断日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [LWDiagnosticExporter shareDiagnosticPackageFromViewController:self
                                                            sourceView:self.safeView
                                                       backendSnapshot:snapshot];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"重新开始" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self resetCurrentMachine];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentCoreInitFailureAlert {
    if (_diagnosticAlertPresented || !self.view.window || self.presentedViewController) return;
    _diagnosticAlertPresented = YES;
    NSString *message = self.archive.machine == LWWQXMachineTypeBK4980
        ? @"4980 固件初始化失败，请检查 8.BIN / E.BIN 是否完整（各 2 MiB）。"
        : @"固件初始化失败，请检查 ROM / NOR / NAND 文件是否完整。";
    LWDiagLog(@"DIAG_ALERT", @"kind=coreInitFailure machine=%ld", (long)self.archive.machine);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"启动失败"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"返回" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"导出诊断日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [LWDiagnosticExporter shareDiagnosticPackageFromViewController:self
                                                            sourceView:self.safeView
                                                       backendSnapshot:[self.backend diagnosticSnapshot]];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"编辑模拟器" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [self.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)keyboardView:(LWKeyboardView *)view didKeydown:(NSInteger)keyCode {
#if DEBUG
    NSLog(@"lw0717: Did keydown with keycode: %zd\n", keyCode);
#endif
    if (keyCode < kWQXCustomKeyCodeBegin) {
        // Power key: snapshot the AUTO file BEFORE the firmware starts shutting
        // down and blanks the LCD, so re-entering resumes the working screen.
        // The manual snapshot is untouched (auto file is separate).
        if ([LWWQXMachineBackend isPowerKeyCode:(uint8_t)keyCode machine:self.archive.machine]) {
            NSError *error = nil;
            if (![self.backend saveStateAutoWithError:&error]) {
                NSLog(@"lw0717: power-off auto save failed: %@", error);
            }
        }
        [self.backend setKey:(uint8_t)keyCode down:YES];
    }
}

- (void)keyboardView:(LWKeyboardView *)view didKeyup:(NSInteger)keyCode {
#if DEBUG
    NSLog(@"lw0717: Did keyup with keycode: %zd\n", keyCode);
#endif
    if (keyCode < kWQXCustomKeyCodeBegin) {
        [self.backend setKey:(uint8_t)keyCode down:NO];
        if ([LWWQXMachineBackend isPowerKeyCode:(uint8_t)keyCode machine:self.archive.machine]) {
#if DEBUG
            NSLog(@"lw0717: 电源");
#endif
            // A shutdown notification may already have handled this exit.
            if (_stoppedForPowerOff) return;
            _stoppedForPowerOff = YES;   // prevent viewWillAppear from restarting
            // Power-off: stop without saving, so the last saved working screen
            // is preserved for the next launch.
            [self stopEmulationWithSaveState:NO];
            self.screenView = nil;
            [self popEmulatorPageIfNeeded];
        }
    } else {
        // Handle custom keys.
        switch (keyCode) {
            case kWQXCustomKeyCodeSwitch:
                [self switchScreenLayout];
                break;
            case kWQXCustomKeyCodeLoad:
            case kWQXCustomKeyCodeSave:
                [self showStateSlots];
                break;
            case kWQXCustomKeyCodeSeppdup:
                if ([self setSpeedUpAndPersist:YES]) {
                    [self applyCustomKeyStateTitles];
                    [MBProgressHUD lw_showMessageThenHide:@"已加速" toView:self.safeView];
                }
                break;
            case kWQXCustomKeyCodeSpeedReset:
                if ([self setSpeedUpAndPersist:NO]) {
                    [self applyCustomKeyStateTitles];
                    [MBProgressHUD lw_showMessageThenHide:@"已恢复原速" toView:self.safeView];
                }
                break;
            case kWQXCustomKeyCodeMute: {
                BOOL muted = !self.archive.muted;
                if ([self setMutedAndPersist:muted]) {
                    [self applyCustomKeyStateTitles];
                    [MBProgressHUD lw_showMessageThenHide:(muted ? @"已静音" : @"声音已开启")
                                                   toView:self.safeView];
                }
                break;
            }
            default:
                break;
        }
    }
}

@end
