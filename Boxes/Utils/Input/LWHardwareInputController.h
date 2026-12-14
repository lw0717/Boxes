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

@class LWHardwareInputController;

@protocol LWHardwareInputControllerDelegate <NSObject>
- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyDown:(NSInteger)keyCode;
- (void)hardwareInputController:(LWHardwareInputController *)controller didKeyUp:(NSInteger)keyCode;
@end

@interface LWHardwareInputController : NSObject

@property (nonatomic, weak) id<LWHardwareInputControllerDelegate> delegate;

- (instancetype)initWithMachine:(NSInteger)machine;

/// Returns YES when at least one press was mapped and consumed.
- (BOOL)handlePressesBegan:(NSSet<UIPress *> *)presses;
- (BOOL)handlePressesEnded:(NSSet<UIPress *> *)presses;

/// Start / stop controller discovery and release any held keys.
- (void)start;
- (void)stop;

@end
