//
//  LWThemeManager.h
//  Boxes
//
//  Manages the app-wide appearance: system / light / dark.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LWThemeMode) {
    LWThemeModeSystem = 0,
    LWThemeModeLight = 1,
    LWThemeModeDark = 2,
};

/// Posted on the main thread whenever the user picks a different theme mode.
FOUNDATION_EXPORT NSNotificationName const LWThemeDidChangeNotification;

@interface LWThemeManager : NSObject

@property (nonatomic, readonly) LWThemeMode mode;

+ (instancetype)sharedManager;

/// Persists the choice, updates every window, then posts LWThemeDidChangeNotification.
- (void)setMode:(LWThemeMode)mode;

/// Applies the current mode to a single window (used when a scene creates one).
- (void)applyToWindow:(UIWindow *)window;

/// Applies the current mode to all windows of all connected scenes.
- (void)applyToAllWindows;

+ (NSString *)titleForMode:(LWThemeMode)mode;

@end

NS_ASSUME_NONNULL_END
