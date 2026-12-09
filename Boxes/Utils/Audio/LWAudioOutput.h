//
//  LWAudioOutput.h
//  nc1020
//
//  Pulls PCM samples from the NC3000 (GPL) core and plays them via AVAudioEngine.
//

#import <Foundation/Foundation.h>

@class LWWQXMachineBackend;

NS_ASSUME_NONNULL_BEGIN

/// Plays PCM from the machine backend through AVAudioEngine.  Knows nothing
/// about the concrete emulator cores — it only pulls samples from the backend.
@interface LWAudioOutput : NSObject

- (instancetype)initWithBackend:(LWWQXMachineBackend *)backend;
- (void)start;
- (void)stop;

/// Mute is checked on the audio render thread and can be toggled from the UI.
- (void)setMuted:(BOOL)muted;

/// Shared mute state so it survives switching display modes / relaunching.
+ (BOOL)isMuted;
+ (void)setMuted:(BOOL)muted;

@end

NS_ASSUME_NONNULL_END
