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

@interface LWGridKeyboardView ()

@property (nonatomic, strong) UIStackView *vStackView;

@end

@implementation LWGridKeyboardView

// Keys are laid out in UIStackViews with a 3pt gap.  A tap that lands in a gap
// (or exactly on an outer edge) hits the stack view / this container rather
// than a button, so it appears "dead".  Route such taps to the nearest button.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if ([hit isKindOfClass:[UIButton class]]) {
        return hit;  // normal case: tap landed on a button
    }
    // Find the closest button center inside this keyboard.
    UIButton *nearest = nil;
    CGFloat best = CGFLOAT_MAX;
    for (UIView *hStack in self.vStackView.arrangedSubviews) {
        for (UIView *sub in hStack.subviews) {
            if (![sub isKindOfClass:[UIButton class]]) continue;
            CGRect r = [self convertRect:sub.bounds fromView:sub];
            if (!CGRectContainsPoint(CGRectInset(self.bounds, -8.0, -8.0), point)) continue;
            CGFloat cx = CGRectGetMidX(r), cy = CGRectGetMidY(r);
            CGFloat d = hypot(point.x - cx, point.y - cy);
            if (d < best) { best = d; nearest = (UIButton *)sub; }
        }
    }
    // Only redirect when the tap is close to a key (within ~30pt of its
    // center), so taps on genuinely empty areas still pass through.
    if (best < 30.0) return nearest;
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
        self.vStackView.spacing = 3.0;

        for (NSMutableArray *cols in rows) {
            UIStackView *hStackView = [[UIStackView alloc] initWithFrame:CGRectZero];
            hStackView.axis = UILayoutConstraintAxisHorizontal;
            hStackView.distribution = UIStackViewDistributionFillEqually;
            hStackView.alignment = UIStackViewAlignmentFill;
            hStackView.spacing = 3.0;
            for (LWKeyItem *keyItem in cols) {
                UIButton *btn = [[UIButton alloc] initWithFrame:CGRectZero];
                [btn setupStyle:keyItem.buttonStyle];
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
