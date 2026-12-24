//
//  LWWQXScreenView.h
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "LWKeyboardView.h"
#import "LWWQXLCDView.h"
#import "LWWQXArchive.h"

typedef NS_ENUM(NSUInteger, LWScreenStyle) {
    // 竖屏模式
    LWScreenStylePortrait,
    // 横屏模式
    LWScreenStyleLandscape,
};

@interface LWWQXScreenView : UIView <LWKeyboardViewDelegate>

@property (weak, nonatomic) id<LWKeyboardViewDelegate> delegate;

/// NC1020 (default), NC3000, or BK4980.  Set before `setupViewWithStyle:`
/// so subclasses can pick the correct keyboard layout.
@property (nonatomic, assign) LWWQXMachineType machine;

/// When YES, LWWQXDefaultScreenView omits the function keyboard area entirely
/// (BBK4980 with a loaded .gam: its system function keys exit the running game).
/// Changing it after initialization re-runs the active layout.
@property (nonatomic, assign) BOOL hidesFunctionArea;

- (instancetype)initWithFrame:(CGRect)frame delegate:(id<LWKeyboardViewDelegate>)delegate;
- (instancetype)initWithFrame:(CGRect)frame style:(LWScreenStyle)style delegate:(id<LWKeyboardViewDelegate>)delegate;
- (instancetype)initWithFrame:(CGRect)frame style:(LWScreenStyle)style machine:(LWWQXMachineType)machine delegate:(id<LWKeyboardViewDelegate>)delegate;
- (instancetype)initWithFrame:(CGRect)frame style:(LWScreenStyle)style machine:(LWWQXMachineType)machine hidesFunctionArea:(BOOL)hidesFunctionArea delegate:(id<LWKeyboardViewDelegate>)delegate;

- (LWWQXLCDView *)lcdView;

- (void)setupViewWithStyle:(LWScreenStyle)style;

- (void)setStyle:(LWScreenStyle)style;

@end
