//
//  UIButton+LW.m
//  NC1020
//
//  Created by lw0717 on 2024/4/15.
//  Copyright © 2024 lw0717. All rights reserved.
//

#import "UIButton+LW.h"
#import "UIColor+LW.h"
#import "UIImage+LW.h"

static UIColor *LWDynamicColor(NSUInteger lightRGB, NSUInteger darkRGB) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traitCollection) {
        NSUInteger rgb = (traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark) ? darkRGB : lightRGB;
        return [UIColor colorWithRGB:rgb];
    }];
}

@implementation UIButton (LW)

- (void)setupStyle:(LWKeyButtonStyle)style {
    [self setupStyle:style highlighted:NO];
}

- (void)setupStyle:(LWKeyButtonStyle)style highlighted:(BOOL)highlighted {
    UIColor *normalColor = LWDynamicColor(0x404040, 0x3A3A3C);
    UIFont *labelFont = [UIFont systemFontOfSize:12.0f];

    switch (style) {
        case kWQXKeyButtonNormal:
            break;
        case kWQXKeyButtonFunction:
        case kWQXKeyButtonPrimary:
            normalColor = LWDynamicColor(0x5D5D5D, 0x505050);
            labelFont = [UIFont fontWithName:@"Arial-BoldMT" size:12.0f];
            break;
        case kWQXKeyButtonNumber:
            normalColor = LWDynamicColor(0x737E92, 0x4A5568);
            break;
        case kWQXKeyButtonSystem:
            normalColor = LWDynamicColor(0x574B3A, 0x4A4032);
            break;
    }

    // UIView updates dynamic backgroundColor automatically on trait changes,
    // so the keyboard follows light/dark mode without recreating buttons.
    self.backgroundColor = highlighted
        ? LWDynamicColor(0xFFA800, 0xFFC233)
        : normalColor;

    [self setTitleColor:LWDynamicColor(0xC5C5C5, 0xF2F2F7) forState:UIControlStateNormal];
    [self setTitleColor:[UIColor blackColor] forState:UIControlStateHighlighted];
    self.titleLabel.font = labelFont;
}

- (void)setupOrigin:(CGPoint)origin andRadius:(CGFloat)radius {

    CGRect rect = CGRectMake(origin.x, origin.y, radius * 2, radius * 2);
    self.frame = rect;

    self.layer.cornerRadius = radius;
    self.alpha = 0.3f;

    [self setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
}

@end
