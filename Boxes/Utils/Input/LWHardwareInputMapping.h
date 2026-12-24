//
//  LWHardwareInputMapping.h
//  Boxes
//
//  Maps USB/Bluetooth keyboard HID usages and gamepad buttons onto the
//  emulator's existing key codes.  -1 means "not mapped".
//

#import <Foundation/Foundation.h>
#import "LWWQXArchive.h"

@interface LWHardwareInputMapping : NSObject

/// HID keyboard usage page value (e.g. 0x04 = A, 0x1E = 1, 0x28 = Return).
+ (NSInteger)keyCodeForHIDUsage:(uint16_t)usage machine:(LWWQXMachineType)machine;

/// Logical gamepad button name: dpad.up/down/left/right, button.a/b/x/y,
/// shoulder.l/r.  Names are case-insensitive.
+ (NSInteger)keyCodeForGamepadButton:(NSString *)name machine:(LWWQXMachineType)machine;

/// Per-machine help text describing external keyboard / gamepad mappings.
+ (NSString *)helpTextForMachine:(LWWQXMachineType)machine;

@end
