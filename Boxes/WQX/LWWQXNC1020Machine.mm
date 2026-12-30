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
    // Default session path for saving / NOR backup: AUTO when present,
    // otherwise the legacy manual slot. Startup resume is handled by
    // initializeCoreImpl by trying AUTO then the manual slots.
    NSString *resumeName = [archive hasAutoState] ? archive.autoStatesPath : archive.statesPath;
    rom.statesPath = LWAbsolutePath(base, resumeName);
    return rom;
}

@implementation LWWQXNC1020Machine

- (NSDictionary *)diagnosticContext {
    return @{
        @"firmware": @[
            LWDiagFirmwareEntry(@"rom", self.archive.romPath),
            LWDiagFirmwareEntry(@"fls", self.archive.flsPath),
            LWDiagFirmwareEntry(@"nor", self.archive.norFlashPath),
        ],
        @"extras": @{@"hasAudio": @NO},
    };
}

- (NSDictionary *)runtimeProbeImpl {
    return LWDiagProbeDictionary(LWNC1020RuntimeProbe());
}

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
    // Seed baseline NOR from the archive's writable NOR backup AND build
    // initial memory maps / CPU state via Reset() -> ResetStates() ->
    // SwitchVolume(). Without this a fresh archive (or when every candidate
    // below is rejected) has no memmap initialized and segfaults on frame 1.
    wqx::Reset();

    // Resume from AUTO first, then any manual slot. LoadNC1020Checked()
    // validates BOTH state and its <state>.nor sidecar before touching live
    // RAM/NOR; a corrupt candidate returns NO and falls through to the next.
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if ([self.archive hasAutoState] && self.archive.autoStatesPath.length) {
        [candidates addObject:self.archive.autoStatesPath];
    }
    for (NSUInteger slot = 0; slot < LWWQXManualStateSlotCount; ++slot) {
        NSString *rel = [self.archive manualStatePathForSlot:slot];
        if (rel.length && ![candidates containsObject:rel]) {
            [candidates addObject:rel];
        }
    }
    NSString *base = [self documentsBase];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *rel in candidates) {
        std::string abs = LWAbsolutePath(base, rel);
        if (abs.empty() || ![fm fileExistsAtPath:@(abs.c_str())]) continue;
        std::string norAbs = [self norPathForStateAbs:abs];
        wqx::SetStatesPath(abs.c_str());
        wqx::SetNorFlashPath(norAbs.c_str());
        NSDictionary *stateAttrs = [fm attributesOfItemAtPath:@(abs.c_str()) error:nil];
        NSDictionary *norAttrs = [fm attributesOfItemAtPath:@(norAbs.c_str()) error:nil];
        BOOL sidecarExists = [[NSFileManager defaultManager]
            fileExistsAtPath:[@(abs.c_str()) stringByAppendingString:@".nor"]];
        BOOL stateOK = LWNC1020StateLooksValid(abs.c_str());
        BOOL sidecarOK = LWNC1020NorLooksValid(norAbs.c_str());
        BOOL loaded = wqx::LoadNC1020Checked();
        [self recordResumeCandidate:rel
                          stateSize:[stateAttrs[NSFileSize] unsignedLongLongValue]
                            stateOK:stateOK
                        sidecarName:sidecarExists
                                    ? [rel stringByAppendingString:@".nor"]
                                    : self.archive.norFlashPath
                        sidecarSize:[norAttrs[NSFileSize] unsignedLongLongValue]
                          sidecarOK:sidecarOK
                             loaded:loaded];
        if (loaded) {
            NSLog(@"lw0717: NC1020 resumed %@", rel);
            break;
        }
        NSLog(@"lw0717: NC1020 resume candidate rejected (corrupt): %@", rel);
    }
    [self syncSessionPathToAuto];
}

/// Per-slot NOR sidecar (<state>.nor) when it exists; otherwise the archive's
/// shared writable NOR as a best-effort baseline for legacy state-only saves.
- (std::string)norPathForStateAbs:(const std::string &)stateAbs {
    NSString *sidecar = [@(stateAbs.c_str()) stringByAppendingString:@".nor"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:sidecar]) {
        return sidecar.UTF8String ?: std::string();
    }
    return LWAbsolutePath([self documentsBase], self.archive.norFlashPath);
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

- (void)loadStateFromRelativePathImpl:(NSString *)relativeStatePath {
    NSError *error = nil;
    if (![self loadStateFromRelativePathImpl:relativeStatePath error:&error]) {
        NSLog(@"lw0717: NC1020 load from %@ failed: %@", relativeStatePath, error);
    }
}

- (BOOL)saveStateToRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    std::string abs = LWAbsolutePath([self documentsBase], relativeStatePath);
    if (abs.empty()) {
        if (error) *error = LWNC1020SaveError(@"NC1020 存档路径为空");
        return NO;
    }
    std::string norSidecar = abs + ".nor";
    wqx::SetStatesPath(abs.c_str());
    wqx::SetNorFlashPath(norSidecar.c_str());
    BOOL ok = wqx::SaveNC1020Atomic() ? YES : NO;
    // Restore session paths back to AUTO so subsequent auto-saves/loads are isolated.
    [self syncSessionPathToAuto];
    if (ok) return YES;
    if (error) *error = LWNC1020SaveError(@"NC1020 手动存档写入失败");
    return NO;
}

- (void)loadStateImpl {
    [self loadStateFromRelativePathImpl:self.archive.statesPath];
}

- (BOOL)hasSavedStateImpl {
    std::string path = LWAbsolutePath([self documentsBase], self.archive.statesPath);
    return path.length() > 0 &&
           [[NSFileManager defaultManager] fileExistsAtPath:@(path.c_str())];
}

- (BOOL)loadStateFromRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    std::string abs = LWAbsolutePath([self documentsBase], relativeStatePath);
    if (abs.empty()) {
        if (error) *error = LWNC1020SaveError(@"NC1020 存档路径为空");
        return NO;
    }
    std::string norAbs = [self norPathForStateAbs:abs];
    wqx::SetStatesPath(abs.c_str());
    wqx::SetNorFlashPath(norAbs.c_str());
    BOOL ok = wqx::LoadNC1020Checked() ? YES : NO;
    [self syncSessionPathToAuto];
    if (!ok && error) {
        *error = LWNC1020SaveError(@"NC1020 存档或 NOR 备份文件损坏");
    }
    return ok;
}

- (void)loadAutoStateImpl {
    [self loadStateFromRelativePathImpl:self.archive.autoStatesPath];
}

- (BOOL)loadAutoStateImplWithError:(NSError **)error {
    return [self loadStateFromRelativePathImpl:self.archive.autoStatesPath error:error];
}

- (BOOL)saveStateImplWithError:(NSError **)error {
    return [self saveStateToRelativePathImpl:self.archive.statesPath error:error];
}

- (BOOL)saveStateAutoImplWithError:(NSError **)error {
    // Auto-resume writes a separate file so it never clobbers a manual slot.
    NSError *localError = nil;
    if ([self saveStateToRelativePathImpl:self.archive.autoStatesPath error:&localError]) {
        return YES;
    }
    NSLog(@"lw0717: NC1020 auto save failed: %@", localError);
    if (error) *error = LWNC1020SaveError(@"NC1020 自动存档写入失败");
    return NO;
}

- (void)syncSessionPathToAuto {
    std::string abs = LWAbsolutePath([self documentsBase], self.archive.autoStatesPath);
    if (!abs.empty()) {
        wqx::SetStatesPath(abs.c_str());
        std::string norSidecar = abs + ".nor";
        wqx::SetNorFlashPath(norSidecar.c_str());
    }
}

- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    return 0;  // NC1020 has no audio
}

- (uint32_t)audioSampleRateImpl {
    return 44100;
}

@end
