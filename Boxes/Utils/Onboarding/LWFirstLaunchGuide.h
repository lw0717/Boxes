//
//  LWFirstLaunchGuide.h
//  Boxes
//
//  One-time welcome shown only when the library is completely empty.
//

#import <Foundation/Foundation.h>

@interface LWFirstLaunchGuide : NSObject

/// Defaults can be injected so tests do not touch the app's real preferences.
+ (BOOL)needsShowWithArchiveCount:(NSUInteger)archiveCount defaults:(NSUserDefaults *)defaults;
+ (void)markShownInDefaults:(NSUserDefaults *)defaults;
+ (NSString *)message;

@end
