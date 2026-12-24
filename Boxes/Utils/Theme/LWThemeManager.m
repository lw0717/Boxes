//
//  LWThemeManager.m
//  Boxes
//

#import "LWThemeManager.h"

NSNotificationName const LWThemeDidChangeNotification = @"LWThemeDidChangeNotification";

static NSString * const LWThemeModeUserDefaultsKey = @"LWThemeMode";

@interface LWThemeManager ()

@property (nonatomic, assign, readwrite) LWThemeMode mode;

@end

@implementation LWThemeManager

+ (instancetype)sharedManager {
    static LWThemeManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    if (self = [super init]) {
        NSInteger stored = [NSUserDefaults.standardUserDefaults integerForKey:LWThemeModeUserDefaultsKey];
        if (stored < LWThemeModeSystem || stored > LWThemeModeDark) {
            stored = LWThemeModeSystem;
        }
        _mode = (LWThemeMode)stored;
    }
    return self;
}

- (void)setMode:(LWThemeMode)mode {
    // applyToAllWindows touches UIKit windows and posts a UI-refresh notification.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setMode:mode];
        });
        return;
    }
    if (_mode == mode) {
        return;
    }
    _mode = mode;

    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:LWThemeModeUserDefaultsKey];
    [NSUserDefaults.standardUserDefaults synchronize];

    [self applyToAllWindows];
    [NSNotificationCenter.defaultCenter postNotificationName:LWThemeDidChangeNotification object:self];
}

- (void)applyToWindow:(UIWindow *)window {
    if (!window) {
        return;
    }
    UIUserInterfaceStyle style = UIUserInterfaceStyleUnspecified;
    switch (self.mode) {
        case LWThemeModeLight:
            style = UIUserInterfaceStyleLight;
            break;
        case LWThemeModeDark:
            style = UIUserInterfaceStyleDark;
            break;
        case LWThemeModeSystem:
            style = UIUserInterfaceStyleUnspecified;
            break;
    }
    // UIUserInterfaceStyleUnspecified means "follow the system appearance".
    window.overrideUserInterfaceStyle = style;
}

- (void)applyToAllWindows {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            [self applyToWindow:window];
        }
    }
}

+ (NSString *)titleForMode:(LWThemeMode)mode {
    switch (mode) {
        case LWThemeModeLight:
            return @"浅色模式";
        case LWThemeModeDark:
            return @"深色模式";
        case LWThemeModeSystem:
            return @"跟随系统";
    }
    return @"跟随系统";
}

@end
