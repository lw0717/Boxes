//
//  LWWQXPoolFilePickerViewController.h
//  nc1020
//
//  Picks an already-imported firmware file from the global ROM pool for one
//  firmware slot of an archive being added/edited.
//

#import <UIKit/UIKit.h>
#import "LWWQXArchive.h"

NS_ASSUME_NONNULL_BEGIN

@class LWWQXPoolFilePickerViewController;

@protocol LWWQXPoolFilePickerDelegate <NSObject>
/// User picked a pool file.  `poolName` is the file name inside the pool.
- (void)poolFilePicker:(LWWQXPoolFilePickerViewController *)picker didPickPoolName:(NSString *)poolName;
/// User chose to import from the system file picker instead.
- (void)poolFilePickerDidRequestSystemFiles:(LWWQXPoolFilePickerViewController *)picker;
@end

@interface LWWQXPoolFilePickerViewController : UIViewController

/// `slot` is one of the LWWQXRomSlot* constants.
- (instancetype)initWithSlot:(NSString *)slot machine:(LWWQXMachineType)machine delegate:(id<LWWQXPoolFilePickerDelegate>)delegate;

@end

NS_ASSUME_NONNULL_END
