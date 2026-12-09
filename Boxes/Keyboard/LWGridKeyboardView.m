//
//  WQXGridKeyboardView.m
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWGridKeyboardView.h"
#import "LWKeyItem.h"
#import "UIButton+LW.h"
#import "LWAutolayout.h"

// Grid keys need to switch their background on highlight.  A category cannot
// override -setHighlighted:, so use a tiny subclass that re-applies the style.
@interface LWGridKeyButton : UIButton
@property (nonatomic, assign) LWKeyButtonStyle keyStyle;
@end

@implementation LWGridKeyButton
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [self setupStyle:self.keyStyle highlighted:highlighted];
}
@end

@interface LWGridKeyboardView ()

@property (nonatomic, strong) UIStackView *vStackView;

@end

static const CGFloat kGridKeySpacing = 3.0;

@implementation LWGridKeyboardView

// Stack spacing leaves 3pt gaps that would otherwise be dead taps.  Expand
// each button's hit rect by half the gap so neighbours meet exactly, without
// guessing a "nearest key" from its center (which could pick the wrong key).
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if ([hit isKindOfClass:[UIButton class]] || !CGRectContainsPoint(self.bounds, point)) {
        return hit;
    }
    for (UIStackView *hStack in self.vStackView.arrangedSubviews) {
        for (UIView *sub in hStack.subviews) {
            if (![sub isKindOfClass:[UIButton class]]) continue;
            CGRect buttonRect = [hStack convertRect:sub.frame toView:self];
            CGRect hitRect = CGRectInset(buttonRect, -kGridKeySpacing / 2.0, -kGridKeySpacing / 2.0);
            if (CGRectContainsPoint(hitRect, point)) return sub;
        }
    }
    return hit;
}

- (NSUInteger)rowCount {
    return self.vStackView.arrangedSubviews.count;
}

- (instancetype)initWithFrame:(CGRect)frame andRows:(NSMutableArray *)rows {
    if (self = [super initWithFrame:frame]) {
        self.vStackView = [[UIStackView alloc] initWithFrame:CGRectZero];
        self.vStackView.axis = UILayoutConstraintAxisVertical;
        self.vStackView.distribution = UIStackViewDistributionFillEqually;
        self.vStackView.alignment = UIStackViewAlignmentFill;
        self.vStackView.spacing = kGridKeySpacing;

        for (NSMutableArray *cols in rows) {
            UIStackView *hStackView = [[UIStackView alloc] initWithFrame:CGRectZero];
            hStackView.axis = UILayoutConstraintAxisHorizontal;
            hStackView.distribution = UIStackViewDistributionFillEqually;
            hStackView.alignment = UIStackViewAlignmentFill;
            hStackView.spacing = kGridKeySpacing;
            for (LWKeyItem *keyItem in cols) {
                LWGridKeyButton *btn = [LWGridKeyButton buttonWithType:UIButtonTypeCustom];
                btn.keyStyle = keyItem.buttonStyle;
                [btn setupStyle:keyItem.buttonStyle highlighted:NO];
                [btn setTitle:keyItem.title forState:UIControlStateNormal];
                [btn setTag:keyItem.keyCode];
                [btn addTarget:self action:@selector(didButtonTouchDown:) forControlEvents:UIControlEventTouchDown];
                [btn addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpInside];
                [btn addTarget:self action:@selector(didButtonTouchUp:) forControlEvents:UIControlEventTouchUpOutside];
                [hStackView addArrangedSubview:btn];
            }
            [self.vStackView addArrangedSubview:hStackView];
        }
        [self addSubview:self.vStackView];
        [self.vStackView lw_makeConstraints:^(LWConstraintMaker * _Nonnull make) {
            make.top.bottom.left.right.equalTo(self);
        }];
    }
    return self;
}

@end
