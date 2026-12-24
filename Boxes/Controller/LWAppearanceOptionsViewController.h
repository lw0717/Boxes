//
//  LWAppearanceOptionsViewController.h
//  Boxes
//
//  Single-choice settings page for appearance options (theme / LCD effect).
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LWAppearanceOptionsViewController : UIViewController

- (instancetype)initWithTitle:(NSString *)title
             identifierPrefix:(NSString *)identifierPrefix
                      options:(NSArray<NSString *> *)options
                      details:(nullable NSArray<NSString *> *)details
               selectedIndex:(NSInteger (^)(void))selectedIndex
                   onSelect:(void (^)(NSInteger row))onSelect
        changeNotification:(nullable NSNotificationName)changeNotification NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
