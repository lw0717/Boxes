//
//  LWAudioOutput.mm
//  nc1020
//

#import "LWAudioOutput.h"
#import "LWWQXMachineBackend.h"
#import <AVFoundation/AVFoundation.h>
#include <vector>

@interface LWAudioOutput () {
    AVAudioEngine *_engine;
    AVAudioSourceNode *_sourceNode;
    LWWQXMachineBackend *_backend;
    std::vector<int16_t> _scratch;
}
@end

@implementation LWAudioOutput

- (instancetype)initWithBackend:(LWWQXMachineBackend *)backend {
    if (self = [super init]) _backend = backend;
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)start {
    if (_engine) return;

    double coreRate = static_cast<double>([_backend audioSampleRate]);
    if (coreRate < 7000.0 || coreRate > 48000.0) coreRate = 44100.0;
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:coreRate channels:1];

    __weak typeof(self) weakSelf = self;
    _sourceNode = [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:^OSStatus(BOOL *isSilence,
                                                                                          const AudioTimeStamp *timestamp,
                                                                                          AVAudioFrameCount frameCount,
                                                                                          AudioBufferList *outputData) {
        LWAudioOutput *strongSelf = weakSelf;
        if (!strongSelf || outputData->mNumberBuffers == 0) {
            *isSilence = YES;
            return noErr;
        }
        strongSelf->_scratch.resize(frameCount);
        [strongSelf->_backend readAudio:strongSelf->_scratch.data() frames:frameCount];
        float *out = static_cast<float *>(outputData->mBuffers[0].mData);
        for (AVAudioFrameCount i = 0; i < frameCount; ++i) {
            out[i] = static_cast<float>(strongSelf->_scratch[i]) / 32768.0f;
        }
        *isSilence = NO;
        return noErr;
    }];

    _engine = [[AVAudioEngine alloc] init];
    [_engine attachNode:_sourceNode];
    [_engine connect:_sourceNode to:_engine.mainMixerNode format:format];

    NSError *error = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback error:&error];
    [session setActive:YES error:&error];
    [_engine prepare];
    [_engine startAndReturnError:&error];
    if (error) {
        NSLog(@"lw0717: audio engine start failed: %@", error);
    }
}

- (void)stop {
    if (_engine) {
        [_engine stop];
        _engine = nil;
    }
    _sourceNode = nil;
    [[AVAudioSession sharedInstance] setActive:NO error:nil];
}

@end
