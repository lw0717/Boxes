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

- (void)applyLayoutForStyle:(LWScreenStyle)style {
    for (LWKeyboardSet *cached in @[self.landscapeKeys, self.portraitKeys]) {
        [cached.function removeFromSuperview];
        [cached.special removeFromSuperview];
        [cached.practical removeFromSuperview];
    }
    [self.lcdView removeFromSuperview];

    LWKeyboardSet *set = (style == LWScreenStylePortrait) ? self.portraitKeys : self.landscapeKeys;
    LWFunctionKeyboardView *function = set.function;
    LWSpecialKeyboardView *special = set.special;
    LWPracticalKeyboardView *practical = set.practical;

    if (style == LWScreenStylePortrait) {
        [self addSubview:self.lcdView];
        [self addSubview:special];
        [self addSubview:function];
        [self addSubview:practical];

        // Every row across the whole keyboard shares one height.  Derive the
        // unit row height from the practical area (which is bottom-anchored),
        // then size function/special as unitHeight * their row count.  This way
        // special + function + practical are all divided into equal-height rows.
        CGFloat practicalRows = MAX((CGFloat)practical.rowCount, 1.0);
        CGFloat functionRatio = (CGFloat)function.rowCount / practicalRows;
        CGFloat specialRatio = (CGFloat)special.rowCount / practicalRows;

        [self.lcdView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self);
            make.height.equalTo(self.lcdView.lw_width).multipliedBy(0.5);
            make.left.equalTo(self);
            make.top.equalTo(self);
        }];
        [function lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self);
            make.height.equalTo(practical.lw_height).multipliedBy(functionRatio);
            make.left.equalTo(self);
            make.top.equalTo(special.lw_bottom).offset(5.0);
        }];
        [special lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self);
            make.height.equalTo(practical.lw_height).multipliedBy(specialRatio);
            make.left.equalTo(self);
            make.top.equalTo(self.lcdView.lw_bottom).offset(5.0);
        }];
        [practical lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.equalTo(function.lw_bottom).offset(5.0);
            make.left.right.bottom.equalTo(self);
        }];
    } else {
        [self addSubview:special];
        [self addSubview:self.lcdView];
        [self addSubview:function];
        [self addSubview:practical];

        // Top row: special | LCD | function (left to right).
        [special lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.left.top.equalTo(self);
            make.width.equalTo(function);
            make.height.equalTo(self.lcdView);
        }];
        [self.lcdView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self).multipliedBy(0.5);
            make.height.equalTo(self.lcdView.lw_width).multipliedBy(0.5);
            make.left.equalTo(special.lw_right).offset(5.0);
            make.top.equalTo(self);
        }];
        [function lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.left.equalTo(self.lcdView.lw_right).offset(5.0);
            make.top.right.equalTo(self);
            make.height.equalTo(self.lcdView);
        }];
        [practical lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.equalTo(self.lcdView.lw_bottom).offset(5.0);
            make.left.right.bottom.equalTo(self);
        }];
    }
}

- (void)setStyle:(LWScreenStyle)style {
    if (_style == style) {
        return;
    }
    _style = style;
    // Both keyboard sets were built once in setupViewWithStyle:; only the
    // constraint layout changes here.
    [self applyLayoutForStyle:style];
}

@end
