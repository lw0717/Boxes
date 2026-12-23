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

/// Creates the matching keyboard subclass.  0 = NC1020, 1 = NC3000, 2 = BBK4980.
+ (instancetype)keyboardWithMachine:(NSInteger)machine frame:(CGRect)frame;

/// Subclasses override this to supply the direction keys, in order:
/// up, down, left, right.  The base implementation is the NC1020/NC3000 set.
- (NSArray<LWKeyItem *> *)directionKeyItems;

/// Subclasses override this to supply the right-hand game keys in display
/// order (row-major; 4 or 6 keys).  The base implementation is the NC1020
/// six-key set, kept so direct -initWithFrame: callers still behave as before.
- (NSArray<LWKeyItem *> *)rightPanelKeyItems;

@end
