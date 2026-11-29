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
#import "MBProgressHUD+LW.h"
#import "UIColor+LW.h"
#import "LWAutolayout.h"

@interface LWWQXRootViewController () <LWKeyboardViewDelegate>
{
    NSThread *_wqxLoopThread;
}

@property (nonatomic, strong) LWWQXArchive *archive;

@property (nonatomic, strong) UIView *safeView;

@property (nonatomic, strong) LWWQXScreenView *screenView;

@property (nonatomic, assign) BOOL defaultScreenView;

@property (nonatomic, assign) BOOL run;

@property (nonatomic, strong) LWAudioOutput *audioOutput;

@property (nonatomic, strong) LWWQXMachineBackend *backend;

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

- (void)viewDidLoad {
    [super viewDidLoad];
    [self.navigationController.navigationBar setHidden:YES];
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
    self.run = YES;
    self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] delegate:self];

    // Select the machine backend once; all core calls below go through it.
    self.backend = [[LWWQXMachineBackend alloc] initWithArchive:self.archive];
    [self.backend initializeCore];
    [[self.screenView lcdView] setBackend:self.backend];
    if (self.backend.hasAudio) {
        self.audioOutput = [[LWAudioOutput alloc] initWithBackend:self.backend];
        [self.audioOutput start];
    }

    [[self.screenView lcdView] beginUpdate];
    _wqxLoopThread = [[NSThread alloc] initWithTarget:self selector:@selector(wqxloopThreadCallback) object:nil];

    [_wqxLoopThread start];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController.navigationBar setHidden:YES];
}

- (void)viewDidAppear:(BOOL)animated {
    //
}

- (void)viewDidDisappear:(BOOL)animated {
    self.screenView = nil;
    self.run = NO;
    _wqxLoopThread = nil;
    [self.audioOutput stop];
    self.audioOutput = nil;
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];

    // 旋转动画过程中同步更新UI
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        // 处理方向旋转
        [self.screenView setStyle:[self getScreenStyle]];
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
        [[_screenView lcdView] beginUpdate];
        [self.safeView addSubview:_screenView];
        [_screenView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.bottom.left.right.equalTo(self.safeView);
        }];
    }
}

- (void)switchScreenLayout {
    self.defaultScreenView = !self.defaultScreenView;
    if (self.defaultScreenView) {
        self.screenView = [[LWWQXDefaultScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] delegate:self];
    } else {
        self.screenView = [[LWWQXGMUDScreenView alloc] initWithFrame:CGRectZero style:[self getScreenStyle] delegate:self];
    }
}

- (void)wqxloopThreadCallback {
    while (self.run) {
        [self.backend runTimeSlice:20];
        dispatch_sync(dispatch_get_main_queue(), ^{
            [[self.screenView lcdView] setNeedsDisplay];
        });
        [NSThread sleepForTimeInterval:0.02];
    }
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

#pragma mark - Private
- (LWScreenStyle)getScreenStyle {
    UIUserInterfaceIdiom deviceIdiom = [UIDevice currentDevice].userInterfaceIdiom;
    if (deviceIdiom == UIUserInterfaceIdiomPhone) {
        UIInterfaceOrientation orientation = self.view.window.windowScene.interfaceOrientation;
        if (orientation == UIInterfaceOrientationLandscapeLeft ||
            orientation == UIInterfaceOrientationLandscapeRight) {
            return LWScreenStyleLandscape;
        }
    }
    return LWScreenStylePortrait;
}

- (void)orientChange:(NSNotification *)notification {
    [self.screenView setStyle:[self getScreenStyle]];
}

#pragma mark - LWKeyboardViewDelegate

- (void)keyboardView:(LWKeyboardView *)view didKeydown:(NSInteger)keyCode {
    NSLog(@"lw0717: Did keydown with keycode: %zd\n", keyCode);
    if (keyCode < kWQXCustomKeyCodeBegin) {
        [self.backend setKey:(uint8_t)keyCode down:YES];
    }
}

- (void)keyboardView:(LWKeyboardView *)view didKeyup:(NSInteger)keyCode {
    NSLog(@"lw0717: Did keyup with keycode: %zd\n", keyCode);
    if (keyCode < kWQXCustomKeyCodeBegin) {
        [self.backend setKey:(uint8_t)keyCode down:NO];
        if (keyCode == 0x0F) {
            NSLog(@"lw0717: 电源");
            self.screenView = nil;
            self.run = NO;
            _wqxLoopThread = nil;
            [self.audioOutput stop];
            self.audioOutput = nil;
            [self.navigationController popViewControllerAnimated:YES];
        }
    } else {
        // Handle custom keys.
        switch (keyCode) {
            case kWQXCustomKeyCodeSwitch:
                [self switchScreenLayout];
                break;
            case kWQXCustomKeyCodeLoad:
                [self.backend loadState];
                break;
            case kWQXCustomKeyCodeSave:
                [self.backend saveState];
                [MBProgressHUD lw_showMessageThenHide:@"保存完毕" toView:self.safeView];
                break;
            case kWQXCustomKeyCodeSeppdup:
                break;
            case kWQXCustomKeyCodeSpeedReset:
                break;
            default:
                break;
        }
    }
}

@end
