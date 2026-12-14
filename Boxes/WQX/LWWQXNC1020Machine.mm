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

static NSError *LWNC1020SaveError(NSString *what) {
    return [NSError errorWithDomain:@"LWWQXMachineBackend" code:2
                           userInfo:@{NSLocalizedDescriptionKey: what}];
}

static wqx::WqxRom MakeNC1020Config(LWWQXArchive *archive) {
    wqx::WqxRom rom;
    NSString *base = [LWFileTools documentDirectoryPath];
    rom.romPath = LWAbsolutePath(base, archive.romPath);
    rom.norFlashPath = LWAbsolutePath(base, archive.norFlashPath);
    // Auto-resume reads the auto file; legacy archives that only have the
    // manual file fall back to it so existing saves are not lost.
    NSString *resumeName = [archive hasAutoState] ? archive.autoStatesPath : archive.statesPath;
    rom.statesPath = LWAbsolutePath(base, resumeName);
    return rom;
}

@implementation LWWQXNC1020Machine

- (BOOL)hasAudioImpl {
    return NO;  // NC1020 core has no audio output
}

- (BOOL)isMachineSleepingImpl {
    return wqx::IsMachineSleeping() ? YES : NO;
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

- (NSString *)documentsBase {
    return [LWFileTools documentDirectoryPath];
}

- (void)loadStateImpl {
    // Manual Load always reads the manual snapshot.
    std::string manual = LWAbsolutePath([self documentsBase], self.archive.statesPath);
    wqx::SetStatesPath(manual.c_str());
    wqx::LoadNC1020();
}

- (BOOL)hasSavedStateImpl {
    std::string path = LWAbsolutePath([self documentsBase], self.archive.statesPath);
    return path.length() > 0 &&
           [[NSFileManager defaultManager] fileExistsAtPath:@(path.c_str())];
}

- (void)loadAutoStateImpl {
    std::string autoPath = LWAbsolutePath([self documentsBase], self.archive.autoStatesPath);
    wqx::SetStatesPath(autoPath.c_str());
    wqx::LoadNC1020();
}

- (BOOL)saveStateImplWithError:(NSError **)error {
    // Manual Save writes the manual snapshot (and the writable NOR backup).
    std::string manual = LWAbsolutePath([self documentsBase], self.archive.statesPath);
    wqx::SetStatesPath(manual.c_str());
    if (wqx::SaveNC1020Atomic()) return YES;
    if (error) *error = LWNC1020SaveError(@"NC1020 手动存档写入失败");
    return NO;
}

- (BOOL)saveStateAutoImplWithError:(NSError **)error {
    // Auto-resume writes a separate file so it never clobbers the manual one.
    std::string autoPath = LWAbsolutePath([self documentsBase], self.archive.autoStatesPath);
    wqx::SetStatesPath(autoPath.c_str());
    if (wqx::SaveNC1020Atomic()) return YES;
    if (error) *error = LWNC1020SaveError(@"NC1020 自动存档写入失败");
    return NO;
}

- (BOOL)persistFlashImplWithError:(NSError **)error {
    // NC1020 keeps its writable NOR backup in a private file; never touch the
    // state files here (power-off must leave the last saved screen intact).
    if (wqx::SaveNorAtomic()) return YES;
    if (error) *error = LWNC1020SaveError(@"NC1020 NOR 备份写入失败");
    return NO;
}

- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    return 0;  // NC1020 has no audio
}

- (uint32_t)audioSampleRateImpl {
    return 44100;
}

@end
