//
//  LWFunctionKeyboardView.h
//  NC1020
//
//  功能区：每个机型有自己的一组按键。当前键位先沿用旧布局，
//  等用户提供最终清单后再调整。
//

#import "LWGridKeyboardView.h"

@interface LWFunctionKeyboardView : LWGridKeyboardView

/// 0 = NC1020, 1 = NC3000.  `landscape` selects the side-panel row layout.
- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape;

@end
