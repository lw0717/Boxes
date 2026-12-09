//
//  LWWQXNC1020Machine.mm
//  nc1020
//
//  NC1020 implementation of the backend.  This is the only place that speaks
//  to the NC1020 C++ core; no `isNC3000` branching is needed here.
//

#import "LWWQXNC1020Machine.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWWQXArchive.h"
#import "LWFileTools.h"

// --- the NC1020 C++ boundary ----------------------------------------------
#import "nc1020.h"
#include <string>

// A missing relative name must never reach the C++ core as a null path.
static std::string LWAbsolutePath(NSString *base, NSString *relative) {
    return relative.length ? [base stringByAppendingPathComponent:relative].UTF8String : std::string();
}

static wqx::WqxRom MakeNC1020Config(LWWQXArchive *archive) {
    wqx::WqxRom rom;
    NSString *base = [LWFileTools documentDirectoryPath];
    rom.romPath = LWAbsolutePath(base, archive.romPath);
    rom.norFlashPath = LWAbsolutePath(base, archive.norFlashPath);
    rom.statesPath = LWAbsolutePath(base, archive.statesPath);
    return rom;
}

@implementation LWWQXNC1020Machine

- (BOOL)hasAudioImpl {
    return NO;  // NC1020 core has no audio output
}

- (void)initializeCoreImpl {
    wqx::WqxRom rom = MakeNC1020Config(self.archive);
    NSLog(@"lw0717: NC1020 RAM path %s", rom.norFlashPath.c_str());
    NSLog(@"lw0717: NC1020 ROM path %s", rom.romPath.c_str());
    wqx::Initialize(rom);
    wqx::LoadNC1020();
}

- (void)runTimeSliceImpl:(size_t)milliseconds {
    // NC1020 core's speed_up flag switches timer1 to CYCLES_TIMER1_SPEED_UP
    // (1/20 of the normal interval), i.e. the built-in ~20x mode.
    wqx::RunTimeSlice(milliseconds, self.speedUp ? TRUE : FALSE);
}

- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down {
    // NC1020 takes the app's raw key codes directly.
    wqx::SetKey(keyCode, down ? TRUE : FALSE);
}

- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    // NC1020 is always 1bpp; leave *outGreyMode = NO set by the base.
    return wqx::CopyLcdBuffer(buffer);
}

- (void)loadStateImpl {
    wqx::LoadNC1020();
}

- (BOOL)hasSavedStateImpl {
    std::string path = MakeNC1020Config(self.archive).statesPath;
    return path.length() > 0 &&
           [[NSFileManager defaultManager] fileExistsAtPath:@(path.c_str())];
}

- (void)saveStateImpl {
    wqx::SaveNC1020();
}

- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    return 0;  // NC1020 has no audio
}

- (uint32_t)audioSampleRateImpl {
    return 44100;
}

@end
