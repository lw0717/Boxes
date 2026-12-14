//
//  LWEmulationRunner.h
//  Boxes
//
//  Owns the emulation thread lifecycle shared by the on-screen and
//  real-machine views.  The caller supplies only the backend and a redraw
//  hook; all generation tracking, thread-exit waiting and dirty-frame
//  scheduling live here so the two simulator screens cannot drift apart.
//

#import <Foundation/Foundation.h>

@class LWWQXMachineBackend;

NS_ASSUME_NONNULL_BEGIN

/// Posted by SceneDelegate on scene active/resign transitions.  The visible
/// simulator page uses these to suspend/resume the shared emulation core.
extern NSNotificationName const LWEmulatorResumeNotification;
extern NSNotificationName const LWEmulatorSuspendNotification;

@interface LWEmulationRunner : NSObject

- (instancetype)initWithBackend:(LWWQXMachineBackend *)backend
                    redrawBlock:(void (^)(void))redrawBlock NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly, getter=isRunning) BOOL running;

- (void)start;
- (void)stop;

/// Stops every runner that is currently driving the emulator and waits for its
/// thread to exit.  The NC1020/NC3000 C++ cores are process-global singletons,
/// so only one runner may run at a time.  Call this before resetting or
/// reloading the core (initializeCore) to keep stale threads out of the way.
+ (void)stopAllActiveRunners;

@end

NS_ASSUME_NONNULL_END
