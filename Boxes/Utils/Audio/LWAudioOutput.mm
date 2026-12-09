//
//  LWAudioOutput.mm
//  nc1020
//

#import "LWAudioOutput.h"
#import "LWWQXMachineBackend.h"
#import <AVFoundation/AVFoundation.h>
#include <vector>
#include <atomic>

// Preallocated render scratch capacity.  The audio render block runs on a
// realtime thread and must never allocate, so we size it once in -start.
static const size_t kRenderScratchCapacity = 4096;
static NSString * const LWAudioMutedDefaultsKey = @"LWAudioMuted";

@interface LWAudioOutput () {
    AVAudioEngine *_engine;
    AVAudioSourceNode *_sourceNode;
    LWWQXMachineBackend *_backend;
    std::vector<int16_t> _scratch;
    std::atomic<bool> _running;
    std::atomic<bool> _muted;
}
@end

@implementation LWAudioOutput

+ (BOOL)isMuted {
    return [NSUserDefaults.standardUserDefaults boolForKey:LWAudioMutedDefaultsKey];
}

+ (void)setMuted:(BOOL)muted {
    [NSUserDefaults.standardUserDefaults setBool:muted forKey:LWAudioMutedDefaultsKey];
}

- (instancetype)initWithBackend:(LWWQXMachineBackend *)backend {
    if (self = [super init]) {
        _backend = backend;
        _running.store(false);
        _muted.store([[self class] isMuted]);
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)start {
    if (_engine) return;

    // Allocate the render scratch off the realtime thread, once.
    _scratch.assign(kRenderScratchCapacity, 0);

    double coreRate = static_cast<double>([_backend audioSampleRate]);
    if (coreRate < 7000.0 || coreRate > 48000.0) coreRate = 44100.0;
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:coreRate channels:1];

    __weak typeof(self) weakSelf = self;
    _sourceNode = [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:^OSStatus(BOOL *isSilence,
                                                                                          const AudioTimeStamp *timestamp,
                                                                                          AVAudioFrameCount frameCount,
                                                                                          AudioBufferList *outputData) {
        LWAudioOutput *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_running.load() || strongSelf->_muted.load() ||
            outputData->mNumberBuffers == 0) {
            *isSilence = YES;
            return noErr;
        }
        // Never resize on the realtime thread.  If a frame exceeds the
        // preallocated capacity, output silence for this frame rather than
        // allocating (which would cause an audio glitch).
        if (frameCount > kRenderScratchCapacity) {
            *isSilence = YES;
            return noErr;
        }
        size_t produced = [strongSelf->_backend readAudio:strongSelf->_scratch.data() frames:frameCount];
        if (produced > frameCount) produced = frameCount;
        float *out = static_cast<float *>(outputData->mBuffers[0].mData);
        for (size_t i = 0; i < produced; ++i) {
            out[i] = static_cast<float>(strongSelf->_scratch[i]) / 32768.0f;
        }
        // Never let samples from a previous, longer callback leak into a
        // short read (NC1020's beeper path can return fewer frames).
        for (size_t i = produced; i < frameCount; ++i) {
            out[i] = 0.0f;
        }
        *isSilence = (produced == 0);
        return noErr;
    }];

    _engine = [[AVAudioEngine alloc] init];
    [_engine attachNode:_sourceNode];
    [_engine connect:_sourceNode to:_engine.mainMixerNode format:format];

    NSError *error = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if (![session setCategory:AVAudioSessionCategoryPlayback error:&error]) {
        NSLog(@"lw0717: audio session category failed: %@", error);
        _engine = nil;
        _sourceNode = nil;
        return;
    }
    error = nil;
    if (![session setActive:YES error:&error]) {
        NSLog(@"lw0717: audio session activation failed: %@", error);
        _engine = nil;
        _sourceNode = nil;
        return;
    }

    [_engine prepare];
    // Enable the render block only once the session is ready; the block must
    // never observe a half-started engine.
    _running.store(true);
    error = nil;
    if (![_engine startAndReturnError:&error]) {
        NSLog(@"lw0717: audio engine start failed: %@", error);
        _running.store(false);
        [_engine stop];
        _engine = nil;
        _sourceNode = nil;
        [session setActive:NO error:nil];
    }
}

- (void)setMuted:(BOOL)muted {
    _muted.store(muted ? true : false);
    [[self class] setMuted:muted];
}

- (void)stop {
    // Signal the render block first: subsequent callbacks output silence and
    // don't touch the backend while we tear down the engine.
    _running.store(false);
    if (_engine) {
        [_engine stop];
        _engine = nil;
    }
    _sourceNode = nil;
    [[AVAudioSession sharedInstance] setActive:NO error:nil];
}

@end
