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

@interface LWWQXDefaultScreenView ()

@property (nonatomic, assign) LWScreenStyle style;

@property (nonatomic, strong) LWWQXLCDView *lcdView;
// Three keyboard categories, each with its own view class:
//   function  = per-machine keys, landscape left / portrait above
//   special   = emulator-provided keys, landscape right / portrait above
//   practical = the bottom four rows, always below the LCD
@property (nonatomic, strong) LWFunctionKeyboardView *functionKeyboardView;
@property (nonatomic, strong) LWSpecialKeyboardView *specialKeyboardView;
@property (nonatomic, strong) LWPracticalKeyboardView *practicalKeyboardView;

@end

@implementation LWWQXDefaultScreenView

- (void)setupViewWithStyle:(LWScreenStyle)style {
    self.lcdView = [[LWWQXLCDView alloc] initWithFrame:CGRectZero];
    [self rebuildKeyboardViewsForStyle:style];
    [self applyLayoutForStyle:style];
}

// Row layouts differ between portrait and landscape, so rebuild the three
// views when the screen style changes instead of only moving constraints.
- (void)rebuildKeyboardViewsForStyle:(LWScreenStyle)style {
    [self.functionKeyboardView removeFromSuperview];
    [self.specialKeyboardView removeFromSuperview];
    [self.practicalKeyboardView removeFromSuperview];

    BOOL landscape = (style == LWScreenStyleLandscape);
    self.functionKeyboardView = [[LWFunctionKeyboardView alloc] initWithFrame:CGRectZero
                                                                     machine:self.machine
                                                                  landscape:landscape];
    self.functionKeyboardView.delegate = self;

    self.specialKeyboardView = [[LWSpecialKeyboardView alloc] initWithFrame:CGRectZero
                                                                   machine:self.machine
                                                                landscape:landscape];
    self.specialKeyboardView.delegate = self;

    self.practicalKeyboardView = [[LWPracticalKeyboardView alloc] initWithFrame:CGRectZero
                                                                      machine:self.machine];
    self.practicalKeyboardView.delegate = self;
}

- (void)applyLayoutForStyle:(LWScreenStyle)style {
    [self.functionKeyboardView removeFromSuperview];
    [self.specialKeyboardView removeFromSuperview];
    [self.practicalKeyboardView removeFromSuperview];
    [self.lcdView removeFromSuperview];

    if (style == LWScreenStylePortrait) {
        [self addSubview:self.lcdView];
        [self addSubview:self.specialKeyboardView];
        [self addSubview:self.functionKeyboardView];
        [self addSubview:self.practicalKeyboardView];

        // The function + special areas together used to be one view with half
        // the practical keyboard's height.  Keep that budget, split by row
        // count so a view with more rows does not squash the other one.
        CGFloat functionRows = self.functionKeyboardView.rowCount;
        CGFloat specialRows = self.specialKeyboardView.rowCount;
        CGFloat auxRows = MAX(functionRows + specialRows, 1.0);
        CGFloat functionRatio = 0.5 * functionRows / auxRows;
        CGFloat specialRatio = 0.5 * specialRows / auxRows;

        [self.lcdView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self);
            make.height.equalTo(self.lcdView.lw_width).multipliedBy(0.5);
            make.left.equalTo(self);
            make.top.equalTo(self);
        }];
        [self.functionKeyboardView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self);
            make.height.equalTo(self.practicalKeyboardView.lw_height).multipliedBy(functionRatio);
            make.left.equalTo(self);
            make.top.equalTo(self.specialKeyboardView.lw_bottom).offset(5.0);
        }];
        [self.specialKeyboardView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self);
            make.height.equalTo(self.practicalKeyboardView.lw_height).multipliedBy(specialRatio);
            make.left.equalTo(self);
            make.top.equalTo(self.lcdView.lw_bottom).offset(5.0);
        }];
        [self.practicalKeyboardView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.equalTo(self.functionKeyboardView.lw_bottom).offset(5.0);
            make.left.right.bottom.equalTo(self);
        }];
    } else {
        [self addSubview:self.specialKeyboardView];
        [self addSubview:self.lcdView];
        [self addSubview:self.functionKeyboardView];
        [self addSubview:self.practicalKeyboardView];

        // Top row: special | LCD | function (left to right).
        [self.specialKeyboardView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.left.top.equalTo(self);
            make.width.equalTo(self.functionKeyboardView);
            make.height.equalTo(self.lcdView);
        }];
        [self.lcdView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(self).multipliedBy(0.5);
            make.height.equalTo(self.lcdView.lw_width).multipliedBy(0.5);
            make.left.equalTo(self.specialKeyboardView.lw_right).offset(5.0);
            make.top.equalTo(self);
        }];
        [self.functionKeyboardView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.left.equalTo(self.lcdView.lw_right).offset(5.0);
            make.top.right.equalTo(self);
            make.height.equalTo(self.lcdView);
        }];
        [self.practicalKeyboardView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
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
    [self rebuildKeyboardViewsForStyle:style];
    [self applyLayoutForStyle:style];
}

@end
