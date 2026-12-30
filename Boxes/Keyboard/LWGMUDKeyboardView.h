//
//  WQXGMUDKeyboardView.h
//  NC1020
//
//  Created by rainyx on 15/8/23.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWKeyboardView.h"
#import "LWKeyItem.h"
#import "LWWQXArchive.h"

@interface LWGMUDKeyboardView : LWKeyboardView

/// Creates the matching keyboard subclass for the given machine.
+ (instancetype)keyboardWithMachine:(LWWQXMachineType)machine frame:(CGRect)frame;

/// Designated initializer; machine selects the hardware power keycode.
- (instancetype)initWithFrame:(CGRect)frame machine:(LWWQXMachineType)machine;

@property (nonatomic, assign, readonly) LWWQXMachineType machine;

/// Machine-specific power keycode, from LWWQXMachineBackend powerKeyCodeForMachine:.
- (NSInteger)powerKeyCode;

/// Subclasses override this to supply the direction keys, in order:
/// up, down, left, right.  The base implementation is the NC1020/NC3000 set.
- (NSArray<LWKeyItem *> *)directionKeyItems;

/// Subclasses override this to supply the right-hand 2x2 game keys in display
/// order (row-major, up to 4 keys).  The base implementation is the NC1020 set.
- (NSArray<LWKeyItem *> *)rightPanelKeyItems;

@end
