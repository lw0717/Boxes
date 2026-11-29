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

static wqx::WqxRom MakeNC1020Config(LWWQXArchive *archive) {
    wqx::WqxRom rom;
    NSString *base = [LWFileTools documentDirectoryPath];
    rom.romPath = [base stringByAppendingPathComponent:archive.romPath].UTF8String;
    rom.norFlashPath = [base stringByAppendingPathComponent:archive.norFlashPath].UTF8String;
    rom.statesPath = [base stringByAppendingPathComponent:archive.statesPath].UTF8String;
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
    wqx::RunTimeSlice(milliseconds, false);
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
