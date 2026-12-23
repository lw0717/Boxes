//
//  LWDisplaySettings.h
//  Boxes
//
//  App-wide LCD rendering preference, persisted in NSUserDefaults.
//

#import <Foundation/Foundation.h>
#import "LWWQXLCDRenderer.h"

FOUNDATION_EXPORT NSNotificationName const LWLCDRenderModeDidChangeNotification;

@interface LWDisplaySettings : NSObject

+ (instancetype)sharedManager;

@property (nonatomic, assign, readonly) LWLCDRenderMode renderMode;

- (void)setRenderMode:(LWLCDRenderMode)mode;

+ (NSString *)titleForMode:(LWLCDRenderMode)mode;
+ (NSString *)detailForMode:(LWLCDRenderMode)mode;

@end
