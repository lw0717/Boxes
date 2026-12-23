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
#import "LWFileTools.h"
#import "MBProgressHUD+LW.h"
#import "UIColor+LW.h"
#import "LWAutolayout.h"
#import "LWEmulationRunner.h"
#import "LWHardwareInputController.h"

// SceneDelegate posts these on scene active/resign transitions (declared in
// LWEmulationRunner.h).  Deliberately app-scoped: the emulator lives in the
// visible simulator page.

@interface LWWQXRootViewController () <LWKeyboardViewDelegate, LWHardwareInputControllerDelegate>
{
    // YES only when the user explicitly powered off / popped away; in that case
    // viewWillAppear must NOT restart the emulator.
    BOOL _stoppedForPowerOff;
    // Last style applied to screenView.  Bounds are correct only after layout,
    // so the initial style from viewDidLoad may need correcting later.
    LWScreenStyle _appliedScreenStyle;
}

@property (nonatomic, strong) LWWQXArchive *archive;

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
    self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:_appliedScreenStyle machine:self.archive.machine delegate:self];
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
    _stoppedForPowerOff = YES;
    [self stopEmulationWithSaveState:NO];
    self.screenView = nil;
    [self.navigationController popViewControllerAnimated:YES];
}

#pragma mark - Emulation lifecycle (idempotent, main-thread only)

- (void)startEmulation {
    if (self.emulationRunner.running) return;
    _stoppedForPowerOff = NO;

    // Rebuild the screen if it was torn down by a previous disappear.
    if (!self.screenView) {
        BOOL useDefault = self.defaultScreenView || self.archive.machine == 2;
        self.screenView = useDefault
            ? [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] machine:self.archive.machine delegate:self]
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

    // Writable machine flash (NC3000 NOR/NAND differences, NC1020 NOR backup)
    // is persisted on every stop, including explicit power-off.  Otherwise
    // dictionaries/downloads made inside the emulated machine would vanish.
    NSError *flashError = nil;
    if (![self.backend persistFlashWithError:&flashError]) {
        NSLog(@"lw0717: flash persist failed: %@", flashError);
    }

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
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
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
    // Stop on disappearance, but keep the screenView so reappearing can reuse
    // it and so the emulator state stays visible during a cover transition.
    [self stopEmulation];
}

- (void)dealloc {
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
    // BBK4980 has no GMUD-specific key mapping; keep it on the default layout.
    if (self.archive.machine == 2) return;
    self.defaultScreenView = !self.defaultScreenView;
    if (self.defaultScreenView) {
        self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] machine:self.archive.machine delegate:self];
    } else {
        self.screenView = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] machine:self.archive.machine delegate:self];
    }
    [self applyCustomKeyStateTitles];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

#pragma mark - Private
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

- (NSString *)formattedStateDate:(NSDate *)date {
    if (!date) return @"无";
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateStyle = NSDateFormatterShortStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    return [formatter stringFromDate:date];
}

/// The old 读档 button now opens a small snapshot manager: manual save,
/// auto-resume progress, or a clean restart of the current machine.
- (void)showArchiveActionsWithSourceView:(UIView *)sourceView {
    BOOL hasManual = [self.archive hasManualState];
    BOOL hasAuto = [self.archive hasAutoState];
    NSString *message = [NSString stringWithFormat:@"手动存档：%@\n上次进度：%@",
                         [self formattedStateDate:[self.archive manualStateDate]],
                         [self formattedStateDate:[self.archive autoStateDate]]];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"存档管理"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    UIAlertAction *manual = [UIAlertAction actionWithTitle:@"读取手动存档"
                                                    style:UIAlertActionStyleDestructive
                                                  handler:^(UIAlertAction * _Nonnull action) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self requestLoadState]; });
    }];
    manual.enabled = hasManual;
    UIAlertAction *automatic = [UIAlertAction actionWithTitle:@"回到上次进度"
                                                       style:UIAlertActionStyleDefault
                                                     handler:^(UIAlertAction * _Nonnull action) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self confirmLoadAutoState]; });
    }];
    automatic.enabled = hasAuto;
    [sheet addAction:manual];
    [sheet addAction:automatic];
    [sheet addAction:[UIAlertAction actionWithTitle:@"重新开始（清除本机进度）"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction * _Nonnull action) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self confirmResetMachine]; });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (popover) {
        popover.sourceView = sourceView ?: self.safeView;
        popover.sourceRect = sourceView ? sourceView.bounds : self.safeView.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirmLoadAutoState {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"回到上次进度？"
                                                                   message:[self.archive loadStateWarningMessage]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"恢复" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self.backend loadAutoState];
        [[self.screenView lcdView] setNeedsDisplay];
        [MBProgressHUD lw_showMessageThenHide:@"已回到上次进度" toView:self.safeView];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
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

    NSString *base = [LWFileTools documentDirectoryPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *relativePaths = @[
        self.archive.statesPath,
        self.archive.autoStatesPath,
        [self.archive flashOverlayPathForStatePath:self.archive.statesPath],
        [self.archive flashOverlayPathForStatePath:self.archive.autoStatesPath],
        self.archive.bk4980FlashPath,
    ];
    for (NSString *relative in relativePaths) {
        if (!relative.length) continue;
        [fm removeItemAtPath:[base stringByAppendingPathComponent:relative] error:nil];
    }
    // NC1020's writable NOR backup is seeded from the imported FLS dump.
    // BBK4980 (machine==2) has no writable FLS/NOR slot.
    if (self.archive.machine == 0) {
        NSString *norBackup = [base stringByAppendingPathComponent:self.archive.norFlashPath];
        [fm removeItemAtPath:norBackup error:nil];
        NSString *masterFls = [base stringByAppendingPathComponent:self.archive.flsPath];
        if ([fm fileExistsAtPath:masterFls]) {
            [fm copyItemAtPath:masterFls toPath:norBackup error:nil];
        }
    }

    [self.backend initializeCore];
    [self startEmulation];
    [MBProgressHUD lw_showMessageThenHide:@"已重新开始" toView:self.safeView];
}

- (void)requestLoadState {
    if (![self.backend hasSavedState]) {
        [MBProgressHUD lw_showMessageThenHide:@"没有存档" toView:self.safeView];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"读取手动存档？"
                                                                   message:[self.archive loadStateWarningMessage]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"读档" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self.backend loadState];
        [[self.screenView lcdView] setNeedsDisplay];
        [MBProgressHUD lw_showMessageThenHide:@"已读档" toView:self.safeView];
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
            _stoppedForPowerOff = YES;   // prevent viewWillAppear from restarting
            // Power-off: stop without saving, so the last saved working screen
            // is preserved for the next launch.
            [self stopEmulationWithSaveState:NO];
            self.screenView = nil;
            [self.navigationController popViewControllerAnimated:YES];
        }
    } else {
        // Handle custom keys.
        switch (keyCode) {
            case kWQXCustomKeyCodeSwitch:
                [self switchScreenLayout];
                break;
            case kWQXCustomKeyCodeLoad:
                [self showArchiveActionsWithSourceView:[self.view viewWithTag:keyCode]];
                break;
            case kWQXCustomKeyCodeSave: {
                NSError *error = nil;
                if ([self.backend saveStateWithError:&error]) {
                    [MBProgressHUD lw_showMessageThenHide:@"保存完毕" toView:self.safeView];
                } else {
                    [MBProgressHUD lw_showMessageThenHide:(error.localizedDescription ?: @"保存失败")
                                                  toView:self.safeView];
                }
                break;
            }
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
