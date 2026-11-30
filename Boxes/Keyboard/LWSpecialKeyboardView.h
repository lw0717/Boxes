//
//  LWSpecialKeyboardView.h
//  NC1020
//
//  特殊按钮区：模拟器自身提供的按钮（保存/切换/加速/还原等），
//  不送进模拟器核心。当前键位先沿用旧布局，等用户提供最终清单后再调整。
//

#import "LWGridKeyboardView.h"

@interface LWSpecialKeyboardView : LWGridKeyboardView

/// 0 = NC1020, 1 = NC3000.  `landscape` selects the side-panel row layout.
- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape;

@end
