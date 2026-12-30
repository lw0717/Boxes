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
#import "LWWQXMachineBackend.h"

static CGFloat const LWGMUDStackSpacing = 4.0;
static CGFloat const LWGMUDPanelInset = 10.0;
static CGFloat const LWGMUDLeftPanelWidthFactor = 0.32;
static CGFloat const LWGMUDRightPanelWidthFactor = 0.24;
static CGFloat const LWGMUDMinSupportedScreenWidth = 320.0;
static CGFloat const LWGMUDButtonBaseFontSize = 16.0;
static CGFloat const LWGMUDMinButtonFontSize = 10.0;
static CGFloat const LWGMUDTextEdgeInset = 6.0;
// Fraction of usable height reserved for the top corner buttons so they never
// collide with the bottom panels, even on unusually wide/short viewports.
static CGFloat const LWGMUDCornerZoneFraction = 0.22;
static CGFloat const LWGMUDCornerPanelGap = 8.0;

/// Fit the title inside a round button of the given width, scaling down on
/// narrow screens with a legibility floor so labels like "PgUp"/"PgDn" clear
/// the curved edges without being truncated.
static CGFloat LWGMUDFontSizeForTitle(NSString *title, CGFloat buttonWidth) {
    CGFloat maxTextWidth = MAX(buttonWidth - LWGMUDTextEdgeInset, 0.0);
    UIFont *font = [UIFont boldSystemFontOfSize:LWGMUDButtonBaseFontSize];
    CGFloat textWidth = [title sizeWithAttributes:@{NSFontAttributeName: font}].width;
    if (textWidth > maxTextWidth && textWidth > 0.0) {
        return MAX(LWGMUDButtonBaseFontSize * (maxTextWidth / textWidth), LWGMUDMinButtonFontSize);
    }
    return LWGMUDButtonBaseFontSize;
}

/// Scale the panel with the keyboard width, but cap the width by the available
/// height so the round gmud_arrow_btn_* backgrounds never stretch into ovals
/// or escape the top edge on unusually wide/short viewports.
static void LWGMUDSetPanelAspectConstraints(UIView *panel, UIView *container,
                                            CGFloat widthFactor, CGFloat heightOverWidth,
                                            CGFloat inset) {
    NSLayoutConstraint *preferredWidth =
        [NSLayoutConstraint constraintWithItem:panel
                                     attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationEqual
                                        toItem:container
                                     attribute:NSLayoutAttributeWidth
                                    multiplier:widthFactor
                                      constant:0.0];
    // Slightly below the required cap so a wide/short viewport can shrink the
    // panel without an unsatisfiable-constraints warning.
    preferredWidth.priority = UILayoutPriorityRequired - 1;
    preferredWidth.active = YES;

    // usableHeight = (1 - cornerFraction) * (container.height - 2*inset) - gap;
    // width <= usableHeight / heightOverWidth keeps panels below the corner row.
    CGFloat remaining = 1.0 - LWGMUDCornerZoneFraction;
    NSLayoutConstraint *widthCap =
        [NSLayoutConstraint constraintWithItem:panel
                                     attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationLessThanOrEqual
                                        toItem:container
                                     attribute:NSLayoutAttributeHeight
                                    multiplier:remaining / heightOverWidth
                                      constant:-(2.0 * inset * remaining + LWGMUDCornerPanelGap) / heightOverWidth];
    widthCap.active = YES;

    NSLayoutConstraint *aspect =
        [NSLayoutConstraint constraintWithItem:panel
                                     attribute:NSLayoutAttributeHeight
                                     relatedBy:NSLayoutRelationEqual
                                        toItem:panel
                                     attribute:NSLayoutAttributeWidth
                                    multiplier:heightOverWidth
                                      constant:0.0];
    // Above UIButton's 750 content compression resistance (its 100pt
    // background image would otherwise force tall oval buttons).
    aspect.active = YES;
}

/// Shared sizing rules for upper-corner round buttons: ~10% of container width,
/// a 44pt tap-target floor, and caps by both the reserved corner zone and the
/// three-button corner row so they stay clear of the panels and of each other.
static NSArray<NSLayoutConstraint *> *LWGMUDCornerButtonSizeConstraints(UIButton *button,
                                                                       UIView *container) {
    button.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *preferredWidth =
        [NSLayoutConstraint constraintWithItem:button
                                     attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationEqual
                                        toItem:container
                                     attribute:NSLayoutAttributeWidth
                                    multiplier:0.10
                                      constant:0.0];
    preferredWidth.priority = UILayoutPriorityRequired - 2;

    NSLayoutConstraint *minWidth =
        [NSLayoutConstraint constraintWithItem:button
                                     attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationGreaterThanOrEqual
                                        toItem:nil
                                     attribute:NSLayoutAttributeNotAnAttribute
                                    multiplier:1.0
                                      constant:44.0];
    minWidth.priority = UILayoutPriorityRequired - 1;

    NSLayoutConstraint *maxWidth =
        [NSLayoutConstraint constraintWithItem:button
                                     attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationLessThanOrEqual
                                        toItem:container
                                     attribute:NSLayoutAttributeHeight
                                    multiplier:LWGMUDCornerZoneFraction
                                      constant:-2.0 * LWGMUDPanelInset * LWGMUDCornerZoneFraction];

    // Three equal-width corner buttons (电源 - 存/读 on the left, 切换 on the
    // right) plus two insets and two gaps must fit on one row.  A required cap
    // lets the 44pt floor yield deterministically on narrow viewports instead
    // of leaving the widths ambiguous.
    NSLayoutConstraint *rowCap =
        [NSLayoutConstraint constraintWithItem:button
                                     attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationLessThanOrEqual
                                        toItem:container
                                     attribute:NSLayoutAttributeWidth
                                    multiplier:1.0 / 3.0
                                      constant:-(2.0 * LWGMUDPanelInset + 2.0 * LWGMUDCornerPanelGap) / 3.0];

    NSLayoutConstraint *aspect =
        [NSLayoutConstraint constraintWithItem:button
                                     attribute:NSLayoutAttributeHeight
                                     relatedBy:NSLayoutRelationEqual
                                        toItem:button
                                     attribute:NSLayoutAttributeWidth
                                    multiplier:1.0
                                      constant:0.0];
    return @[preferredWidth, minWidth, maxWidth, rowCap, aspect];
}

@interface LWGMUDKeyboardView ()
@property (nonatomic, assign, readwrite) LWWQXMachineType machine;
@property (nonatomic, strong) NSMutableArray<UIButton *> *lw_buttons;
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
    return [[keyboardClass alloc] initWithFrame:frame machine:machine];
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame machine:LWWQXMachineTypeNC1020];
}

- (instancetype)initWithFrame:(CGRect)frame machine:(LWWQXMachineType)machine {
    if (self = [super initWithFrame:frame]) {
        _machine = machine;
        self.backgroundColor = [UIColor clearColor];
        self.lw_buttons = [NSMutableArray array];

        // Right panel: 2x2 in display order from -rightPanelKeyItems.
        NSArray<LWKeyItem *> *items = [self rightPanelKeyItems];
        NSAssert(items.count <= 4, @"GMUD right panel supports at most 2x2 keys");
        NSUInteger columns = 2;
        NSUInteger rows = (items.count + columns - 1) / columns;

        // Panels scale with the available area instead of using fixed pixels.
        // Both panels are square so the round gmud_arrow_btn_* images never
        // stretch into ovals; width is capped by the space below the corner row.
        UIView *leftPanel = [[UIView alloc] initWithFrame:CGRectZero];
        UIView *rightPanel = [[UIView alloc] initWithFrame:CGRectZero];
        [self addSubview:leftPanel];
        [self addSubview:rightPanel];
        [leftPanel lw_makeConstraints:^(LWConstraintMaker *make) {
            make.left.equalTo(self).offset(LWGMUDPanelInset);
            make.bottom.equalTo(self).offset(-LWGMUDPanelInset);
        }];
        [rightPanel lw_makeConstraints:^(LWConstraintMaker *make) {
            make.right.equalTo(self).offset(-LWGMUDPanelInset);
            make.bottom.equalTo(self).offset(-LWGMUDPanelInset);
        }];
        LWGMUDSetPanelAspectConstraints(leftPanel, self, LWGMUDLeftPanelWidthFactor, 1.0,
                                        LWGMUDPanelInset);
        LWGMUDSetPanelAspectConstraints(rightPanel, self, LWGMUDRightPanelWidthFactor, 1.0,
                                        LWGMUDPanelInset);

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

        // Upper corners: 电源 - 存/读 side by side on the top-left (away from
        // in-game thumbs), 切换 on the top-right for quick layout switching.
        // 存/读 opens the shared 存档 / 读档 slot list, not save-only.
        UIButton *power = [self lw_buttonWithTitle:@"电源" tag:[self powerKeyCode]];
        power.accessibilityIdentifier = @"gmud.corner.power";
        UIButton *saveLoad = [self lw_buttonWithTitle:@"存/读" tag:kWQXCustomKeyCodeSave];
        // Identifier follows the kWQXCustomKeyCodeSave tag rather than the label.
        saveLoad.accessibilityIdentifier = @"gmud.corner.save";
        UIButton *toggle = [self lw_buttonWithTitle:@"切换" tag:kWQXCustomKeyCodeSwitch];
        toggle.accessibilityIdentifier = @"gmud.corner.switch";
        [self addSubview:power];
        [self addSubview:saveLoad];
        [self addSubview:toggle];

        for (UIButton *button in @[power, saveLoad, toggle]) {
            [NSLayoutConstraint activateConstraints:LWGMUDCornerButtonSizeConstraints(button, self)];
            NSLayoutConstraint *top =
                [NSLayoutConstraint constraintWithItem:button
                                             attribute:NSLayoutAttributeTop
                                             relatedBy:NSLayoutRelationEqual
                                                toItem:self
                                             attribute:NSLayoutAttributeTop
                                            multiplier:1.0
                                              constant:LWGMUDPanelInset];
            top.active = YES;
        }
        NSLayoutConstraint *powerLeft =
            [NSLayoutConstraint constraintWithItem:power
                                         attribute:NSLayoutAttributeLeft
                                         relatedBy:NSLayoutRelationEqual
                                            toItem:self
                                         attribute:NSLayoutAttributeLeft
                                        multiplier:1.0
                                          constant:LWGMUDPanelInset];
        NSLayoutConstraint *saveLoadLeft =
            [NSLayoutConstraint constraintWithItem:saveLoad
                                         attribute:NSLayoutAttributeLeft
                                         relatedBy:NSLayoutRelationEqual
                                            toItem:power
                                         attribute:NSLayoutAttributeRight
                                        multiplier:1.0
                                          constant:LWGMUDCornerPanelGap];
        NSLayoutConstraint *toggleRight =
            [NSLayoutConstraint constraintWithItem:toggle
                                         attribute:NSLayoutAttributeRight
                                         relatedBy:NSLayoutRelationEqual
                                            toItem:self
                                         attribute:NSLayoutAttributeRight
                                        multiplier:1.0
                                          constant:-LWGMUDPanelInset];
        [NSLayoutConstraint activateConstraints:@[powerLeft, saveLoadLeft, toggleRight]];

        for (UIButton *button in self.lw_buttons) {
            [button addTarget:self action:@selector(didButtonTouchDown:) forControlEvents:UIControlEventTouchDown];
            [button addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpInside];
            [button addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpOutside];
        }
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self lw_updateButtonFonts];
}

/// Cell size is only known after Auto Layout, so scale labels to the real
/// button width: 16pt on phones/tablets, smaller on 320pt-class screens.
- (void)lw_updateButtonFonts {
    for (UIButton *button in self.lw_buttons) {
        NSString *title = [button titleForState:UIControlStateNormal];
        if (title.length == 0) continue;
        CGFloat size = LWGMUDFontSizeForTitle(title, CGRectGetWidth(button.bounds));
        if (fabs(button.titleLabel.font.pointSize - size) > 0.1) {
            button.titleLabel.font = [UIFont boldSystemFontOfSize:size];
        }
    }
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
    // Seed with the 320pt-class cell width so the first layout pass already
    // shows a sensible size; -lw_updateButtonFonts refines it once laid out.
    CGFloat narrowCellWidth = (LWGMUDRightPanelWidthFactor * LWGMUDMinSupportedScreenWidth
                               - LWGMUDStackSpacing) / 2.0;
    button.titleLabel.font = [UIFont boldSystemFontOfSize:
        LWGMUDFontSizeForTitle(title, narrowCellWidth)];
    [button setBackgroundImage:[UIImage imageNamed:@"gmud_arrow_btn_normal"] forState:UIControlStateNormal];
    [button setBackgroundImage:[UIImage imageNamed:@"gmud_arrow_btn_highlighted"] forState:UIControlStateHighlighted];
    [self.lw_buttons addObject:button];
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

- (NSInteger)powerKeyCode {
    return [LWWQXMachineBackend powerKeyCodeForMachine:self.machine];
}

- (NSArray<LWKeyItem *> *)directionKeyItems {
    return [LWGMUDKeyboardView defaultDirectionKeyItems];
}

// NC1020 display order: (返回, 飞行) above (确定, 菜单).
// 电源, 存/读 and 切换 live in the upper corners instead of the right panel.
- (NSArray<LWKeyItem *> *)rightPanelKeyItems {
    return @[
        [[LWKeyItem alloc] initWithTitle:@"返回" andKeyCode:0x3B andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"飞行" andKeyCode:0x10 andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"确定" andKeyCode:0x1D andButtonStyle:kWQXKeyButtonNormal],
        [[LWKeyItem alloc] initWithTitle:@"菜单" andKeyCode:0x13 andButtonStyle:kWQXKeyButtonNormal]
    ];
}

@end
