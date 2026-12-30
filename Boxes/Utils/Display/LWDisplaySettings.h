//
//  LWDisplaySettings.h
//  Boxes
//
//  App-wide LCD rendering preference, persisted in NSUserDefaults.
//

#import <Foundation/Foundation.h>
#import "LWWQXLCDRenderer.h"

FOUNDATION_EXPORT NSNotificationName const LWLCDRenderModeDidChangeNotification;
FOUNDATION_EXPORT NSNotificationName const LWGmudLCDScaleDidChangeNotification;
FOUNDATION_EXPORT NSNotificationName const LWGmudLCDDoubleTapDidChangeNotification;

/// Bounds and step for the game (GMUD) LCD zoom control.
FOUNDATION_EXPORT CGFloat const LWGMUDMinLCDScale;
FOUNDATION_EXPORT CGFloat const LWGMUDMaxLCDScale;
FOUNDATION_EXPORT CGFloat const LWGMUDLCDScaleStep;

@interface LWDisplaySettings : NSObject

+ (instancetype)sharedManager;

@property (nonatomic, assign, readonly) LWLCDRenderMode renderMode;

/// Default game (GMUD) LCD size as a fraction of the fitted (aspect-preserving)
/// LCD width, i.e. 100% is the largest LCD that fits without clipping.  In-game
/// +/- adjustments update this value as well.
@property (nonatomic, assign, readonly) CGFloat gmudLCDScale;

/// Whether double-tapping the game LCD toggles the +/- zoom bar.
@property (nonatomic, assign, readonly) BOOL gmudLCDDoubleTapEnabled;

- (void)setRenderMode:(LWLCDRenderMode)mode;
- (void)setGmudLCDScale:(CGFloat)scale;
- (void)setGmudLCDDoubleTapEnabled:(BOOL)enabled;

+ (CGFloat)clampedGmudLCDScale:(CGFloat)scale;
+ (NSString *)titleForMode:(LWLCDRenderMode)mode;
+ (NSString *)detailForMode:(LWLCDRenderMode)mode;

@end
