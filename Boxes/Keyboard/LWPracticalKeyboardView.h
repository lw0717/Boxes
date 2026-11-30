//
//  LWPracticalKeyboardView.h
//  NC1020
//
//  实用键盘区：当前默认键盘最下面的 4 行（QWERTY / 方向 / 数字）。
//

#import "LWGridKeyboardView.h"

@interface LWPracticalKeyboardView : LWGridKeyboardView

/// 0 = NC1020, 1 = NC3000.
- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine;

@end
