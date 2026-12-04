//
//  LWSpecialKeyboardView.h
//  NC1020
//
//  特殊按钮区：模拟器自身提供的按钮（电源/保存/还原/加速/切换），
//  不送进模拟器核心。顺序为 电源 - 保存 - 还原 - 加速 - 切换。
//

#import "LWGridKeyboardView.h"

@interface LWSpecialKeyboardView : LWGridKeyboardView

/// 0 = NC1020, 1 = NC3000.  `landscape` selects the side-panel row layout.
- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape;

@end
