//
//  LWWQXGMUDScreenView.m
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXGMUDScreenView.h"
#import "LWWQXArchiveManager.h"
#import "LWGMUDKeyboardView.h"
#import "LWDisplaySettings.h"
#import "LWAutolayout.h"
#import "LWWQXArchive.h"
#import <math.h>

// NC1020 games speed up while a direction key is held; on NC3000 0x30 is a
// real 'Z' key and on BBK4980 0x30 is digit 9, so only NC1020 gets 0x30.
static BOOL LWGMUDShouldInjectSpeedKey(LWWQXMachineType machine, NSInteger code) {
    if (machine != LWWQXMachineTypeNC1020) return NO;
    return (code == 0x1A || code == 0x1B || code == 0x3F || code == 0x1F);
}

// Minimum vertical breathing room so a "fit" LCD never touches/clips an edge.
static CGFloat const LWGMUDLCDFitInset = 4.0;
// Compact zoom bar pinned to the top edge so it barely takes LCD space.
static CGFloat const LWGMUDLCDControlHeight = 24.0;
static CGFloat const LWGMUDLCDControlTopInset = 4.0;
static CGFloat const LWGMUDLCDControlButtonWidth = 28.0;
static CGFloat const LWGMUDLCDControlLabelWidth = 36.0;
static CGFloat const LWGMUDLCDControlSpacing = 2.0;
// Accessibility identifier for the on-demand zoom bar.
static NSString * const LWGMUDLCDScaleBarIdentifier = @"gmud.lcd.scaleBar";

@interface LWWQXGMUDScreenView () <UIGestureRecognizerDelegate>

@property (nonatomic, assign) LWScreenStyle style;

@property (nonatomic, strong) LWWQXLCDView *lcdView;
@property (nonatomic, strong) LWGMUDKeyboardView *keyboardView;

@property (nonatomic, strong) NSLayoutConstraint *lcdWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *lcdCenterYConstraint;
@property (nonatomic, strong) UITapGestureRecognizer *lcdDoubleTapGesture;
@property (nonatomic, strong) UIView *lcdScaleBar;
@property (nonatomic, strong) UIButton *lcdZoomOutButton;
@property (nonatomic, strong) UIButton *lcdZoomInButton;
@property (nonatomic, strong) UILabel *lcdScaleLabel;

@end

@implementation LWWQXGMUDScreenView

- (void)setupViewWithStyle:(LWScreenStyle)style {

    self.backgroundColor = [UIColor lcdBackgroundColor];

    self.lcdView = [[LWWQXLCDView alloc] initWithFrame:CGRectZero];
    [self addSubview:self.lcdView];

    self.keyboardView = [LWGMUDKeyboardView keyboardWithMachine:self.machine frame:CGRectZero];
    self.keyboardView.delegate = self;
    [self addSubview:self.keyboardView];

    [self setupLCDScaleControls];
    [self setupLCDDoubleTapGesture];

    // Fit logic: the LCD is always fully visible, centred, and keeps its native
    // pixel aspect.  The +/- scale multiplies the *fit* baseline (the largest
    // LCD that fits inside the viewport), not the full container width, so every
    // step (100% -> 90% -> 80% ...) visibly changes the size even when the fit
    // baseline is height-limited (e.g. BBK4980 on iPhone).
    [self.lcdView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.centerX.equalTo(self);
    }];
    // Centre the LCD in [topSafeInset, height - fitInset]; the zoom bar is a
    // hidden-by-default overlay toggled by double-tap, not a permanent band.
    self.lcdCenterYConstraint =
        [NSLayoutConstraint constraintWithItem:self.lcdView
                                     attribute:NSLayoutAttributeCenterY
                                     relatedBy:NSLayoutRelationEqual
                                        toItem:self
                                     attribute:NSLayoutAttributeCenterY
                                    multiplier:1.0
                                      constant:0.0];
    self.lcdCenterYConstraint.active = YES;
    NSLayoutConstraint *aspect =
        [NSLayoutConstraint constraintWithItem:self.lcdView
                                     attribute:NSLayoutAttributeHeight
                                     relatedBy:NSLayoutRelationEqual
                                        toItem:self.lcdView
                                     attribute:NSLayoutAttributeWidth
                                    multiplier:[self lcdAspectRatio]
                                      constant:0.0];
    aspect.active = YES;
    self.lcdWidthConstraint =
        [NSLayoutConstraint constraintWithItem:self.lcdView
                                     attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationEqual
                                        toItem:self
                                     attribute:NSLayoutAttributeWidth
                                    multiplier:1.0
                                      constant:0.0];
    self.lcdWidthConstraint.active = YES;
    [self updateLCDWidthConstraint];
    [self updateLCDScaleControls];

    [self.keyboardView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
        make.top.left.right.bottom.equalTo(self);
    }];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(lcdScaleDidChange:)
                                               name:LWGmudLCDScaleDidChangeNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(lcdDoubleTapSettingDidChange:)
                                               name:LWGmudLCDDoubleTapDidChangeNotification
                                             object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

#pragma mark - LCD size controls

- (void)setupLCDScaleControls {
    self.lcdScaleBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.lcdScaleBar.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    self.lcdScaleBar.layer.cornerRadius = LWGMUDLCDControlHeight / 2.0;
    self.lcdScaleBar.clipsToBounds = YES;
    self.lcdScaleBar.accessibilityIdentifier = LWGMUDLCDScaleBarIdentifier;
    self.lcdScaleBar.hidden = YES;
    [self addSubview:self.lcdScaleBar];

    self.lcdZoomOutButton = [self lcdControlButtonWithTitle:@"-" identifier:@"gmud.lcd.zoomOut"];
    [self.lcdZoomOutButton addTarget:self action:@selector(zoomOutLCD) forControlEvents:UIControlEventTouchUpInside];
    self.lcdZoomInButton = [self lcdControlButtonWithTitle:@"+" identifier:@"gmud.lcd.zoomIn"];
    [self.lcdZoomInButton addTarget:self action:@selector(zoomInLCD) forControlEvents:UIControlEventTouchUpInside];

    self.lcdScaleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.lcdScaleLabel.textColor = [UIColor whiteColor];
    self.lcdScaleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    self.lcdScaleLabel.textAlignment = NSTextAlignmentCenter;
    self.lcdScaleLabel.accessibilityIdentifier = @"gmud.lcd.scaleLabel";

    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectZero];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentFill;
    stack.distribution = UIStackViewDistributionFill;
    stack.spacing = LWGMUDLCDControlSpacing;
    [stack addArrangedSubview:self.lcdZoomOutButton];
    [stack addArrangedSubview:self.lcdScaleLabel];
    [stack addArrangedSubview:self.lcdZoomInButton];
    [self.lcdScaleBar addSubview:stack];

    [self.lcdScaleBar lw_makeConstraints:^(LWConstraintMaker *make) {
        make.top.equalTo(self).offset(LWGMUDLCDControlTopInset);
        make.centerX.equalTo(self);
        make.height.equalTo(@(LWGMUDLCDControlHeight));
    }];
    [stack lw_makeConstraints:^(LWConstraintMaker *make) {
        make.top.left.right.bottom.equalTo(self.lcdScaleBar);
    }];
    [self.lcdZoomOutButton lw_makeConstraints:^(LWConstraintMaker *make) {
        make.width.equalTo(@(LWGMUDLCDControlButtonWidth));
    }];
    [self.lcdScaleLabel lw_makeConstraints:^(LWConstraintMaker *make) {
        make.width.equalTo(@(LWGMUDLCDControlLabelWidth));
    }];
    [self.lcdZoomInButton lw_makeConstraints:^(LWConstraintMaker *make) {
        make.width.equalTo(@(LWGMUDLCDControlButtonWidth));
    }];
}

- (void)setupLCDDoubleTapGesture {
    UITapGestureRecognizer *doubleTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleLCDDoubleTap:)];
    doubleTap.numberOfTapsRequired = 2;
    doubleTap.cancelsTouchesInView = NO;
    doubleTap.delegate = self;
    doubleTap.enabled = [LWDisplaySettings sharedManager].gmudLCDDoubleTapEnabled;
    [self addGestureRecognizer:doubleTap];
    self.lcdDoubleTapGesture = doubleTap;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    // Double-tapping a game key or the +/- buttons must not toggle the bar.
    return ![touch.view isKindOfClass:[UIButton class]];
}

- (void)handleLCDDoubleTap:(UITapGestureRecognizer *)gesture {
    (void)gesture;
    self.lcdScaleBar.hidden = !self.lcdScaleBar.hidden;
}

- (void)lcdDoubleTapSettingDidChange:(NSNotification *)notification {
    BOOL enabled = [LWDisplaySettings sharedManager].gmudLCDDoubleTapEnabled;
    self.lcdDoubleTapGesture.enabled = enabled;
    if (!enabled) {
        self.lcdScaleBar.hidden = YES;
    }
}

- (UIButton *)lcdControlButtonWithTitle:(NSString *)title identifier:(NSString *)identifier {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [button setTitleColor:[[UIColor whiteColor] colorWithAlphaComponent:0.5]
                 forState:UIControlStateDisabled];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:16.0];
    button.exclusiveTouch = YES;
    button.accessibilityIdentifier = identifier;
    return button;
}

/// LCD height/width: NC1020/NC3000 160x80 -> 0.5; BBK4980 159x96 -> ~0.604.
- (CGFloat)lcdAspectRatio {
    return (self.machine == LWWQXMachineTypeBK4980) ? (96.0 / 159.0) : 0.5;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateLCDWidthConstraint];
}

- (CGFloat)lcdTopSafeInset {
    // The zoom bar is hidden by default and overlays the LCD when toggled; only
    // a small margin is kept so the LCD uses the full available area.
    return LWGMUDLCDFitInset;
}

/// width = min(self.width, (self.height - topSafeInset - inset) / aspect) * scale,
/// centred vertically in [topSafeInset, self.height - inset].  Recomputed from
/// real bounds on rotation and whenever the scale changes.
- (void)updateLCDWidthConstraint {
    CGFloat viewWidth = CGRectGetWidth(self.bounds);
    CGFloat viewHeight = CGRectGetHeight(self.bounds);
    if (viewWidth <= 0.0 || viewHeight <= 0.0) return;

    CGFloat topInset = [self lcdTopSafeInset];
    CGFloat usableHeight = viewHeight - topInset - LWGMUDLCDFitInset;
    CGFloat fitWidth = MIN(viewWidth, usableHeight / [self lcdAspectRatio]);
    fitWidth = MAX(fitWidth, 0.0);
    CGFloat targetWidth = fitWidth * [LWDisplaySettings sharedManager].gmudLCDScale;
    CGFloat widthConstant = targetWidth - viewWidth;
    if (fabs(self.lcdWidthConstraint.constant - widthConstant) > 0.25) {
        self.lcdWidthConstraint.constant = widthConstant;
    }

    CGFloat centerY = topInset + usableHeight / 2.0;
    CGFloat centerYConstant = centerY - viewHeight / 2.0;
    if (fabs(self.lcdCenterYConstraint.constant - centerYConstant) > 0.25) {
        self.lcdCenterYConstraint.constant = centerYConstant;
    }
}

- (void)updateLCDScaleControls {
    CGFloat scale = [LWDisplaySettings sharedManager].gmudLCDScale;
    self.lcdScaleLabel.text = [NSString stringWithFormat:@"%ld%%", (long)llround(scale * 100.0)];
    self.lcdZoomOutButton.enabled = (scale > LWGMUDMinLCDScale + 0.001);
    self.lcdZoomInButton.enabled = (scale < LWGMUDMaxLCDScale - 0.001);
}

- (void)zoomOutLCD {
    CGFloat scale = [LWDisplaySettings sharedManager].gmudLCDScale - LWGMUDLCDScaleStep;
    [[LWDisplaySettings sharedManager] setGmudLCDScale:scale];
}

- (void)zoomInLCD {
    CGFloat scale = [LWDisplaySettings sharedManager].gmudLCDScale + LWGMUDLCDScaleStep;
    [[LWDisplaySettings sharedManager] setGmudLCDScale:scale];
}

- (void)lcdScaleDidChange:(NSNotification *)notification {
    [self updateLCDWidthConstraint];
    [self updateLCDScaleControls];
    [self setNeedsLayout];
}

#pragma mark - LWKeyboardViewDelegate

- (void)setStyle:(LWScreenStyle)style {
    _style = style;
}

- (void)keyboardView:(LWKeyboardView *)view didKeydown:(NSInteger)keyCode {
    if (self.delegate != nil && [self.delegate respondsToSelector:@selector(keyboardView:didKeydown:)]) {
        if (LWGMUDShouldInjectSpeedKey(self.machine, keyCode)) {
            [self.delegate keyboardView:view didKeydown:0x30];
        }
        [self.delegate keyboardView:view didKeydown:keyCode];
    }
}

- (void)keyboardView:(LWKeyboardView *)view didKeyup:(NSInteger)keyCode {
    if (self.delegate != nil && [self.delegate respondsToSelector:@selector(keyboardView:didKeyup:)]) {
        if (LWGMUDShouldInjectSpeedKey(self.machine, keyCode)) {
            [self.delegate keyboardView:view didKeyup:0x30];
        }
        [self.delegate keyboardView:view didKeyup:keyCode];
    }
}

@end
