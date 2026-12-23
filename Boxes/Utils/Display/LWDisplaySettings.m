//
//  LWDisplaySettings.m
//  Boxes
//

#import "LWDisplaySettings.h"

NSNotificationName const LWLCDRenderModeDidChangeNotification = @"LWLCDRenderModeDidChangeNotification";

static NSString * const LWLCDRenderModeUserDefaultsKey = @"LWLCDRenderMode";

@interface LWDisplaySettings ()
+ (BOOL)isValidMode:(NSInteger)mode;
@end

@implementation LWDisplaySettings

+ (instancetype)sharedManager {
    static LWDisplaySettings *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    if (self = [super init]) {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        // Nearest-neighbour is the sharpest presentation for 1bpp dot-matrix
        // glyphs; the other modes are opt-in.  `objectForKey:` distinguishes
        // "never set" from explicitly stored 原版像素 (0).
        id storedValue = [defaults objectForKey:LWLCDRenderModeUserDefaultsKey];
        NSInteger stored = ([storedValue respondsToSelector:@selector(integerValue)])
            ? [storedValue integerValue] : LWLCDRenderModePixel;
        _renderMode = [self.class isValidMode:stored] ? (LWLCDRenderMode)stored
                                                      : LWLCDRenderModePixel;
    }
    return self;
}

- (void)setRenderMode:(LWLCDRenderMode)mode {
    if (![self.class isValidMode:mode]) {
        return;
    }
    // Observers update UIKit views synchronously on the posting thread.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setRenderMode:mode];
        });
        return;
    }
    if (_renderMode == mode) {
        return;
    }
    _renderMode = mode;
    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:LWLCDRenderModeUserDefaultsKey];
    [NSUserDefaults.standardUserDefaults synchronize];
    [NSNotificationCenter.defaultCenter postNotificationName:LWLCDRenderModeDidChangeNotification
                                                    object:self];
}

+ (BOOL)isValidMode:(NSInteger)mode {
    return mode == LWLCDRenderModePixel || mode == LWLCDRenderModeScale2x ||
           mode == LWLCDRenderModeScale3x || mode == LWLCDRenderModeMMPX;
}

+ (NSString *)titleForMode:(LWLCDRenderMode)mode {
    switch (mode) {
        case LWLCDRenderModeScale2x:
            return @"边缘锐化 2×2";
        case LWLCDRenderModeScale3x:
            return @"边缘锐化 3×3";
        case LWLCDRenderModeMMPX:
            return @"MMPX 2×";
        case LWLCDRenderModePixel:
        default:
            return @"原版像素";
    }
}

+ (NSString *)detailForMode:(LWLCDRenderMode)mode {
    switch (mode) {
        case LWLCDRenderModeScale2x:
            return @"4 子像素";
        case LWLCDRenderModeScale3x:
            return @"9 子像素";
        case LWLCDRenderModeMMPX:
            return @"字体保方角";
        case LWLCDRenderModePixel:
        default:
            return @"最忠实";
    }
}

@end
