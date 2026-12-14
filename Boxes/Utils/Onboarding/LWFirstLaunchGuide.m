//
//  LWFirstLaunchGuide.m
//  Boxes
//

#import "LWFirstLaunchGuide.h"

static NSString * const LWFirstLaunchGuideShownKey = @"LWDidShowFirstLaunchGuide";

@implementation LWFirstLaunchGuide

+ (BOOL)needsShowWithArchiveCount:(NSUInteger)archiveCount defaults:(NSUserDefaults *)defaults {
    if (archiveCount > 0) return NO;
    if (!defaults) defaults = NSUserDefaults.standardUserDefaults;
    return ![defaults boolForKey:LWFirstLaunchGuideShownKey];
}

+ (void)markShownInDefaults:(NSUserDefaults *)defaults {
    if (!defaults) defaults = NSUserDefaults.standardUserDefaults;
    [defaults setBool:YES forKey:LWFirstLaunchGuideShownKey];
}

+ (NSString *)message {
    return @"欢迎使用电子盒子！先导入固件才能创建模拟器：\n\n"
           @"NC1020：obj_lu.bin（ROM）+ obj_nc1020.fls（FLS）\n"
           @"NC3000：nc3000.nor + nc3000.nand，061.dat 可选（发音）\n\n"
           @"固件只保存在你自己的设备上；相同文件会在 ROM 池中自动去重。";
}

@end
