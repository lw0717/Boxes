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

@implementation LWGMUDKeyboardView

+ (instancetype)keyboardWithMachine:(NSInteger)machine frame:(CGRect)frame {
    Class keyboardClass = (machine == 1)
        ? [LWGMUDNC3000KeyboardView class]
        : [LWGMUDNC1020KeyboardView class];
    return [[keyboardClass alloc] initWithFrame:frame];
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        ////////////////////////////////////////////////////////////////////////////////////
        // Creates left buttons.
        ////////////////////////////////////////////////////////////////////////////////////

        CGFloat leftPanelItemWidth = 55.0f;
        CGFloat leftPanelItemGap = -10.0f;
        CGFloat leftPanelMargin = 10.0f;
        CGFloat leftPanelWidth = (leftPanelItemWidth + leftPanelItemGap) * 3 - leftPanelItemGap;
        CGFloat leftPanelItemFullWidth = leftPanelItemWidth + leftPanelItemGap;

        UIView *leftPanel = [[UIView alloc] initWithFrame:CGRectZero];

        UIButton *upButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [upButton setupOrigin:CGPointMake(leftPanelItemFullWidth, 0) andRadius:leftPanelItemWidth/2];
        UIButton *downButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [downButton setupOrigin:CGPointMake(leftPanelItemFullWidth, leftPanelItemFullWidth*2) andRadius:leftPanelItemWidth/2];
        UIButton *leftButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [leftButton setupOrigin:CGPointMake(0, leftPanelItemFullWidth) andRadius:leftPanelItemWidth/2];
        UIButton *rightButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [rightButton setupOrigin:CGPointMake(leftPanelItemFullWidth*2, leftPanelItemFullWidth) andRadius:leftPanelItemWidth/2];

        [upButton setTitle:@"上" forState:UIControlStateNormal];
        [downButton setTitle:@"下" forState:UIControlStateNormal];
        [leftButton setTitle:@"左" forState:UIControlStateNormal];
        [rightButton setTitle:@"右" forState:UIControlStateNormal];

        upButton.tag = 0x1A;
        downButton.tag = 0x1B;
        leftButton.tag = 0x3F;
        rightButton.tag = 0x1F;

        [leftPanel addSubview:upButton];
        [leftPanel addSubview:downButton];
        [leftPanel addSubview:leftButton];
        [leftPanel addSubview:rightButton];

        ////////////////////////////////////////////////////////////////////////////////////
        // Creates right buttons.
        ////////////////////////////////////////////////////////////////////////////////////
        CGFloat rightPanelItemWidth = 50.0f;
        CGFloat rightPanelItemGap = 8.0f;
        CGFloat rightPanelMargin = 10.0f;
        CGFloat rightPanelItemFullWidth = rightPanelItemWidth + rightPanelItemGap;
        CGFloat rightPanelWidth = rightPanelItemFullWidth * 3 + rightPanelItemGap * 3;
        CGFloat rightPanelHeight = rightPanelItemFullWidth * 2 + rightPanelItemGap * 2;
        CGFloat rightPanelLine1Indent = -(rightPanelItemFullWidth/2);
        CGFloat rightPanelItemMarginTop = -10.0f;

        UIView *rightPanel = [[UIView alloc] initWithFrame:CGRectZero];

        // Line 1.
        UIButton *backButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [backButton setupOrigin:CGPointMake(rightPanelItemFullWidth + rightPanelLine1Indent, -rightPanelItemMarginTop * 2)
                      andRadius:rightPanelItemWidth / 2];
        UIButton *flyButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [flyButton setupOrigin:CGPointMake(rightPanelItemFullWidth * 2 + rightPanelLine1Indent, -rightPanelItemMarginTop)
                     andRadius:rightPanelItemWidth / 2];
        UIButton *switchButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [switchButton setupOrigin:CGPointMake(rightPanelItemFullWidth * 3 + rightPanelLine1Indent, 0)
                        andRadius:rightPanelItemWidth / 2];

        UIButton *enterButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [enterButton setupOrigin:CGPointMake(0, rightPanelItemFullWidth - rightPanelItemMarginTop * 2)
                       andRadius:rightPanelItemWidth / 2];
        UIButton *menuButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [menuButton setupOrigin:CGPointMake(rightPanelItemFullWidth, rightPanelItemFullWidth - rightPanelItemMarginTop)
                      andRadius:rightPanelItemWidth / 2];
        UIButton *saveButton = [[UIButton alloc] initWithFrame:CGRectZero];
        [saveButton setupOrigin:CGPointMake(rightPanelItemFullWidth * 2, rightPanelItemFullWidth)
                      andRadius:rightPanelItemWidth / 2];

        NSArray<LWKeyItem *> *items = [self rightPanelKeyItems];
        NSArray<UIButton *> *rightButtons = @[enterButton, backButton, menuButton,
                                              saveButton, flyButton, switchButton];
        NSAssert(items.count == rightButtons.count, @"GMUD right panel needs six key items");
        for (NSUInteger i = 0; i < rightButtons.count && i < items.count; ++i) {
            LWKeyItem *item = items[i];
            UIButton *button = rightButtons[i];
            [button setTitle:item.title forState:UIControlStateNormal];
            button.tag = item.keyCode;
        }

        [rightPanel addSubview:enterButton];
        [rightPanel addSubview:backButton];
        [rightPanel addSubview:menuButton];
        [rightPanel addSubview:saveButton];
        [rightPanel addSubview:flyButton];
        [rightPanel addSubview:switchButton];

        [self addSubview:leftPanel];
        [self addSubview:rightPanel];

        [leftPanel lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(@(leftPanelWidth));
            make.height.equalTo(@(leftPanelWidth));
            make.left.equalTo(self).offset(leftPanelMargin);
            make.bottom.equalTo(self).offset(- leftPanelMargin);
        }];

        [rightPanel lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.width.equalTo(@(rightPanelWidth));
            make.height.equalTo(@(rightPanelHeight));
            make.right.equalTo(self).offset(rightPanelLine1Indent + rightPanelMargin);
            make.bottom.equalTo(self).offset(- rightPanelMargin);
        }];

        ////////////////////////////////////////////////////////////////////////////////////
        // Adds button events.
        ////////////////////////////////////////////////////////////////////////////////////
        UIImage *btnBgNroaml = [UIImage imageNamed:@"gmud_arrow_btn_normal"];
        UIImage *btnBgHighlighted = [UIImage imageNamed:@"gmud_arrow_btn_highlighted"];
        UIFont *labelFont = [UIFont boldSystemFontOfSize:14.0f];
        NSMutableArray *buttons = [[NSMutableArray alloc] init];

        [buttons addObjectsFromArray:leftPanel.subviews];
        [buttons addObjectsFromArray:rightPanel.subviews];

        for (UIButton *button in buttons) {
            [button setBackgroundImage:btnBgNroaml forState:UIControlStateNormal];
            [button setBackgroundImage:btnBgHighlighted forState:UIControlStateHighlighted];
            button.titleLabel.font = labelFont;
            [button addTarget:self action:@selector(didButtonTouchDown:) forControlEvents:UIControlEventTouchDown];
            [button addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpInside];
            [button addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpOutside];
        }

        return self;
    } else {
        return Nil;
    }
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
