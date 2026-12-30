//
//  LWDisplaySettings.m
//  Boxes
//

#import "LWDisplaySettings.h"
#import <math.h>

NSNotificationName const LWLCDRenderModeDidChangeNotification = @"LWLCDRenderModeDidChangeNotification";
NSNotificationName const LWGmudLCDScaleDidChangeNotification = @"LWGmudLCDScaleDidChangeNotification";
NSNotificationName const LWGmudLCDDoubleTapDidChangeNotification = @"LWGmudLCDDoubleTapDidChangeNotification";

CGFloat const LWGMUDMinLCDScale = 0.5;
CGFloat const LWGMUDMaxLCDScale = 1.0;
CGFloat const LWGMUDLCDScaleStep = 0.1;

static NSString * const LWLCDRenderModeUserDefaultsKey = @"LWLCDRenderMode";
static NSString * const LWGmudLCDScaleUserDefaultsKey = @"LWGmudLCDScale";
static NSString * const LWGmudLCDDoubleTapUserDefaultsKey = @"LWGmudLCDDoubleTapEnabled";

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
        id storedScale = [defaults objectForKey:LWGmudLCDScaleUserDefaultsKey];
        CGFloat scale = ([storedScale respondsToSelector:@selector(doubleValue)])
            ? (CGFloat)[storedScale doubleValue] : LWGMUDMaxLCDScale;
        _gmudLCDScale = [self.class clampedGmudLCDScale:scale];
        id storedDoubleTap = [defaults objectForKey:LWGmudLCDDoubleTapUserDefaultsKey];
        _gmudLCDDoubleTapEnabled = (storedDoubleTap == nil)
            ? YES
            : [storedDoubleTap respondsToSelector:@selector(boolValue)] && [storedDoubleTap boolValue];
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

- (void)setGmudLCDScale:(CGFloat)scale {
    CGFloat clamped = [self.class clampedGmudLCDScale:scale];
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setGmudLCDScale:clamped];
        });
        return;
    }
    if (fabs(_gmudLCDScale - clamped) < 0.001) {
        return;
    }
    _gmudLCDScale = clamped;
    [NSUserDefaults.standardUserDefaults setDouble:clamped forKey:LWGmudLCDScaleUserDefaultsKey];
    [NSUserDefaults.standardUserDefaults synchronize];
    [NSNotificationCenter.defaultCenter postNotificationName:LWGmudLCDScaleDidChangeNotification
                                                    object:self];
}

- (void)setGmudLCDDoubleTapEnabled:(BOOL)enabled {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setGmudLCDDoubleTapEnabled:enabled];
        });
        return;
    }
    if (_gmudLCDDoubleTapEnabled == enabled) {
        return;
    }
    _gmudLCDDoubleTapEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:LWGmudLCDDoubleTapUserDefaultsKey];
    [NSUserDefaults.standardUserDefaults synchronize];
    [NSNotificationCenter.defaultCenter postNotificationName:LWGmudLCDDoubleTapDidChangeNotification
                                                    object:self];
}

+ (CGFloat)clampedGmudLCDScale:(CGFloat)scale {
    if (!isfinite(scale)) return LWGMUDMaxLCDScale;
    return MIN(MAX(scale, LWGMUDMinLCDScale), LWGMUDMaxLCDScale);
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
