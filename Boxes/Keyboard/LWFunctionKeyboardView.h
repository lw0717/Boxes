//
//  LWFunctionKeyboardView.h
//  NC1020
//
//  功能区：每个机型按实机键位分组。BBK4980 的 ON/OFF 与特殊区"电源"是同一
//  开关，故功能区只放目录-发音，不重复放电源键。
//

#import "LWGridKeyboardView.h"

@interface LWFunctionKeyboardView : LWGridKeyboardView

/// 0 = NC1020, 1 = NC3000, 2 = BBK4980.  `landscape` selects the side-panel row layout.
- (instancetype)initWithFrame:(CGRect)frame machine:(NSInteger)machine landscape:(BOOL)landscape;

@end
