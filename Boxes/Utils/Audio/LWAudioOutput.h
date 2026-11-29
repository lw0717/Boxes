//
//  LWAudioOutput.h
//  nc1020
//
//  Pulls PCM samples from the NC3000 (GPL) core and plays them via AVAudioEngine.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Plays the NC3000 core's mixed PCM (beeper + emulated 061 speech) through
/// AVAudioEngine.  Only meaningful when a real 061.dat firmware is loaded;
/// otherwise the core yields silence and this is a no-op.
@interface LWAudioOutput : NSObject

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
