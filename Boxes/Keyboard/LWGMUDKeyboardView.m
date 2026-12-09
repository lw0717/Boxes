//
//  WQXGMUDKeyboardView.m
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWGMUDKeyboardView.h"
#import "LWGMUDNC1020KeyboardView.h"
#import "LWGMUDNC3000KeyboardView.h"
#import "UIButton+LW.h"
#import <QuartzCore/QuartzCore.h>
#import "LWAutolayout.h"

@interface LWGMUDKeyboardView ()
- (UIStackView *)lw_horizontalStack;
- (UIStackView *)lw_verticalStack;
- (UIView *)lw_spacer;
- (UIButton *)lw_buttonWithTitle:(NSString *)title tag:(NSInteger)tag;
@end

@implementation LWGMUDKeyboardView

+ (instancetype)keyboardWithMachine:(NSInteger)machine frame:(CGRect)frame {
    Class keyboardClass = (machine == 1)
        ? [LWGMUDNC3000KeyboardView class]
        : [LWGMUDNC1020KeyboardView class];
    return [[keyboardClass alloc] initWithFrame:frame];
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = [UIColor clearColor];
        NSMutableArray<UIButton *> *buttons = [NSMutableArray array];

        // Panels scale with the available area instead of using fixed pixels.
        UIView *leftPanel = [[UIView alloc] initWithFrame:CGRectZero];
        UIView *rightPanel = [[UIView alloc] initWithFrame:CGRectZero];
        [self addSubview:leftPanel];
        [self addSubview:rightPanel];
        [leftPanel lw_makeConstraints:^(LWConstraintMaker *make) {
            make.left.equalTo(self).offset(12.0);
            make.bottom.equalTo(self).offset(-12.0);
            make.width.equalTo(self).multipliedBy(0.28);
            make.height.equalTo(leftPanel.lw_width);
        }];
        [rightPanel lw_makeConstraints:^(LWConstraintMaker *make) {
            make.right.equalTo(self).offset(-12.0);
            make.bottom.equalTo(self).offset(-12.0);
            make.width.equalTo(self).multipliedBy(0.34);
            make.height.equalTo(rightPanel.lw_width).multipliedBy(0.62);
        }];

        // Left D-pad: 3x3 grid, centre cell empty.
        UIStackView *leftGrid = [self lw_verticalStack];
        UIStackView *topRow = [self lw_horizontalStack];
        [topRow addArrangedSubview:[self lw_spacer]];
        UIButton *up = [self lw_buttonWithTitle:@"上" tag:0x1A];
        [topRow addArrangedSubview:up];
        [topRow addArrangedSubview:[self lw_spacer]];
        UIStackView *midRow = [self lw_horizontalStack];
        UIButton *left = [self lw_buttonWithTitle:@"左" tag:0x3F];
        [midRow addArrangedSubview:left];
        [midRow addArrangedSubview:[self lw_spacer]];
        UIButton *right = [self lw_buttonWithTitle:@"右" tag:0x1F];
        [midRow addArrangedSubview:right];
        UIStackView *bottomRow = [self lw_horizontalStack];
        [bottomRow addArrangedSubview:[self lw_spacer]];
        UIButton *down = [self lw_buttonWithTitle:@"下" tag:0x1B];
        [bottomRow addArrangedSubview:down];
        [bottomRow addArrangedSubview:[self lw_spacer]];
        [leftGrid addArrangedSubview:topRow];
        [leftGrid addArrangedSubview:midRow];
        [leftGrid addArrangedSubview:bottomRow];
        [buttons addObjectsFromArray:@[up, down, left, right]];

        [leftPanel addSubview:leftGrid];
        [leftGrid lw_makeConstraints:^(LWConstraintMaker *make) {
            make.top.left.right.bottom.equalTo(leftPanel);
        }];

        // Right panel: 3x2 grid.  Keep the original on-screen order:
        // (back, fly, switch) above (enter, menu, save).
        NSArray<LWKeyItem *> *items = [self rightPanelKeyItems];
        NSArray<NSNumber *> *order = @[@1, @4, @5, @0, @2, @3];
        UIStackView *rightGrid = [self lw_verticalStack];
        for (NSUInteger row = 0; row < 2; ++row) {
            UIStackView *hStack = [self lw_horizontalStack];
            for (NSUInteger col = 0; col < 3; ++col) {
                NSUInteger index = [order[row * 3 + col] unsignedIntegerValue];
                LWKeyItem *item = index < items.count ? items[index] : nil;
                UIButton *button = [self lw_buttonWithTitle:item.title ?: @""
                                                        tag:item.keyCode];
                [hStack addArrangedSubview:button];
                [buttons addObject:button];
            }
            [rightGrid addArrangedSubview:hStack];
        }
        [rightPanel addSubview:rightGrid];
        [rightGrid lw_makeConstraints:^(LWConstraintMaker *make) {
            make.top.left.right.bottom.equalTo(rightPanel);
        }];

        for (UIButton *button in buttons) {
            [button addTarget:self action:@selector(didButtonTouchDown:) forControlEvents:UIControlEventTouchDown];
            [button addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpInside];
            [button addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpOutside];
        }
    }
    return self;
}

- (UIStackView *)lw_horizontalStack {
    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectZero];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 4.0;
    return stack;
}

- (UIStackView *)lw_verticalStack {
    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectZero];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 4.0;
    return stack;
}

- (UIView *)lw_spacer {
    return [[UIView alloc] initWithFrame:CGRectZero];
}

- (UIButton *)lw_buttonWithTitle:(NSString *)title tag:(NSInteger)tag {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tag = tag;
    button.alpha = 0.3f;
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:14.0f];
    [button setBackgroundImage:[UIImage imageNamed:@"gmud_arrow_btn_normal"] forState:UIControlStateNormal];
    [button setBackgroundImage:[UIImage imageNamed:@"gmud_arrow_btn_highlighted"] forState:UIControlStateHighlighted];
    return button;
}

- (NSArray<LWKeyItem *> *)rightPanelKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"确定" andKeyCode:0x1D andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"返回" andKeyCode:0x3B andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"菜单" andKeyCode:0x13 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"飞行" andKeyCode:0x10 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"切换" andKeyCode:kWQXCustomKeyCodeSwitch andButtonStyle:kWQXKeyButtonNormal]
    ];
}

@end
