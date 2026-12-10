//
//  LWWQXPoolFilePickerViewController.h
//  nc1020
//
//  Picks an already-imported firmware file from the global ROM pool for one
//  firmware slot of an archive being added/edited.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class LWWQXPoolFilePickerViewController;

@protocol LWWQXPoolFilePickerDelegate <NSObject>
/// User picked a pool file.  `poolName` is the file name inside the pool.
- (void)poolFilePicker:(LWWQXPoolFilePickerViewController *)picker didPickPoolName:(NSString *)poolName;
/// User chose to import from the system file picker instead.
- (void)poolFilePickerDidRequestSystemFiles:(LWWQXPoolFilePickerViewController *)picker;
@end

@interface LWWQXPoolFilePickerViewController : UIViewController

/// `slot` is one of the LWWQXRomSlot* constants; `machine` is 0/1.
- (instancetype)initWithSlot:(NSString *)slot machine:(NSInteger)machine delegate:(id<LWWQXPoolFilePickerDelegate>)delegate;

@end

NS_ASSUME_NONNULL_END
