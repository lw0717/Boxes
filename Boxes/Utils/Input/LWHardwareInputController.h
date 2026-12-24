//
//  LWHardwareInputController.h
//  Boxes
//
//  Bridges physical keyboard presses and GameController buttons into the
//  emulator's existing key down / key up callbacks.  One instance per visible
//  simulator page; the page forwards UIPress events to it and implements the
//  delegate.
//

#import <UIKit/UIKit.h>
#import "LWWQXArchive.h"

@class LWHardwareInputController;

@protocol LWHardwareInputControllerDelegate <NSObject>
- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyDown:(NSInteger)keyCode;
- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyUp:(NSInteger)keyCode;
@end

@interface LWHardwareInputController : NSObject

@property (nonatomic, weak) id<LWHardwareInputControllerDelegate> delegate;

- (instancetype)initWithMachine:(LWWQXMachineType)machine;

/// Returns YES when at least one press was mapped and consumed.
- (BOOL)handlePressesBegan:(NSSet<UIPress *> *)presses;
- (BOOL)handlePressesEnded:(NSSet<UIPress *> *)presses;

/// Dispatch one USB HID keyboard usage code. Returns YES when mapped and
/// consumed; duplicate down/up events and unmapped usages return NO.
/// Exposed so the press-handling logic can be unit-tested without synthesizing
/// private UIKey objects.
- (BOOL)handleHIDUsage:(uint16_t)usage down:(BOOL)down;

/// Start / stop controller discovery and release any held keys.
- (void)start;
- (void)stop;

@end
