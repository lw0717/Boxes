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
#include <atomic>
#include <cstdio>
#include <string>

static std::string LWAbsolutePath4980(NSString *base, NSString *relative) {
    return relative.length ? [base stringByAppendingPathComponent:relative].UTF8String : std::string();
}

static NSError *LWBK4980SaveError(NSString *what) {
    return [NSError errorWithDomain:@"LWWQXMachineBackend" code:4
                           userInfo:@{NSLocalizedDescriptionKey: what}];
}

// The bridge's staged ROM dir and core state are process-global; only clean
// them up when the last 4980 backend goes away.
static std::atomic<NSInteger> sBK4980LiveInstances{0};

@implementation LWWQXBK4980Machine {
    BOOL _initialized;
    BOOL _shutdownLogged;
    BOOL _gamLoaded;
}

- (BOOL)coreInitialized {
    return _initialized;
}

- (void)handleShutdownIfNeeded {
    if (!_initialized || _shutdownLogged || !wqx::bk4980::ShutdownRequested()) return;
    _shutdownLogged = YES;
    NSLog(@"lw0717: BK4980 core requested shutdown");
    // Persist the screen from just before the exit key as the AUTO snapshot,
    // so the next launch resumes where the user left off (e.g. the game's
    // title/select page) instead of the post-BRK CPU state (PC=0x0260 would
    // exit again).
    NSString *base = [self documentsBase];
    NSString *rel = self.archive.autoStatesPath;
    std::string statePath = LWAbsolutePath4980(base, rel);
    std::string flashPath = LWAbsolutePath4980(
        base, [self.archive flashOverlayPathForStatePath:rel]);
    BOOL preKeySaved = wqx::bk4980::SavePreKeySnapshotAtomic(
        statePath.c_str(), flashPath.c_str());
    NSLog(@"lw0717: BK4980 pre-exit snapshot saved=%d", (int)preKeySaved);
    LWWQXMachineBackend *backend = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LWWQXBackendDidRequestShutdownNotification
                          object:backend];
    });
}

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super initWithArchive:archive]) {
        ++sBK4980LiveInstances;
    }
    return self;
}

- (void)dealloc {
    if (--sBK4980LiveInstances == 0) {
        wqx::bk4980::CleanupStagedRomFiles();
    }
}

- (NSDictionary *)diagnosticContext {
    NSMutableArray *firmware = [NSMutableArray array];
    [firmware addObject:LWDiagFirmwareEntry(@"bk8", self.archive.bk8Path)];
    [firmware addObject:LWDiagFirmwareEntry(@"bkE", self.archive.bkEPath)];
    if (self.archive.gamPath.length) {
        [firmware addObject:LWDiagFirmwareEntry(@"gam", self.archive.gamPath)];
    }
    return @{
        @"firmware": [firmware copy],
        @"extras": @{@"hasGamConfigured": @(self.archive.hasGamFile)},
    };
}

- (NSDictionary *)runtimeProbeImpl {
    return LWDiagProbeDictionary(LWBK4980RuntimeProbe());
}

- (BOOL)hasAudioImpl {
    return NO;  // vendored core has no audio output path
}

- (BOOL)hasActiveGam {
    return _gamLoaded;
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
    _gamLoaded = NO;
    NSString *base = [LWFileTools documentDirectoryPath];
    NSString *font = [base stringByAppendingPathComponent:self.archive.bk8Path];
    NSString *system = [base stringByAppendingPathComponent:self.archive.bkEPath];
    BOOL fontOK = font.length && [[NSFileManager defaultManager] fileExistsAtPath:font];
    BOOL systemOK = system.length && [[NSFileManager defaultManager] fileExistsAtPath:system];
    if (!fontOK || !systemOK) {
        NSLog(@"lw0717: BK4980 missing ROM 8.BIN=%d E.BIN=%d", (int)fontOK, (int)systemOK);
        _initialized = NO;
        _shutdownLogged = NO;
        // Drop any staged ROM dir from a previous successful init so a failed
        // re-init doesn't leave a 4 MB temp copy alive until dealloc.
        wqx::bk4980::CleanupStagedRomFiles();
        return;
    }

    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = "";
    cfg.font_rom_path = font.UTF8String;
    cfg.system_rom_path = system.UTF8String;
    _initialized = wqx::bk4980::Initialize(cfg);
    _shutdownLogged = NO;
    NSLog(@"lw0717: BK4980 init=%d ROM8=%@ ROM_E=%@", (int)_initialized, font, system);

    // Optional .gam game/data: load into flash after the core boots, so the
    // archive opens straight into the game (e.g. 伏魔记).
    if (_initialized && [self.archive hasGamFile]) {
        NSString *gam = [base stringByAppendingPathComponent:self.archive.gamPath];
        _gamLoaded = wqx::bk4980::LoadGameFromFile(gam.UTF8String);
        NSLog(@"lw0717: BK4980 game %@ %@", gam.lastPathComponent,
              _gamLoaded ? @"loaded" : @"FAILED");
    }

    // Auto-resume on launch, same policy as NC1020/NC3000: prefer the AUTO
    // snapshot, then try every manual slot. Must run AFTER LoadGameFromFile:
    // the full flash sidecar (game + in-game progress) overwrites the freshly
    // loaded image.
    // Every 4980 save is a (state, flash) pair committed together by
    // SaveSnapshotAtomic / SavePreKeySnapshotAtomic; there is no standalone
    // flash file to layer on top, so a corrupt candidate cleanly falls back
    // to the next self-consistent pair (or a legacy state-only save).
    if (_initialized) {
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        NSString *autoPath = [self.archive hasAutoState] ? self.archive.autoStatesPath : nil;
        if (autoPath.length) [candidates addObject:autoPath];
        for (NSUInteger slot = 0; slot < LWWQXManualStateSlotCount; ++slot) {
            NSString *manualPath = [self.archive manualStatePathForSlot:slot];
            if (manualPath.length && ![candidates containsObject:manualPath]) {
                [candidates addObject:manualPath];
            }
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *resumeName in candidates) {
            if (!resumeName.length) continue;
            NSString *stateAbs = [base stringByAppendingPathComponent:resumeName];
            if (![fm fileExistsAtPath:stateAbs]) continue;
            NSString *overlayRel = [self.archive flashOverlayPathForStatePath:resumeName];
            NSString *overlayAbs = overlayRel.length
                ? [base stringByAppendingPathComponent:overlayRel] : nil;
            BOOL overlayExists = overlayAbs.length && [fm fileExistsAtPath:overlayAbs];
            NSDictionary *stateAttrs = [fm attributesOfItemAtPath:stateAbs error:nil];
            NSDictionary *overlayAttrs = overlayExists
                ? [fm attributesOfItemAtPath:overlayAbs error:nil] : nil;
            unsigned long long stateSize = [stateAttrs[NSFileSize] unsignedLongLongValue];
            unsigned long long overlaySize = [overlayAttrs[NSFileSize] unsignedLongLongValue];
            BOOL stateOK = LWBK4980StateLooksValid(stateAbs.UTF8String);
            BOOL sidecarOK = LWBK4980FlashLooksValid(overlayAbs.UTF8String);
            NSError *error = nil;
            BOOL ok = [self loadSnapshotPairAtRelativePath:resumeName error:&error];
            [self recordResumeCandidate:resumeName
                              stateSize:stateSize
                                stateOK:stateOK
                            sidecarName:overlayRel
                            sidecarSize:overlaySize
                              sidecarOK:sidecarOK
                                 loaded:ok];
            NSLog(@"lw0717: BK4980 resume %@ ok=%d error=%@", resumeName, (int)ok, error);
            if (ok) break;  // corrupt pair falls through to the next candidate
        }
    }
}

- (void)runTimeSliceImpl:(size_t)milliseconds {
    if (!_initialized) return;
    // BRK_HOOK in the core requests libretro SHUTDOWN when a .gam exits.
    // Stop feeding frames and ask the UI to dismiss the emulator instead of
    // leaving a frozen LCD.
    if (wqx::bk4980::ShutdownRequested()) {
        [self handleShutdownIfNeeded];
        return;
    }
    // The bridge accumulates sub-frame time across 20ms slices; speedUp runs
    // 4x as many emulated milliseconds, matching NC3000's 4x setting.
    size_t effective = self.speedUp ? milliseconds * 4 : milliseconds;
    wqx::bk4980::RunTimeSliceMs((int)effective);
    // A BRK can occur inside this slice. Handle it immediately so a
    // suspend/power/pop path cannot stop the runner before the pre-key AUTO
    // snapshot is written (which would otherwise save the post-BRK trap).
    if (wqx::bk4980::ShutdownRequested()) {
        [self handleShutdownIfNeeded];
    }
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
// (statePath + ".flash", per LWWQXArchive). LoadSnapshotPairFromFile validates
// both before applying either, so a damaged sidecar never pairs an old CPU/RAM
// state with the current flash. Old archives created before sidecars existed
// still load state-only as a best-effort fallback.
- (BOOL)loadSnapshotPairAtRelativePath:(NSString *)relativeStatePath error:(NSError **)error {
    if (!_initialized) {
        if (error) *error = LWBK4980SaveError(@"4980 核心未初始化");
        return NO;
    }
    if (!relativeStatePath.length) {
        if (error) *error = LWBK4980SaveError(@"4980 存档路径为空");
        return NO;
    }
    NSString *base = [self documentsBase];
    std::string path = LWAbsolutePath4980(base, relativeStatePath);
    NSString *flashRel = [self.archive flashOverlayPathForStatePath:relativeStatePath];
    NSString *flashAbs = [base stringByAppendingPathComponent:flashRel];
    BOOL hasSidecar = [[NSFileManager defaultManager] fileExistsAtPath:flashAbs];
    BOOL ok = NO;
    if (hasSidecar) {
        std::string flashPath = LWAbsolutePath4980(base, flashRel);
        ok = wqx::bk4980::LoadSnapshotPairFromFile(path.c_str(), flashPath.c_str());
        if (!ok && error) *error = LWBK4980SaveError(@"4980 存档或闪存文件损坏");
    } else {
        ok = wqx::bk4980::LoadStateFromFile(path.c_str());
        if (!ok && error) *error = LWBK4980SaveError(@"4980 存档读取失败");
    }
    return ok;
}

- (void)loadStateFromRelativePathImpl:(NSString *)relativeStatePath {
    [self loadSnapshotPairAtRelativePath:relativeStatePath error:nil];
}

- (BOOL)loadStateFromRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    return [self loadSnapshotPairAtRelativePath:relativeStatePath error:error];
}

- (BOOL)loadAutoStateImplWithError:(NSError **)error {
    return [self loadSnapshotPairAtRelativePath:self.archive.autoStatesPath error:error];
}

- (BOOL)saveStateToRelativePathImpl:(NSString *)relativeStatePath error:(NSError **)error {
    if (!_initialized) {
        if (error) *error = LWBK4980SaveError(@"4980 核心未初始化");
        return NO;
    }
    if (!relativeStatePath.length) {
        if (error) *error = LWBK4980SaveError(@"4980 存档路径为空");
        return NO;
    }
    NSString *base = [self documentsBase];
    std::string path = LWAbsolutePath4980(base, relativeStatePath);
    std::string flashPath = LWAbsolutePath4980(
        base, [self.archive flashOverlayPathForStatePath:relativeStatePath]);
    // After BRK the live state sits on the 0x0260 exit trap. Saving it would
    // make the next launch exit immediately, so prefer the pre-key snapshot
    // (the screen before the exit key) when shutdown has been requested.
    if (wqx::bk4980::ShutdownRequested()) {
        if (wqx::bk4980::SavePreKeySnapshotAtomic(path.c_str(), flashPath.c_str())) {
            return YES;
        }
        if (error) *error = LWBK4980SaveError(@"4980 已退出游戏，无法写入当前状态");
        return NO;
    }
    // Stage-then-commit both files: a failure leaves the old state/flash pair
    // intact instead of a new CPU/RAM snapshot paired with stale flash.
    if (!wqx::bk4980::SaveSnapshotAtomic(path.c_str(), flashPath.c_str())) {
        if (error) *error = LWBK4980SaveError(@"4980 手动存档写入失败");
        return NO;
    }
    return YES;
}

- (void)loadStateImpl {
    [self loadStateFromRelativePathImpl:self.archive.statesPath];
}

- (void)loadAutoStateImpl {
    [self loadStateFromRelativePathImpl:self.archive.autoStatesPath];
}

- (void)saveStateImpl {
    [self saveStateImplWithError:nil];
}

- (BOOL)saveStateImplWithError:(NSError **)error {
    return [self saveStateToRelativePathImpl:self.archive.statesPath error:error];
}

- (void)saveStateAutoImpl {
    [self saveStateAutoImplWithError:nil];
}

- (BOOL)saveStateAutoImplWithError:(NSError **)error {
    NSError *localError = nil;
    if ([self saveStateToRelativePathImpl:self.archive.autoStatesPath error:&localError]) {
        return YES;
    }
    NSLog(@"lw0717: BK4980 auto save failed: %@", localError);
    if (error) *error = LWBK4980SaveError(@"4980 自动存档写入失败");
    return NO;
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
    // Declared core rate; no output path is wired (hasAudioImpl == NO).
    return 44100;
}

@end
