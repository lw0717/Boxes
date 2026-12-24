//
//  LWWQXDefaultScreenView.m
//  nc1020
//
//  Created by rainyx on 15/8/22.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXDefaultScreenView.h"
#import "LWPracticalKeyboardView.h"
#import "LWFunctionKeyboardView.h"
#import "LWSpecialKeyboardView.h"
#import "LWAutolayout.h"
#import "LWWQXArchive.h"

// Key rows stay within a comfortable tap range on every device.  The LCD is
// never stretched: it keeps its 2:1 pixel aspect and any surplus/deficit is
// absorbed as margin (bottom / left-right), not by distorting the screen.
static const CGFloat kLWKeyRowMinHeight = 44.0;
static const CGFloat kLWKeyRowMaxHeight = 72.0;
static const CGFloat kLWKeyboardGap = 5.0;

/// LCD width/height aspect for a machine. NC1020/NC3000 are 160x80 (2:1);
/// BBK4980 is 159x96 (~1.656). Used to keep the emulated screen undistorted.
static CGFloat LWLcdAspectForMachine(LWWQXMachineType machine) {
    return machine == LWWQXMachineTypeBK4980 ? (159.0 / 96.0) : 2.0;
}

@interface LWKeyboardSet : NSObject
@property (nonatomic, strong) LWFunctionKeyboardView *function;
@property (nonatomic, strong) LWSpecialKeyboardView *special;
@property (nonatomic, strong) LWPracticalKeyboardView *practical;
@end

@implementation LWKeyboardSet
@end

@interface LWWQXDefaultScreenView ()

@property (nonatomic, assign) LWScreenStyle style;
@property (nonatomic, strong) LWWQXLCDView *lcdView;

// Both layouts are built once and cached.  Rotation only swaps constraints
// and hides the old set, so held keys and button instances survive.
@property (nonatomic, strong) LWKeyboardSet *landscapeKeys;
@property (nonatomic, strong) LWKeyboardSet *portraitKeys;

@property (nonatomic, strong, readonly) LWFunctionKeyboardView *functionKeyboardView;
@property (nonatomic, strong, readonly) LWSpecialKeyboardView *specialKeyboardView;
@property (nonatomic, strong, readonly) LWPracticalKeyboardView *practicalKeyboardView;

// Portrait-only height constraints.  Kept as references so layout can clamp
// the shared row height; landscape uses its own proportional constraints.
@property (nonatomic, strong) NSLayoutConstraint *lcdHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *lcdAspectConstraint;
@property (nonatomic, strong) NSLayoutConstraint *specialHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *functionHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *practicalHeightConstraint;
@property (nonatomic, assign) CGSize lastMetricSize;

@end

@implementation LWWQXDefaultScreenView

- (LWFunctionKeyboardView *)functionKeyboardView {
    return (self.style == LWScreenStylePortrait ? self.portraitKeys : self.landscapeKeys).function;
}

- (LWSpecialKeyboardView *)specialKeyboardView {
    return (self.style == LWScreenStylePortrait ? self.portraitKeys : self.landscapeKeys).special;
}

- (LWPracticalKeyboardView *)practicalKeyboardView {
    return (self.style == LWScreenStylePortrait ? self.portraitKeys : self.landscapeKeys).practical;
}

// Row layouts differ between portrait and landscape, so build both sets once
// and switch between them instead of destroying/recreating buttons on rotate.
- (LWKeyboardSet *)buildKeyboardSetForStyle:(LWScreenStyle)style {
    LWKeyboardSet *set = [[LWKeyboardSet alloc] init];
    BOOL landscape = (style == LWScreenStyleLandscape);

    set.function = [[LWFunctionKeyboardView alloc] initWithFrame:CGRectZero
                                                        machine:self.machine
                                                     landscape:landscape];
    set.function.delegate = self;
    set.special = [[LWSpecialKeyboardView alloc] initWithFrame:CGRectZero
                                                     machine:self.machine
                                                  landscape:landscape];
    set.special.delegate = self;
    set.practical = [[LWPracticalKeyboardView alloc] initWithFrame:CGRectZero
                                                         machine:self.machine];
    set.practical.delegate = self;
    return set;
}

- (void)setupViewWithStyle:(LWScreenStyle)style {
    self.lcdView = [[LWWQXLCDView alloc] initWithFrame:CGRectZero];
    self.landscapeKeys = [self buildKeyboardSetForStyle:LWScreenStyleLandscape];
    self.portraitKeys = [self buildKeyboardSetForStyle:LWScreenStylePortrait];
    [self applyLayoutForStyle:style];
}

- (NSLayoutConstraint *)lw_heightConstraintForView:(UIView *)view {
    // A keyboard view contains a vertical UIStackView with 3pt row spacing.
    // Starting at 0 makes the first layout pass unsatisfiable, so seed the
    // constraint with at least one tappable row here instead of at call sites.
    CGFloat constant = 0.0;
    if ([view isKindOfClass:[LWGridKeyboardView class]]) {
        NSUInteger rows = MAX(((LWGridKeyboardView *)view).rowCount, 1U);
        constant = kLWKeyRowMinHeight * (CGFloat)rows;
    }
    NSLayoutConstraint *constraint = [NSLayoutConstraint constraintWithItem:view
                                                                  attribute:NSLayoutAttributeHeight
                                                                  relatedBy:NSLayoutRelationEqual
                                                                     toItem:nil
                                                                  attribute:NSLayoutAttributeNotAnAttribute
                                                                 multiplier:1.0
                                                                   constant:constant];
    constraint.active = YES;
    return constraint;
}

- (void)applyLayoutForStyle:(LWScreenStyle)style {
    // Drop adjustable constraints from the previous style before the views
    // are detached; otherwise stale constraints survive the re-parenting.
    self.lcdAspectConstraint.active = NO;
    self.lcdHeightConstraint.active = NO;
    self.specialHeightConstraint.active = NO;
    self.functionHeightConstraint.active = NO;
    self.practicalHeightConstraint.active = NO;
    self.lcdAspectConstraint = nil;
    self.lcdHeightConstraint = nil;
    self.specialHeightConstraint = nil;
    self.functionHeightConstraint = nil;
    self.practicalHeightConstraint = nil;
    self.lastMetricSize = CGSizeZero;

    // lcdView is shared across both styles; drop its old make-based constraints
    // so the previous style's ratio constraint cannot fight the new one.
    [self.lcdView lw_uninstallConstraints];
    for (LWKeyboardSet *cached in @[self.landscapeKeys, self.portraitKeys]) {
        [cached.function lw_uninstallConstraints];
        [cached.special lw_uninstallConstraints];
        [cached.practical lw_uninstallConstraints];
        [cached.function removeFromSuperview];
        [cached.special removeFromSuperview];
        [cached.practical removeFromSuperview];
    }
    [self.lcdView removeFromSuperview];

    LWKeyboardSet *set = (style == LWScreenStylePortrait) ? self.portraitKeys : self.landscapeKeys;
    LWFunctionKeyboardView *function = set.function;
    LWSpecialKeyboardView *special = set.special;
    LWPracticalKeyboardView *practical = set.practical;
    BOOL showFunction = !self.hidesFunctionArea;

    if (style == LWScreenStylePortrait) {
        [self addSubview:self.lcdView];
        [self addSubview:special];
        if (showFunction) [self addSubview:function];
        [self addSubview:practical];

        // Key rows share one height, clamped into a comfortable tap range.
        // The LCD is never distorted: it holds a 2:1 aspect, shrinking (and
        // centring, leaving side margins) only when the rows need the room.
        // The practical area is NOT pinned to the bottom, so surplus space
        // stays as a bottom margin instead of stretching the keys.
        [self.lcdView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.equalTo(self);
            make.centerX.equalTo(self);
        }];
        self.lcdAspectConstraint = [NSLayoutConstraint constraintWithItem:self.lcdView
                                                                 attribute:NSLayoutAttributeWidth
                                                                 relatedBy:NSLayoutRelationEqual
                                                                    toItem:self.lcdView
                                                                 attribute:NSLayoutAttributeHeight
                                                                multiplier:LWLcdAspectForMachine(self.machine)
                                                                  constant:0.0];
        self.lcdAspectConstraint.active = YES;
        self.lcdHeightConstraint = [self lw_heightConstraintForView:self.lcdView];

        [special lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self);
            make.left.equalTo(self);
            make.top.equalTo(self.lcdView.lw_bottom).offset(kLWKeyboardGap);
        }];
        self.specialHeightConstraint = [self lw_heightConstraintForView:special];

        if (showFunction) {
            [function lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
                make.width.equalTo(self);
                make.left.equalTo(self);
                make.top.equalTo(special.lw_bottom).offset(kLWKeyboardGap);
            }];
            self.functionHeightConstraint = [self lw_heightConstraintForView:function];
        }

        UIView *practicalTopAnchor = showFunction ? (UIView *)function : (UIView *)special;
        [practical lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.equalTo(practicalTopAnchor.lw_bottom).offset(kLWKeyboardGap);
            make.left.right.equalTo(self);
        }];
        self.practicalHeightConstraint = [self lw_heightConstraintForView:practical];
    } else {
        [self addSubview:special];
        [self addSubview:self.lcdView];
        if (showFunction) [self addSubview:function];
        [self addSubview:practical];

        // Top row: special | LCD | function (left to right). When the function
        // area is hidden, special keeps a quarter-width slot and the LCD keeps
        // its half-width slot (5pt after special) so the layout does not jump.
        [special lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.left.top.equalTo(self);
            if (showFunction) make.width.equalTo(function);
            else make.width.equalTo(self).multipliedBy(0.25);
            make.height.equalTo(self.lcdView);
        }];
        CGFloat invAspect = 1.0 / LWLcdAspectForMachine(self.machine);
        [self.lcdView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self).multipliedBy(0.5);
            make.height.equalTo(self.lcdView.lw_width).multipliedBy(invAspect);
            make.left.equalTo(special.lw_right).offset(5.0);
            make.top.equalTo(self);
        }];
        if (showFunction) {
            [function lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
                make.left.equalTo(self.lcdView.lw_right).offset(5.0);
                make.top.right.equalTo(self);
                make.height.equalTo(self.lcdView);
            }];
        }
        [practical lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.equalTo(self.lcdView.lw_bottom).offset(5.0);
            make.left.right.bottom.equalTo(self);
        }];
    }
}

- (void)setHidesFunctionArea:(BOOL)hidesFunctionArea {
    if (self.hidesFunctionArea == hidesFunctionArea) return;
    [super setHidesFunctionArea:hidesFunctionArea];
    // Rebuild the active layout when the value changes after initialization
    // (e.g. once the 4980 core reports whether its .gam actually loaded).
    [self applyLayoutForStyle:self.style];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updatePortraitMetricsIfNeeded];
}

/// Recompute the clamped row height from the real bounds.  Bounds are not
/// final in viewDidLoad/init, so this runs from layoutSubviews and whenever
/// the style changes.  Results are cached by bounds to avoid a layout loop.
- (void)updatePortraitMetricsIfNeeded {
    if (self.style != LWScreenStylePortrait || !self.lcdHeightConstraint) {
        return;
    }
    CGSize size = self.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0 || CGSizeEqualToSize(size, self.lastMetricSize)) {
        return;
    }
    self.lastMetricSize = size;

    CGFloat specialRows = MAX((CGFloat)self.portraitKeys.special.rowCount, 1.0);
    BOOL showFunction = !self.hidesFunctionArea;
    CGFloat functionRows = showFunction ? MAX((CGFloat)self.portraitKeys.function.rowCount, 1.0) : 0.0;
    CGFloat practicalRows = MAX((CGFloat)self.portraitKeys.practical.rowCount, 1.0);
    CGFloat totalRows = specialRows + functionRows + practicalRows;

    // Height left for the keys after an ideal full-width LCD (2:1).  Clamp the
    // shared row height so small screens stay tappable and tall screens don't
    // grow giant keys — any surplus becomes a bottom margin.
    CGFloat gaps = (showFunction ? 3.0 : 2.0) * kLWKeyboardGap;
    CGFloat idealLcdHeight = size.width / LWLcdAspectForMachine(self.machine);
    CGFloat idealRowHeight = (size.height - idealLcdHeight - gaps) / totalRows;
    CGFloat rowHeight = MIN(MAX(idealRowHeight, kLWKeyRowMinHeight), kLWKeyRowMaxHeight);
    CGFloat keysHeight = rowHeight * totalRows;

    // Give the LCD whatever is left, never more than full-width 2:1.  If the
    // clamped keys need more room than that, the LCD shrinks proportionally
    // (aspect constraint keeps 2:1, centre X leaves equal side margins).
    CGFloat lcdHeight = MIN(idealLcdHeight, size.height - keysHeight - gaps);
    lcdHeight = MAX(lcdHeight, 0.0);

    self.lcdHeightConstraint.constant = lcdHeight;
    self.specialHeightConstraint.constant = rowHeight * specialRows;
    if (self.functionHeightConstraint) {
        self.functionHeightConstraint.constant = rowHeight * functionRows;
    }
    self.practicalHeightConstraint.constant = rowHeight * practicalRows;
}

- (void)setStyle:(LWScreenStyle)style {
    if (_style == style) {
        return;
    }
    _style = style;
    // Both keyboard sets were built once in setupViewWithStyle:; only the
    // constraint layout changes here.
    [self applyLayoutForStyle:style];
    [self setNeedsLayout];
}

@end
