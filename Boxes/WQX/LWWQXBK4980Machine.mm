//
//  LWWQXBK4980Machine.mm
//  nc1020
//
//  BBK4980 implementation of the backend.  The only place that speaks to the
//  vendored gam4980 (GPL) C++ bridge.
//

#import "LWWQXBK4980Machine.h"
#import "LWWQXMachineBackend+Subclassing.h"
#import "LWWQXArchive.h"
#import "LWFileTools.h"

// --- the gam4980 C++ bridge boundary --------------------------------------
#import "bk4980_bridge.h"
#import <CoreGraphics/CoreGraphics.h>
#include <cstdio>
#include <string>

static std::string LWAbsolutePath4980(NSString *base, NSString *relative) {
    return relative.length ? [base stringByAppendingPathComponent:relative].UTF8String : std::string();
}

static NSError *LWBK4980SaveError(NSString *what) {
    return [NSError errorWithDomain:@"LWWQXMachineBackend" code:4
                           userInfo:@{NSLocalizedDescriptionKey: what}];
}

@implementation LWWQXBK4980Machine {
    BOOL _initialized;
}

- (void)dealloc {
    // Drop the temp ROM staging dir if this was the last backend using it.
    wqx::bk4980::CleanupStagedRomFiles();
}

- (BOOL)hasAudioImpl {
    return NO;  // vendored core has no audio output path
}

- (BOOL)isMachineSleepingImpl {
    return NO;  // core has no sleep concept
}

- (size_t)lcd1bppBytesImpl {
    return wqx::bk4980::LCD_BUFFER_SIZE;  // 159x96 -> 1920 bytes
}

- (CGSize)lcdPixelSizeImpl {
    return CGSizeMake(wqx::bk4980::LCD_WIDTH, wqx::bk4980::LCD_HEIGHT);  // 159x96
}

- (void)initializeCoreImpl {
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *font = [base stringByAppendingPathComponent:self.archive.bk8Path];
    NSString *system = [base stringByAppendingPathComponent:self.archive.bkEPath];
    BOOL fontOK = font.length && [[NSFileManager defaultManager] fileExistsAtPath:font];
    BOOL systemOK = system.length && [[NSFileManager defaultManager] fileExistsAtPath:system];
    if (!fontOK || !systemOK) {
        NSLog(@"lw0717: BK4980 missing ROM 8.BIN=%d E.BIN=%d", (int)fontOK, (int)systemOK);
        _initialized = NO;
        return;
    }

    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = "";
    cfg.font_rom_path = font.UTF8String;
    cfg.system_rom_path = system.UTF8String;
    _initialized = wqx::bk4980::Initialize(cfg);
    NSLog(@"lw0717: BK4980 init=%d ROM8=%@ ROM_E=%@", (int)_initialized, font, system);

    // Optional .gam game/data: load into flash after the core boots, so the
    // archive opens straight into the game (e.g. 伏魔记).
    NSString *gamRel = self.archive.gamPath;
    if (_initialized && gamRel.length) {
        NSString *gam = [base stringByAppendingPathComponent:gamRel];
        if ([[NSFileManager defaultManager] fileExistsAtPath:gam]) {
            BOOL loaded = wqx::bk4980::LoadGameFromFile(gam.UTF8String);
            NSLog(@"lw0717: BK4980 game %@ %@", gam.lastPathComponent, loaded ? @"loaded" : @"FAILED");
        }
    }

    // Auto-resume on launch, same policy as NC1020/NC3000: prefer the AUTO
    // snapshot, fall back to the manual one for archives that only have that.
    // Must run AFTER LoadGameFromFile: the full flash sidecar (game + in-game
    // progress) overwrites the freshly loaded image.
    if (_initialized) {
        NSString *resumeName = [self.archive hasAutoState]
            ? self.archive.autoStatesPath : self.archive.statesPath;
        NSString *stateAbs = resumeName.length
            ? [base stringByAppendingPathComponent:resumeName] : nil;
        if (stateAbs.length &&
            [[NSFileManager defaultManager] fileExistsAtPath:stateAbs]) {
            BOOL stateOK = wqx::bk4980::LoadStateFromFile(stateAbs.UTF8String);
            std::string flashPath = LWAbsolutePath4980(
                base, [self.archive flashOverlayPathForStatePath:resumeName]);
            // Old archives created before flash sidecars existed have no
            // sidecar; loading is best-effort so RAM/CPU still resume.
            BOOL flashOK = wqx::bk4980::LoadFlashFromFile(flashPath.c_str());
            NSLog(@"lw0717: BK4980 resume state=%d flash=%d (%@)",
                  (int)stateOK, (int)flashOK, resumeName);
        }
    }
}

- (void)runTimeSliceImpl:(size_t)milliseconds {
    if (!_initialized) return;
    wqx::bk4980::RunTimeSliceMs((int)milliseconds);
}

- (void)setKeyImpl:(uint8_t)keyCode down:(BOOL)down {
    if (!_initialized) return;
    // The core's sys_keydown is edge-triggered (writes the key IRQ); a keyup
    // is not modelled. Only inject on the press transition.
    if (down) wqx::bk4980::SetKey(keyCode);
}

- (BOOL)copyLcdBufferImpl:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    if (outGreyMode) *outGreyMode = NO;  // always 1bpp
    if (!_initialized) return NO;
    return wqx::bk4980::CopyLcdBuffer(buffer) ? YES : NO;
}

- (NSString *)documentsBase {
    return [LWFileTools documentDirectoryPath];
}

// A 4980 snapshot is two files: the CPU/RAM state plus a full flash sidecar
// (statePath + ".flash", per LWWQXArchive). Restore state FIRST so the core
// rebuilds its bank pointers, then layer the flash contents back on top.
- (void)loadStateImpl {
    if (!_initialized) return;
    NSString *base = [self documentsBase];
    NSString *rel = self.archive.statesPath;
    std::string path = LWAbsolutePath4980(base, rel);
    std::string flashPath = LWAbsolutePath4980(
        base, [self.archive flashOverlayPathForStatePath:rel]);
    wqx::bk4980::LoadStateFromFile(path.c_str());
    wqx::bk4980::LoadFlashFromFile(flashPath.c_str());  // best-effort for old saves
}

- (void)loadAutoStateImpl {
    if (!_initialized) return;
    NSString *base = [self documentsBase];
    NSString *rel = self.archive.autoStatesPath;
    std::string path = LWAbsolutePath4980(base, rel);
    std::string flashPath = LWAbsolutePath4980(
        base, [self.archive flashOverlayPathForStatePath:rel]);
    wqx::bk4980::LoadStateFromFile(path.c_str());
    wqx::bk4980::LoadFlashFromFile(flashPath.c_str());  // best-effort for old saves
}

- (BOOL)saveStateImplWithError:(NSError **)error {
    if (!_initialized) {
        if (error) *error = LWBK4980SaveError(@"4980 核心未初始化");
        return NO;
    }
    NSString *base = [self documentsBase];
    NSString *rel = self.archive.statesPath;
    std::string path = LWAbsolutePath4980(base, rel);
    std::string flashPath = LWAbsolutePath4980(
        base, [self.archive flashOverlayPathForStatePath:rel]);
    // Stage-then-commit both files: a failure leaves the old state/flash pair
    // intact instead of a new CPU/RAM snapshot paired with stale flash.
    if (!wqx::bk4980::SaveSnapshotAtomic(path.c_str(), flashPath.c_str())) {
        if (error) *error = LWBK4980SaveError(@"4980 手动存档写入失败");
        return NO;
    }
    return YES;
}

- (BOOL)saveStateAutoImplWithError:(NSError **)error {
    if (!_initialized) {
        if (error) *error = LWBK4980SaveError(@"4980 核心未初始化");
        return NO;
    }
    NSString *base = [self documentsBase];
    NSString *rel = self.archive.autoStatesPath;
    std::string path = LWAbsolutePath4980(base, rel);
    std::string flashPath = LWAbsolutePath4980(
        base, [self.archive flashOverlayPathForStatePath:rel]);
    if (!wqx::bk4980::SaveSnapshotAtomic(path.c_str(), flashPath.c_str())) {
        if (error) *error = LWBK4980SaveError(@"4980 自动存档写入失败");
        return NO;
    }
    return YES;
}

- (BOOL)persistFlashImplWithError:(NSError **)error {
    // No-op for 4980. The flash sidecar is written together with the auto
    // snapshot by SaveSnapshotAtomic, and initializeCoreImpl only reads a
    // sidecar when its matching state file exists — so a flash written here
    // alone would never be loaded. On suspend/quit saveStateAuto runs right
    // after persistFlash (identical 2 MB rewrite); on power-off saveStateAuto
    // already ran on the power key-down, and writing again here would pair a
    // fresh flash with the earlier CPU/RAM state. NC1020/NC3000 keep their
    // real persistFlash (separate NOR/overlay). Return YES like the base no-op.
    return YES;
}

- (BOOL)hasSavedStateImpl {
    std::string path = LWAbsolutePath4980([self documentsBase], self.archive.statesPath);
    return path.length() > 0 &&
           [[NSFileManager defaultManager] fileExistsAtPath:@(path.c_str())];
}

- (size_t)readAudioImpl:(int16_t *)out frames:(size_t)frames {
    return 0;
}

- (uint32_t)audioSampleRateImpl {
    return 44100;
}

@end
