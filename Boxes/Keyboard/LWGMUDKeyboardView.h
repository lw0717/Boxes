//
//  WQXGMUDKeyboardView.h
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWKeyboardView.h"
#import "LWKeyItem.h"

@interface LWGMUDKeyboardView : LWKeyboardView

/// Creates the matching keyboard subclass.  0 = NC1020, 1 = NC3000.
+ (instancetype)keyboardWithMachine:(NSInteger)machine frame:(CGRect)frame;

/// Subclasses override this to supply the six right-hand game keys, in order:
/// enter, back, menu, save, fly, switch.  The base implementation is the
/// NC1020 set, kept so direct -initWithFrame: callers still behave as before.
- (NSArray<LWKeyItem *> *)rightPanelKeyItems;

@end
