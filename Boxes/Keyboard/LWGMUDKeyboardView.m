//
//  WQXGMUDKeyboardView.m
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWGMUDKeyboardView.h"
#import "LWGMUDNC1020KeyboardView.h"
#import "LWGMUDBBK4980KeyboardView.h"
#import "UIButton+LW.h"
#import <QuartzCore/QuartzCore.h>
#import "LWAutolayout.h"
#import "LWWQXArchive.h"

static CGFloat const LWGMUDStackSpacing = 4.0;
static CGFloat const LWGMUDRightPanel3ColWidthFactor = 0.34;
static CGFloat const LWGMUDRightPanel2ColWidthFactor = 0.22;
static CGFloat const LWGMUDMinSupportedScreenWidth = 320.0;
static CGFloat const LWGMUDMinButtonFontSize = 10.0;

// Narrowest 3x2 cell on a 320pt screen (~33.6pt); leave extra room so longer
// Latin labels like "PgUp"/"PgDn" also clear the round button's curved edges.
static CGFloat LWGMUDSafeCellTextWidth(void) {
    CGFloat cellWidth = (LWGMUDRightPanel3ColWidthFactor * LWGMUDMinSupportedScreenWidth
                         - 2.0 * LWGMUDStackSpacing) / 3.0;
    return cellWidth - 5.0;
}

@interface LWGMUDKeyboardView ()
- (UIStackView *)lw_horizontalStack;
- (UIStackView *)lw_verticalStack;
- (UIView *)lw_spacer;
- (UIButton *)lw_buttonWithTitle:(NSString *)title tag:(NSInteger)tag;
@end

@implementation LWGMUDKeyboardView

+ (instancetype)keyboardWithMachine:(LWWQXMachineType)machine frame:(CGRect)frame {
    // NC1020 and NC3000 share the same GMUD layout (0x3B/0x10/0x1D/0x13 map
    // to real keys on both machines); BBK4980 uses its own keycode enum.
    Class keyboardClass = (machine == LWWQXMachineTypeBK4980)
        ? [LWGMUDBBK4980KeyboardView class]
        : [LWGMUDNC1020KeyboardView class];
    return [[keyboardClass alloc] initWithFrame:frame];
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = [UIColor clearColor];
        NSMutableArray<UIButton *> *buttons = [NSMutableArray array];

        // Right panel: 3x2 for six keys, 2x2 for four keys, in display order
        // from -rightPanelKeyItems so no empty placeholder buttons are created.
        NSArray<LWKeyItem *> *items = [self rightPanelKeyItems];
        NSUInteger columns = (items.count > 4) ? 3 : 2;
        NSUInteger rows = (items.count + columns - 1) / columns;

        // Panels scale with the available area instead of using fixed pixels.
        // Keep right-panel cells close to square so the round gmud_arrow_btn_*
        // images never stretch into obvious ovals: 3x2 -> 0.34 x 0.62
        // (~1.06 width/height ratio), 2x2 -> 0.22 x 0.22 (exact squares).
        CGFloat rightWidthFactor = (columns == 3)
            ? LWGMUDRightPanel3ColWidthFactor : LWGMUDRightPanel2ColWidthFactor;
        CGFloat rightHeightFactor = (columns == 3) ? 0.62 : 1.0;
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
            make.width.equalTo(self).multipliedBy(rightWidthFactor);
            make.height.equalTo(rightPanel.lw_width).multipliedBy(rightHeightFactor);
        }];

        // Left D-pad: 3x3 grid, centre cell empty.
        NSArray<LWKeyItem *> *dirItems = [self directionKeyItems];
        if (dirItems.count != 4) {
            NSAssert(NO, @"GMUD D-pad needs four direction items");
            dirItems = [LWGMUDKeyboardView defaultDirectionKeyItems];
        }
        LWKeyItem *upItem = dirItems[0];
        LWKeyItem *downItem = dirItems[1];
        LWKeyItem *leftItem = dirItems[2];
        LWKeyItem *rightItem = dirItems[3];
        UIStackView *leftGrid = [self lw_verticalStack];
        UIStackView *topRow = [self lw_horizontalStack];
        [topRow addArrangedSubview:[self lw_spacer]];
        UIButton *up = [self lw_buttonWithTitle:upItem.title tag:upItem.keyCode];
        [topRow addArrangedSubview:up];
        [topRow addArrangedSubview:[self lw_spacer]];
        UIStackView *midRow = [self lw_horizontalStack];
        UIButton *left = [self lw_buttonWithTitle:leftItem.title tag:leftItem.keyCode];
        [midRow addArrangedSubview:left];
        [midRow addArrangedSubview:[self lw_spacer]];
        UIButton *right = [self lw_buttonWithTitle:rightItem.title tag:rightItem.keyCode];
        [midRow addArrangedSubview:right];
        UIStackView *bottomRow = [self lw_horizontalStack];
        [bottomRow addArrangedSubview:[self lw_spacer]];
        UIButton *down = [self lw_buttonWithTitle:downItem.title tag:downItem.keyCode];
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

        UIStackView *rightGrid = [self lw_verticalStack];
        for (NSUInteger row = 0; row < rows; ++row) {
            UIStackView *hStack = [self lw_horizontalStack];
            for (NSUInteger col = 0; col < columns; ++col) {
                NSUInteger index = row * columns + col;
                if (index < items.count) {
                    LWKeyItem *item = items[index];
                    UIButton *button = [self lw_buttonWithTitle:item.title tag:item.keyCode];
                    [hStack addArrangedSubview:button];
                    [buttons addObject:button];
                } else {
                    [hStack addArrangedSubview:[self lw_spacer]];
                }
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
    stack.spacing = LWGMUDStackSpacing;
    return stack;
}

- (UIStackView *)lw_verticalStack {
    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectZero];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = LWGMUDStackSpacing;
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
    // Longer Latin labels such as "PgUp"/"PgDn" (~37pt at 14pt bold) would
    // overflow a narrow 3x2 cell, so scale down with a legibility floor.
    UIFont *font = [UIFont boldSystemFontOfSize:14.0f];
    CGFloat textWidth = [title sizeWithAttributes:@{NSFontAttributeName: font}].width;
    CGFloat maxTextWidth = LWGMUDSafeCellTextWidth();
    if (textWidth > maxTextWidth) {
        CGFloat scaledSize = MAX(14.0f * (maxTextWidth / textWidth), LWGMUDMinButtonFontSize);
        font = [UIFont boldSystemFontOfSize:scaledSize];
    }
    button.titleLabel.font = font;
    [button setBackgroundImage:[UIImage imageNamed:@"gmud_arrow_btn_normal"] forState:UIControlStateNormal];
    [button setBackgroundImage:[UIImage imageNamed:@"gmud_arrow_btn_highlighted"] forState:UIControlStateHighlighted];
    return button;
}

+ (NSArray<LWKeyItem *> *)defaultDirectionKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"上" andKeyCode:0x1A andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"下" andKeyCode:0x1B andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"左" andKeyCode:0x3F andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"右" andKeyCode:0x1F andButtonStyle:kWQXKeyButtonNormal]
    ];
}

- (NSArray<LWKeyItem *> *)directionKeyItems {
    return [LWGMUDKeyboardView defaultDirectionKeyItems];
}

// NC1020 display order: (返回, 飞行, 切换) above (确定, 菜单, 保存).
- (NSArray<LWKeyItem *> *)rightPanelKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"返回" andKeyCode:0x3B andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"飞行" andKeyCode:0x10 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"切换" andKeyCode:kWQXCustomKeyCodeSwitch andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"确定" andKeyCode:0x1D andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"菜单" andKeyCode:0x13 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"保存" andKeyCode:kWQXCustomKeyCodeSave andButtonStyle:kWQXKeyButtonNormal]
    ];
}

@end
