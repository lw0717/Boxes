//
//  LWWQXGMUDScreenView.h
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXScreenView.h"

@interface LWWQXGMUDScreenView : LWWQXScreenView

/// Top margin of the fitted LCD area.  The zoom bar is an on-demand overlay
/// (double-tap to toggle) so it does not shrink the LCD permanently.
- (CGFloat)lcdTopSafeInset;

@end
