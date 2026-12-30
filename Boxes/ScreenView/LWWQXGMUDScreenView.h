//
//  LWWQXGMUDScreenView.h
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXScreenView.h"

@interface LWWQXGMUDScreenView : LWWQXScreenView

/// Top inset reserved for the LCD zoom controls (corner-row centre + half the
/// zoom bar + gap).  The LCD is fitted and centred below this line.
/// Call after layout; before the corner button has a frame it falls back to
/// the static control band.
- (CGFloat)lcdTopSafeInset;

@end
