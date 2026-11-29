//
//  LWWQXMachineBackend.h
//  nc1020
//
//  Unified facade over the NC1020 core and the NC3000 (GPL reference) core.
//  The rest of the app talks to this object instead of branching on
//  `archive.machine` at every call site.
//

#import <Foundation/Foundation.h>
#import <stddef.h>
#import <stdint.h>

@class LWWQXArchive;

@interface LWWQXMachineBackend : NSObject

/// YES when backed by the NC3000 core.
@property (nonatomic, readonly) BOOL isNC3000;
/// Whether a real 061.dat firmware was loaded (audio should be enabled only then).
@property (nonatomic, readonly) BOOL hasAudio;

- (instancetype)initWithArchive:(LWWQXArchive *)archive;

/// Load dumps / inject firmware and reset the core.  Call once before the loop.
- (void)initializeCore;

- (void)runTimeSlice:(size_t)milliseconds;
- (void)setKey:(uint8_t)keyCode down:(BOOL)down;
- (BOOL)copyLcdBuffer:(uint8_t *)buffer;
- (void)loadState;
- (void)saveState;

// Audio (NC3000).  Returned sample rate is the mixer's fixed output rate.
- (size_t)readAudio:(int16_t *)out frames:(size_t)frames;
- (uint32_t)audioSampleRate;

@end
