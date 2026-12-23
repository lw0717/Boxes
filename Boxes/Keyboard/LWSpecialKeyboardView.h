//
//  LWSpecialKeyboardView.h
//  NC1020
//
//  特殊按钮区：电源 - 保存 - 读档 - 原速 - 加速 - 静音 - 切换。电源按机型送入
//  核心触发关机（NC1020 0x0F / NC3000 0x44 / BBK4980 0x00），其余 6 个为 App
//  级动作，不进入模拟器核心。
//

#import "LWGridKeyboardView.h"

@interface LWSpecialKeyboardView : LWGridKeyboardView

/// 0 = NC1020, 1 = NC3000, 2 = BBK4980.  Landscape puts 电源 on its own row
/// and the other six in a 2-column grid; portrait shows all seven in one row.
- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape;

@end
