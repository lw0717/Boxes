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

/// Bounds and step for the game (GMUD) LCD zoom control.
FOUNDATION_EXPORT CGFloat const LWGMUDMinLCDScale;
FOUNDATION_EXPORT CGFloat const LWGMUDMaxLCDScale;
FOUNDATION_EXPORT CGFloat const LWGMUDLCDScaleStep;

@interface LWDisplaySettings : NSObject

+ (instancetype)sharedManager;

@property (nonatomic, assign, readonly) LWLCDRenderMode renderMode;

/// Game (GMUD) LCD size as a fraction of the fitted (aspect-preserving) LCD
/// width, i.e. 100% is the largest LCD that fits the viewport without clipping.
@property (nonatomic, assign, readonly) CGFloat gmudLCDScale;

- (void)setRenderMode:(LWLCDRenderMode)mode;
- (void)setGmudLCDScale:(CGFloat)scale;

+ (CGFloat)clampedGmudLCDScale:(CGFloat)scale;
+ (NSString *)titleForMode:(LWLCDRenderMode)mode;
+ (NSString *)detailForMode:(LWLCDRenderMode)mode;

@end
