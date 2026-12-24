//
//  LWHardwareInputController.m
//  Boxes
//

#import "LWHardwareInputController.h"
#import "LWHardwareInputMapping.h"
#import <GameController/GameController.h>

@interface LWHardwareInputController ()
@property (nonatomic, assign) LWWQXMachineType machine;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *activeKeyboardCodes;  // HID usage -> emulated code
@property (nonatomic, strong) NSMutableSet<NSNumber *> *activeGamepadCodes;
@property (nonatomic, strong) NSMutableSet<GCController *> *controllers;
@property (nonatomic, assign) BOOL started;
@end

@implementation LWHardwareInputController

- (instancetype)initWithMachine:(LWWQXMachineType)machine {
    if (self = [super init]) {
        _machine = machine;
        _activeKeyboardCodes = [NSMutableDictionary dictionary];
        _activeGamepadCodes = [NSMutableSet set];
        _controllers = [NSMutableSet set];
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

#pragma mark - Physical keyboard

- (BOOL)handlePressesBegan:(NSSet<UIPress *> *)presses {
    BOOL handled = NO;
    for (UIPress *press in presses) {
        UIKey *key = press.key;
        if (!key) continue;
        if ([self handleHIDUsage:(uint16_t)key.keyCode down:YES]) handled = YES;
    }
    return handled;
}

- (BOOL)handlePressesEnded:(NSSet<UIPress *> *)presses {
    BOOL handled = NO;
    for (UIPress *press in presses) {
        UIKey *key = press.key;
        if (!key) continue;
        if ([self handleHIDUsage:(uint16_t)key.keyCode down:NO]) handled = YES;
    }
    return handled;
}

- (BOOL)handleHIDUsage:(uint16_t)usage down:(BOOL)down {
    NSNumber *usageKey = @(usage);
    if (down) {
        if (self.activeKeyboardCodes[usageKey] != nil) return NO;
        NSInteger code = [LWHardwareInputMapping keyCodeForHIDUsage:usage machine:self.machine];
        if (code < 0) return NO;
        self.activeKeyboardCodes[usageKey] = @(code);
        [self.delegate hardwareInputController:self didKeyDown:code];
        return YES;
    }
    NSNumber *code = self.activeKeyboardCodes[usageKey];
    if (code == nil) return NO;
    [self.activeKeyboardCodes removeObjectForKey:usageKey];
    [self.delegate hardwareInputController:self didKeyUp:code.integerValue];
    return YES;
}

#pragma mark - Game controller

- (void)start {
    if (self.started) return;
    self.started = YES;
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(controllerDidConnect:)
                                               name:GCControllerDidConnectNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(controllerDidDisconnect:)
                                               name:GCControllerDidDisconnectNotification
                                             object:nil];
    for (GCController *controller in [GCController controllers]) {
        [self configureController:controller];
    }
}

- (void)stop {
    if (!self.started) return;
    self.started = NO;
    [NSNotificationCenter.defaultCenter removeObserver:self];

    for (GCController *controller in self.controllers) {
        [self clearHandlersOnController:controller];
    }
    [self.controllers removeAllObjects];
    [self releaseAllHeldKeys];
}

- (void)controllerDidConnect:(NSNotification *)notification {
    GCController *controller = notification.object;
    if ([controller isKindOfClass:[GCController class]]) {
        [self configureController:controller];
    }
}

- (void)controllerDidDisconnect:(NSNotification *)notification {
    GCController *controller = notification.object;
    if (![controller isKindOfClass:[GCController class]]) return;
    [self clearHandlersOnController:controller];
    [self.controllers removeObject:controller];
    // A disconnected controller cannot send key-up events; release everything.
    [self releaseAllHeldKeys];
}

// KVC keeps compatibility with both extended and legacy (deprecated) profile
// objects without emitting deprecation warnings at compile time.  Newer
// simulators may connect system controllers whose profiles no longer expose
// legacy keys (e.g. "menuButton"); KVC throws NSUndefinedKeyException for
// those, so a missing key must be treated as "no such control" instead of
// crashing the app.
- (id)valueForKeyPathSafely:(NSString *)keyPath onObject:(id)object {
    if (!object || !keyPath) return nil;
    @try {
        return [object valueForKeyPath:keyPath];
    } @catch (NSException *exception) {
        if ([exception.name isEqualToString:NSUndefinedKeyException]) return nil;
        @throw;
    }
}

- (GCControllerButtonInput *)buttonInPad:(id)pad keyPath:(NSString *)keyPath {
    return [self valueForKeyPathSafely:keyPath onObject:pad];
}

- (void)configureController:(GCController *)controller {
    if ([self.controllers containsObject:controller]) return;
    [self.controllers addObject:controller];

    id pad = controller.extendedGamepad ?: [self valueForKeyPathSafely:@"gamepad" onObject:controller];
    if (!pad) return;
    [self bindButton:[self buttonInPad:pad keyPath:@"dpad.up"] name:@"dpad.up"];
    [self bindButton:[self buttonInPad:pad keyPath:@"dpad.down"] name:@"dpad.down"];
    [self bindButton:[self buttonInPad:pad keyPath:@"dpad.left"] name:@"dpad.left"];
    [self bindButton:[self buttonInPad:pad keyPath:@"dpad.right"] name:@"dpad.right"];
    [self bindButton:[self buttonInPad:pad keyPath:@"buttonA"] name:@"button.a"];
    [self bindButton:[self buttonInPad:pad keyPath:@"buttonB"] name:@"button.b"];
    [self bindButton:[self buttonInPad:pad keyPath:@"buttonX"] name:@"button.x"];
    [self bindButton:[self buttonInPad:pad keyPath:@"buttonY"] name:@"button.y"];
    [self bindButton:[self buttonInPad:pad keyPath:@"leftShoulder"] name:@"shoulder.l"];
    [self bindButton:[self buttonInPad:pad keyPath:@"rightShoulder"] name:@"shoulder.r"];

    GCControllerButtonInput *menu = [self valueForKeyPathSafely:@"menuButton" onObject:controller];
    if ([menu isKindOfClass:[GCControllerButtonInput class]]) {
        [self bindButton:menu name:@"button.menu"];
    }
}

- (void)bindButton:(GCControllerButtonInput *)button name:(NSString *)name {
    if (!button) return;
    __weak typeof(self) weakSelf = self;
    button.valueChangedHandler = ^(GCControllerButtonInput *sender, float value, BOOL pressed) {
        (void)sender;
        (void)pressed;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSInteger code = [LWHardwareInputMapping keyCodeForGamepadButton:name machine:strongSelf.machine];
        if (code < 0) return;
        NSNumber *codeKey = @(code);
        if (value > 0.5) {
            if ([strongSelf.activeGamepadCodes containsObject:codeKey]) return;
            [strongSelf.activeGamepadCodes addObject:codeKey];
            [strongSelf.delegate hardwareInputController:strongSelf didKeyDown:code];
        } else {
            if (![strongSelf.activeGamepadCodes containsObject:codeKey]) return;
            [strongSelf.activeGamepadCodes removeObject:codeKey];
            [strongSelf.delegate hardwareInputController:strongSelf didKeyUp:code];
        }
    };
}

- (void)clearHandlersOnController:(GCController *)controller {
    id pad = controller.extendedGamepad ?: [self valueForKeyPathSafely:@"gamepad" onObject:controller];
    // Never build an NSArray literal from KVC results: a controller may lack
    // some buttons (or the profile itself), and a nil element throws.
    NSMutableArray<GCControllerButtonInput *> *buttons = [NSMutableArray array];
    for (NSString *keyPath in @[@"dpad.up", @"dpad.down", @"dpad.left", @"dpad.right",
                                @"buttonA", @"buttonB", @"buttonX", @"buttonY",
                                @"leftShoulder", @"rightShoulder"]) {
        GCControllerButtonInput *button = [self buttonInPad:pad keyPath:keyPath];
        if (button) [buttons addObject:button];
    }
    for (GCControllerButtonInput *button in buttons) button.valueChangedHandler = nil;
    GCControllerButtonInput *menu = [self valueForKeyPathSafely:@"menuButton" onObject:controller];
    if ([menu isKindOfClass:[GCControllerButtonInput class]]) menu.valueChangedHandler = nil;
}

- (void)releaseAllHeldKeys {
    for (NSNumber *code in self.activeKeyboardCodes.allValues) {
        [self.delegate hardwareInputController:self didKeyUp:code.integerValue];
    }
    [self.activeKeyboardCodes removeAllObjects];
    for (NSNumber *code in self.activeGamepadCodes) {
        [self.delegate hardwareInputController:self didKeyUp:code.integerValue];
    }
    [self.activeGamepadCodes removeAllObjects];
}

@end
