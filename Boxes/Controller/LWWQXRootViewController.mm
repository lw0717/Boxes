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
#import "LWWQXArchiveManager.h"
#import "MBProgressHUD+LW.h"
#import "UIColor+LW.h"
#import "LWAutolayout.h"
#include <atomic>

// Posted by SceneDelegate on scene foreground/background transitions so the
// running emulator can suspend/resume.  Deliberately app-scoped (the emulator
// lives in the visible RootVC).
static NSString * const LWEmulatorResumeNotification = @"LWEmulatorResumeNotification";
static NSString * const LWEmulatorSuspendNotification = @"LWEmulatorSuspendNotification";
// Sentinel meaning "no simulation thread has exited yet".  Generation 0 is a
// valid thread generation, so 0 cannot be used as the initial value.
static const unsigned long long kNoThreadExited = ~0ULL;

@interface LWWQXRootViewController () <LWKeyboardViewDelegate>
{
    NSThread *_wqxLoopThread;
    // stopEmulation waits for the old thread to actually finish before a new
    // one can start, so a rapid stop->start can never run two CPU slices in
    // parallel.  The thread records its exited generation under this condition.
    NSCondition *_loopExitCondition;
    // Generation of the thread we launched (main-thread only) and the last
    // generation that actually exited (protected by _loopExitCondition).
    // Tracking generations avoids a stale thread's late exit clearing the
    // flag for a newer thread after a wait timeout.
    unsigned long long _threadGeneration;
    unsigned long long _threadExitedGeneration;
    // Main-thread-only: NO means there is no launched thread to wait for,
    // which is also the state on first launch.
    BOOL _threadLaunched;
    // Monotonic generation, bumped on every stop.  Each simulation thread
    // captures the generation it was launched with and exits when a newer one
    // appears, so a rapid stop->start can't leave a stale sleeping thread alive
    // (a shared bool flag would be seen as true again by the old thread).
    // Atomic: written on the main thread, read by the simulation thread.
    std::atomic<unsigned long long> _loopGeneration;
    // YES only when the user explicitly powered off / popped away; in that case
    // viewWillAppear must NOT restart the emulator.
    BOOL _stoppedForPowerOff;
    // Main-thread-only guard making start/stop idempotent.
    BOOL _emulationStarted;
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

@end

@implementation LWWQXRootViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        self.archive = archive;
        _loopGeneration.store(0);
        _loopExitCondition = [[NSCondition alloc] init];
        _threadGeneration = 0;
        _threadExitedGeneration = kNoThreadExited;
        _threadLaunched = NO;
    }
    return self;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Nav-bar visibility is handled in viewWillAppear so it can ride the push
    // transition; setting it here (before the transition starts) makes it snap.
    self.view.backgroundColor = [UIColor colorWithRGB:0x222222];
    self.safeView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.safeView];
    [self.safeView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.top.equalTo(self.view.lw_safeAreaLayoutGuide.lw_top ?: self.view.lw_top);
        make.left.equalTo(self.view.lw_safeAreaLayoutGuide.lw_left ?: self.view.lw_left);
        make.bottom.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
        make.right.equalTo(self.view.lw_safeAreaLayoutGuide ?: self.view);
    }];

    self.defaultScreenView = YES;
    _appliedScreenStyle = [self getScreenStyle];
    self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:_appliedScreenStyle machine:self.archive.machine delegate:self];

    // Select the machine backend once; all core calls below go through it.
    // The core must NOT be re-initialized on resume — its state lives in
    // process-global C++ objects owned by this backend.
    self.backend = [LWWQXMachineBackend machineWithArchive:self.archive];
    [self.backend initializeCore];

    [self startEmulation];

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
}

#pragma mark - Emulation lifecycle (idempotent, main-thread only)

- (void)waitForLoopThreadExit {
    if (!_threadLaunched) return;
    unsigned long long expected = _threadGeneration;
    [_loopExitCondition lock];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while ((_threadExitedGeneration == kNoThreadExited || _threadExitedGeneration < expected) &&
           [_loopExitCondition waitUntilDate:deadline]) {}
    BOOL exited = (_threadExitedGeneration != kNoThreadExited && _threadExitedGeneration >= expected);
    [_loopExitCondition unlock];
    if (!exited) NSLog(@"lw0717: simulation thread did not exit before restart");
    _threadLaunched = NO;
    _wqxLoopThread = nil;
}

- (void)startEmulation {
    if (_emulationStarted) return;
    [self waitForLoopThreadExit];
    _emulationStarted = YES;
    _stoppedForPowerOff = NO;

    // Rebuild the screen if it was torn down by a previous disappear.
    if (!self.screenView) {
        self.screenView = self.defaultScreenView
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

    // Launch the thread with the current generation so a stale thread from a
    // previous run can detect that it is no longer current and exit.
    unsigned long long generation = _loopGeneration.load();
    _threadGeneration = generation;
    _wqxLoopThread = [[NSThread alloc] initWithTarget:self
                                             selector:@selector(wqxloopThreadCallback:)
                                               object:@(generation)];
    [_wqxLoopThread start];
    _threadLaunched = YES;
}

- (void)stopEmulationWithSaveState:(BOOL)saveState {
    if (!_emulationStarted) return;
    _emulationStarted = NO;
    // Invalidate the running thread by advancing the generation; it will exit
    // at its next loop check (no run loop is involved, so performSelector is not
    // used here).
    _loopGeneration.fetch_add(1);
    [self waitForLoopThreadExit];

    [self.audioOutput stop];
    self.audioOutput = nil;

    // Persist progress to the AUTO file when suspended/covered, so it never
    // overwrites the manual Save/Load snapshot.  Explicit power off must NOT
    // save: the firmware has already blanked the LCD for shutdown.
    if (saveState) {
        [self.backend saveStateAuto];
    }
}

- (void)stopEmulation {
    [self stopEmulationWithSaveState:YES];
}

- (void)handleEmulatorSuspend:(NSNotification *)notification {
    // stopEmulation persists the state; don't save twice.
    if (_emulationStarted) {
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
            [nav.navigationBar setHidden:YES];
        } completion:nil];
    } else {
        [nav.navigationBar setHidden:YES];
    }
    // Resume only if we were suspended by covering/leaving — never after the
    // user explicitly powered off (that path already popped this VC).
    if (!_stoppedForPowerOff) {
        [self startEmulation];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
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
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    // Invalidate every launched thread by advancing the generation.
    _loopGeneration.fetch_add(1);
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];

    // Use the incoming size, not the current bounds/orientation, which still
    // describe the old layout during the transition.
    LWScreenStyle style = (size.width > size.height)
        ? LWScreenStyleLandscape : LWScreenStylePortrait;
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
    if (self.defaultScreenView) {
        self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] machine:self.archive.machine delegate:self];
    } else {
        self.screenView = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] machine:self.archive.machine delegate:self];
    }
    [self applyCustomKeyStateTitles];
}

- (void)wqxloopThreadCallback:(NSNumber *)generationArg {
    unsigned long long generation = [generationArg unsignedLongLongValue];
    // Only the atomic generation is read here; reading the non-atomic
    // _emulationStarted from the simulation thread would be a data race.
    // Every stop advances the generation, so a stale thread always exits.
    while (_loopGeneration.load() == generation) {
        [self.backend runTimeSlice:20];
        // Only schedule a redraw when the backend detected an LCD change.
        // The flag is cleared by drawRect's explicit acknowledge after it has
        // copied the buffer, so a failed tryLock leaves it set and the next
        // slice retries.
        if ([self.backend hasLcdChanges]) {
            // Guard against a torn-down screenView during stop: dispatch_async
            // avoids blocking the simulation thread on the main thread (the
            // old dispatch_sync could deadlock if the main thread was waiting
            // on the backend lock held here).
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_loopGeneration.load() == generation) {
                    [[self.screenView lcdView] setNeedsDisplay];
                }
            });
        }
        [NSThread sleepForTimeInterval:0.02];
    }
    [_loopExitCondition lock];
    // A stale thread may exit after a wait timeout.  Never let it rewind the
    // recorded exit generation of a newer thread.
    if (_threadExitedGeneration == kNoThreadExited || generation > _threadExitedGeneration) {
        _threadExitedGeneration = generation;
    }
    [_loopExitCondition signal];
    [_loopExitCondition unlock];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

#pragma mark - Private
- (LWScreenStyle)getScreenStyle {
    // Prefer the actual view aspect ratio.  `windowScene.interfaceOrientation`
    // can still be portrait/unknown at launch even though the only supported
    // orientation is landscape, which used to select the portrait layout.
    CGSize size = self.view.bounds.size;
    if (size.width > 0.0 && size.height > 0.0) {
        return (size.width > size.height)
            ? LWScreenStyleLandscape : LWScreenStylePortrait;
    }
    UIInterfaceOrientation orientation = self.view.window.windowScene.interfaceOrientation;
    if (orientation == UIInterfaceOrientationLandscapeLeft ||
        orientation == UIInterfaceOrientationLandscapeRight) {
        return LWScreenStyleLandscape;
    }
    return LWScreenStylePortrait;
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

- (void)requestLoadState {
    if (![self.backend hasSavedState]) {
        [MBProgressHUD lw_showMessageThenHide:@"没有存档" toView:self.safeView];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"恢复存档？"
                                                                   message:@"当前未保存的进度将会丢失。"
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
    NSLog(@"lw0717: Did keydown with keycode: %zd\n", keyCode);
    if (keyCode < kWQXCustomKeyCodeBegin) {
        // Power key: snapshot the AUTO file BEFORE the firmware starts shutting
        // down and blanks the LCD, so re-entering resumes the working screen.
        // The manual snapshot is untouched (auto file is separate).
        if (keyCode == 0x0F || keyCode == kWQXNC3000KeyPower) {
            [self.backend saveStateAuto];
        }
        [self.backend setKey:(uint8_t)keyCode down:YES];
    }
}

- (void)keyboardView:(LWKeyboardView *)view didKeyup:(NSInteger)keyCode {
    NSLog(@"lw0717: Did keyup with keycode: %zd\n", keyCode);
    if (keyCode < kWQXCustomKeyCodeBegin) {
        [self.backend setKey:(uint8_t)keyCode down:NO];
        // NC1020's 0x0F is power; on NC3000 0x0F means 发音暂停 and the
        // dedicated ON/OFF button uses its own virtual keycode instead.
        if (keyCode == 0x0F || keyCode == kWQXNC3000KeyPower) {
            NSLog(@"lw0717: 电源");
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
                [self requestLoadState];
                break;
            case kWQXCustomKeyCodeSave:
                [self.backend saveState];
                [MBProgressHUD lw_showMessageThenHide:@"保存完毕" toView:self.safeView];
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
