//
//  LWRealMachineDisplayViewController.h
//  NC1020
//
//  “真机显示”模式：显示 NC1020.png / NC3000.png / BBK4980.png，在图片的
//  LCD 区域叠加真正的 LCD 输出，并让图片上的按键可点击、触发对应模拟器按键。
//

#import <UIKit/UIKit.h>

@class LWWQXArchive;

@interface LWRealMachineDisplayViewController : UIViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive;

@end
