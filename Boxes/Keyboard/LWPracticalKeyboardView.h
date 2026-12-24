//
//  LWPracticalKeyboardView.h
//  NC1020
//
//  实用键盘区：NC1020/NC3000 为 4 行（QWERTY / 方向 / 数字），
//  BBK4980 为 5 行（对应真机第 2-6 行，含数字行与底行功能键）。
//

#import "LWGridKeyboardView.h"
#import "LWWQXArchive.h"

@interface LWPracticalKeyboardView : LWGridKeyboardView

- (instancetype)initWithFrame:(CGRect)frame machine:(LWWQXMachineType)machine;

@end
