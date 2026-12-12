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

@interface LWEmulationRunner : NSObject

- (instancetype)initWithBackend:(LWWQXMachineBackend *)backend
                    redrawBlock:(void (^)(void))redrawBlock NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly, getter=isRunning) BOOL running;

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
