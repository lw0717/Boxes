//
//  LWWQXStateSlotsViewController.h
//  nc1020
//
//  Snapshot manager shared by every emulator model: one auto-resume slot plus
//  LWWQXManualStateSlotCount manual slots.  Every save/load goes through the
//  backend so machine-specific flash sidecars stay paired with CPU/RAM state.
//

#import <UIKit/UIKit.h>

@class LWWQXArchive;
@class LWWQXMachineBackend;

NS_ASSUME_NONNULL_BEGIN

@interface LWWQXStateSlotsViewController : UIViewController

- (instancetype)initWithArchive:(LWWQXArchive *)archive
                        backend:(LWWQXMachineBackend *)backend NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// Optional "restart machine" action shown at the bottom.  Provided by the
/// virtual-keyboard controller, which owns the reset confirmation flow.
@property (nonatomic, copy, nullable) void (^onResetMachine)(void);

@end

NS_ASSUME_NONNULL_END
