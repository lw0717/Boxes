//
//  LWSpecialKeyboardView.h
//  NC1020
//
//  特殊按钮区：模拟器自身提供的按钮（电源/保存/读档/原速/加速/静音/切换），
//  不送进模拟器核心。顺序为 电源 - 保存 - 读档 - 原速 - 加速 - 静音 - 切换。
//

#import "LWGridKeyboardView.h"

@interface LWSpecialKeyboardView : LWGridKeyboardView

/// 0 = NC1020, 1 = NC3000.  Landscape keeps the old 2-column side-panel layout
/// for both machines.  Portrait shows all seven actions in one row on both
/// iPhone and iPad.
- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape;

@end
