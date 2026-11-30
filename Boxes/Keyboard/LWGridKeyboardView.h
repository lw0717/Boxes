//
//  WQXGridKeyboardView.h
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWKeyboardView.h"

@interface LWGridKeyboardView : LWKeyboardView
- (instancetype)initWithFrame:(CGRect)frame andRows:(NSMutableArray *)rows;

/// Number of key rows, used by the screen view to size stacked areas.
@property (nonatomic, readonly) NSUInteger rowCount;
@end
