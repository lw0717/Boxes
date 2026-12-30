//
//  LWWQXNC3000Machine.mm
//  nc1020
//
//  NC3000 implementation of the backend.  This is the only place that speaks
//  to the NC3000 (GPL) C++ core; no `isNC3000` branching is needed here.
//

#import "LWWQXNC3000Machine.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWWQXArchive.h"
#import "LWFileTools.h"
#import "LWDiagnosticLog.h"

// --- the NC3000 C++ boundary ----------------------------------------------
#import "nc3000_bridge.h"
#include <string>

// Keep nil/empty archive fields out of the C++ config: passing them to
// stringByAppendingPathComponent: or .UTF8String would throw/crash.
static std::string LWAbsolutePath(NSString *base, NSString *relative) {
    return relative.length ? [base stringByAppendingPathComponent:relative].UTF8String : std::string();
}

static NSError *LWNC3000SaveError(NSString *what) {
    return [NSError errorWithDomain:@"LWWQXMachineBackend" code:3
                           userInfo:@{NSLocalizedDescriptionKey: what}];
}

@implementation LWWQXNC3000Machine {
    BOOL _hasAudio;
}

static wqx::nc3000::NC3000Config MakeNC3000Config(LWWQXArchive *archive) {
    wqx::nc3000::NC3000Config config;
    NSString *base = [LWFileTools documentDirectoryPath];

    // The NC3000 NOR dump lives in `romPath` (the "NOR 文件" picker slot).
    // `norFlashPath` is the NC1020 backup slot and must NOT be used here.
    NSString *norAbs = archive.romPath.length
        ? [base stringByAppendingPathComponent:archive.romPath] : nil;
    if (!norAbs.length || ![[NSFileManager defaultManager] fileExistsAtPath:norAbs]) {
        NSString *directory = archive.directory;
        NSString *fallback = directory.length
            ? [[base stringByAppendingPathComponent:directory] stringByAppendingPathComponent:@"nc3000.nor"] : nil;
        if (fallback.length && [[NSFileManager defaultManager] fileExistsAtPath:fallback]) norAbs = fallback;
    }
    config.nor_path = norAbs.length ? norAbs.UTF8String : "";
    config.nand_path = LWAbsolutePath(base, archive.nandPath);
    // nand0 是可选的模拟器合成区：只有文件真正存在时才交给核心读取。
    // archive.nand0Path 默认总是指向 "nc3000.nand0"，即使用户没有导入该文件，
    // 之前会把一个悬空路径传给核心并触发 exit(-1)（App 表现为闪退）。
    NSString *nand0Abs = archive.nand0Path.length
        ? [base stringByAppendingPathComponent:archive.nand0Path] : nil;
    if (nand0Abs.length &&
        [[NSFileManager defaultManager] fileExistsAtPath:nand0Abs]) {
        config.nand0_path = nand0Abs.UTF8String;
    }
    // Default session path for saving / overlay writes: AUTO when present,
    // otherwise the legacy manual slot.  Startup resume is handled by
    // initializeCoreImpl by trying AUTO then the manual slots.
    NSString *resumeName = [archive hasAutoState] ? archive.autoStatesPath : archive.statesPath;
    config.state_path = LWAbsolutePath(base, resumeName);
    return config;
}

- (NSDictionary *)diagnosticContext {
    return @{
        @"firmware": @[
            LWDiagFirmwareEntry(@"nor", self.archive.romPath),
            LWDiagFirmwareEntry(@"nand", self.archive.nandPath),
            LWDiagFirmwareEntry(@"nand0", self.archive.nand0Path),
            LWDiagFirmwareEntry(@"dsp", self.archive.dspFirmwarePath),
        ],
        @"extras": @{@"hasAudioExpected": @(self.archive.dspFirmwarePath.length > 0)},
    };
}

- (NSDictionary *)runtimeProbeImpl {
    return LWDiagProbeDictionary(LWNC3000RuntimeProbe());
}

- (BOOL)hasAudioImpl {
    return _hasAudio;
}

- (BOOL)isMachineSleepingImpl {
    return wqx::nc3000::IsMachineSleeping() ? YES : NO;
}

- (void)initializeCoreImpl {
    wqx::nc3000::NC3000Config config = MakeNC3000Config(self.archive);
    NSLog(@"lw0717: NC3000 NOR=%s NAND=%s", config.nor_path.c_str(), config.nand_path.c_str());

    // DSP firmware lives in process-global core state.  Clear it before each
    // archive so a missing/invalid 061.dat cannot inherit the previous
    // emulator's dump.  A real 061.dat must be injected before Initialize() so
    // the DSP boots with the genuine image; without it the stub produces
    // noise, so stay silent (handled by hasAudio / ReadAudio).
    wqx::nc3000::ClearFirmware();
    std::string dspCppPath = LWAbsolutePath([LWFileTools documentDirectoryPath],
                                            self.archive.dspFirmwarePath);
    NSString *dspPath = dspCppPath.empty() ? nil : @(dspCppPath.c_str());
    if (dspPath.length &&
        [[NSFileManager defaultManager] fileExistsAtPath:dspPath]) {
        BOOL ok = wqx::nc3000::LoadFirmware(dspCppPath);
        NSLog(@"lw0717: 061.dat firmware %@", ok ? @"accepted" : @"REJECTED (bad header/size)");
        LWDiagLog(@"DSP_FIRMWARE", @"accepted=%@ name=%@", @(ok), dspPath.lastPathComponent ?: @"");
    } else {
        LWDiagLog(@"DSP_FIRMWARE", @"accepted=0 name=(missing)");
    }
    // Boot with clean master flash and no pre-loaded snapshot/overlay; the
    // resume loop below owns slot selection so nothing is loaded twice.
    wqx::nc3000::Initialize(config, false);
    _hasAudio = wqx::nc3000::HasFirmware();

    // Resume from AUTO first, then any existing manual slot. The core's
    // LoadState() applies the state and its .flash overlay together.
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
        wqx::nc3000::SetStatePath(abs);
        // Only stop once a pair actually loaded; a corrupt AUTO must fall
        // through to the manual slots rather than overwrite live state.
        // masterFlashAlreadyClean = true: Initialize(config, false) just
        // loaded pristine master flash with no overlay, and every failed
        // LoadState() attempt above is side-effect free, so master flash is
        // still clean for the first candidate that succeeds here.
        NSString *overlayRel = [rel stringByAppendingString:@".flash"];
        NSString *overlayAbs = [base stringByAppendingPathComponent:overlayRel];
        BOOL overlayExists = [fm fileExistsAtPath:overlayAbs];
        NSDictionary *stateAttrs = [fm attributesOfItemAtPath:@(abs.c_str()) error:nil];
        NSDictionary *overlayAttrs = overlayExists
            ? [fm attributesOfItemAtPath:overlayAbs error:nil] : nil;
        unsigned long long stateSize = [stateAttrs[NSFileSize] unsignedLongLongValue];
        unsigned long long overlaySize = [overlayAttrs[NSFileSize] unsignedLongLongValue];
        BOOL stateOK = LWNC3000StateLooksValid(abs.c_str());
        BOOL overlayOK = !overlayExists || LWNC3000FlashOverlayLooksValid(overlayAbs.UTF8String);
        BOOL loaded = wqx::nc3000::LoadState(true);
        [self recordResumeCandidate:rel
                          stateSize:stateSize
                            stateOK:stateOK
                        sidecarName:overlayRel
                        sidecarSize:overlaySize
                          sidecarOK:overlayOK
                             loaded:loaded];
        if (loaded) {
            NSLog(@"lw0717: NC3000 resumed %@", rel);
            break;
        }
        NSLog(@"lw0717: NC3000 resume candidate rejected (corrupt): %@", rel);
    }
    // Point subsequent auto-saves and flash overlay writes at AUTO.
    [self syncSessionPathToAuto];
}

- (void)runTimeSliceImpl:(size_t)milliseconds {
    // The vendored NC3000 core ignores RunTimeSlice's speed_up argument; it
    // uses its own speed_multiplier global instead.  4x is a conservative
    // value that keeps the 061 audio approximately in sync.
    wqx::nc3000::SetSpeedMultiplier(self.speedUp ? 4.0 : 1.0);
    wqx::nc3000::RunTimeSlice(milliseconds, false);
}

- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down {
    // The code→matrix mapping is the single source of truth in
    // nc3000_keymap.h, applied by wqx::nc3000::SetKey.
    wqx::nc3000::SetKey(keyCode, down ? TRUE : FALSE);
}

- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    BOOL ok = wqx::nc3000::CopyLcdBuffer(buffer) ? YES : NO;
    // Capture the mode under the same lock as the copy so the mode cannot
    // change between copying and decoding on the main thread.
    if (outGreyMode) *outGreyMode = wqx::nc3000::IsGreyMode() ? YES : NO;
    return ok;
}

- (NSString *)documentsBase {
    return [LWFileTools documentDirectoryPath];
}

- (void)loadStateFromRelativePathImpl:(NSString *)relativeStatePath {
    NSError *error = nil;
    if (![self loadStateFromRelativePathImpl:relativeStatePath error:&error]) {
        NSLog(@"lw0717: NC3000 load from %@ failed: %@", relativeStatePath, error);
    }
}

- (BOOL)saveStateToRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    std::string abs = LWAbsolutePath([self documentsBase], relativeStatePath);
    if (abs.empty()) {
        if (error) *error = LWNC3000SaveError(@"NC3000 存档路径为空");
        return NO;
    }
    wqx::nc3000::SetStatePath(abs);
    BOOL ok = wqx::nc3000::SaveStateAtomic() ? YES : NO;
    // Restore session state/overlay path back to AUTO after targeting a slot.
    [self syncSessionPathToAuto];
    if (ok) return YES;
    if (error) *error = LWNC3000SaveError(@"NC3000 手动存档写入失败");
    return NO;
}

- (void)loadStateImpl {
    [self loadStateFromRelativePathImpl:self.archive.statesPath];
}

- (BOOL)loadStateFromRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    std::string abs = LWAbsolutePath([self documentsBase], relativeStatePath);
    if (abs.empty()) {
        if (error) *error = LWNC3000SaveError(@"NC3000 存档路径为空");
        return NO;
    }
    wqx::nc3000::SetStatePath(abs);
    BOOL ok = wqx::nc3000::LoadState() ? YES : NO;
    [self syncSessionPathToAuto];
    if (!ok && error) {
        *error = LWNC3000SaveError(@"NC3000 存档或闪存差异文件损坏");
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
    NSLog(@"lw0717: NC3000 auto save failed: %@", localError);
    if (error) *error = LWNC3000SaveError(@"NC3000 自动存档写入失败");
    return NO;
}

- (void)syncSessionPathToAuto {
    std::string abs = LWAbsolutePath([self documentsBase], self.archive.autoStatesPath);
    if (!abs.empty()) wqx::nc3000::SetStatePath(abs);
}

- (BOOL)hasSavedStateImpl {
    std::string path = LWAbsolutePath([self documentsBase], self.archive.statesPath);
    return path.length() > 0 &&
           [[NSFileManager defaultManager] fileExistsAtPath:@(path.c_str())];
}

- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    return wqx::nc3000::ReadAudio(out, frames);
}

- (uint32_t)audioSampleRateImpl {
    return wqx::nc3000::AudioSampleRate();
}

@end
