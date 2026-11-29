//
//  LWWQXMachineBackend.mm
//  nc1020
//
//  The ONLY Objective-C file that touches the C++ emulator cores.  Everything
//  above it (ArchiveManager, RootVC, LCDView, keyboard views) deals only with
//  this Objective-C facade and never sees nc1020.h / nc3000_bridge.h.
//

#import "LWWQXMachineBackend.h"
#import "LWWQXArchive.h"
#import "LWFileTools.h"

// --- the sole C++ boundary -------------------------------------------------
#import "nc1020.h"
#import "nc3000_bridge.h"
#import "nc3000_keymap.h"

@interface LWWQXMachineBackend () {
    // The emulator cores keep their state in process-global C++ objects, while
    // they are driven from the simulation thread and read/touched from the main
    // thread (LCD/keyboard/save-load).  Serialize every core access here — this
    // is the only ObjC<->C++ boundary.  Audio is intentionally NOT locked here:
    // the core's audio queue already has its own mutex (sound.cpp) and locking
    // on the realtime audio thread would cause priority inversion/glitches.
    NSRecursiveLock *_lock;
}
@property (nonatomic, strong) LWWQXArchive *archive;
@property (nonatomic, assign) BOOL isNC3000;
@property (nonatomic, assign) BOOL hasAudio;
@end

// Build the two machines' C++ configs from an archive.  Kept private to this
// file so callers never deal with wqx:: types.
static wqx::WqxRom MakeNC1020Config(LWWQXArchive *archive) {
    wqx::WqxRom rom;
    NSString *base = [LWFileTools documentDirectoryPath];
    rom.romPath = [base stringByAppendingPathComponent:archive.romPath].UTF8String;
    rom.norFlashPath = [base stringByAppendingPathComponent:archive.norFlashPath].UTF8String;
    rom.statesPath = [base stringByAppendingPathComponent:archive.statesPath].UTF8String;
    return rom;
}

static wqx::nc3000::NC3000Config MakeNC3000Config(LWWQXArchive *archive) {
    wqx::nc3000::NC3000Config config;
    NSString *base = [LWFileTools documentDirectoryPath];

    // The NC3000 NOR dump lives in `romPath` (the "NOR 文件" picker slot).
    // `norFlashPath` is the NC1020 backup slot and must NOT be used here.
    NSString *norAbs = [base stringByAppendingPathComponent:archive.romPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:norAbs]) {
        NSString *fallback = [[base stringByAppendingPathComponent:archive.directory]
                              stringByAppendingPathComponent:@"nc3000.nor"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:fallback]) norAbs = fallback;
    }
    config.nor_path = norAbs.UTF8String;
    config.nand_path = [base stringByAppendingPathComponent:archive.nandPath].UTF8String;
    if (archive.nand0Path.length) {
        config.nand0_path = [base stringByAppendingPathComponent:archive.nand0Path].UTF8String;
    }
    config.state_path = [base stringByAppendingPathComponent:archive.statesPath].UTF8String;
    return config;
}

@implementation LWWQXMachineBackend

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        self.archive = archive;
        self.isNC3000 = (archive.machine == 1);
        _lock = [[NSRecursiveLock alloc] init];
        _lock.name = @"LWWQXMachineBackend.coreLock";
    }
    return self;
}

- (void)initializeCore {
    [_lock lock];
    @try {
        [self initializeCoreLocked];
    } @finally {
        [_lock unlock];
    }
}

- (void)initializeCoreLocked {
    if (self.isNC3000) {
        wqx::nc3000::NC3000Config config = MakeNC3000Config(self.archive);
        NSLog(@"lw0717: NC3000 NOR=%s NAND=%s", config.nor_path.c_str(), config.nand_path.c_str());

        // A real 061.dat must be injected before Initialize() so the DSP boots
        // with the genuine image; without it the stub produces noise, so stay
        // silent (handled by hasAudio / ReadAudio).
        NSString *dspPath = [[LWFileTools documentDirectoryPath]
                             stringByAppendingPathComponent:self.archive.dspFirmwarePath];
        if (self.archive.dspFirmwarePath.length &&
            [[NSFileManager defaultManager] fileExistsAtPath:dspPath]) {
            BOOL ok = wqx::nc3000::LoadFirmware(dspPath.UTF8String);
            NSLog(@"lw0717: 061.dat firmware %@", ok ? @"accepted" : @"REJECTED (bad header/size)");
        }
        wqx::nc3000::Initialize(config);
        self.hasAudio = wqx::nc3000::HasFirmware();
    } else {
        wqx::WqxRom rom = MakeNC1020Config(self.archive);
        NSLog(@"lw0717: RAM path %s", rom.norFlashPath.c_str());
        NSLog(@"lw0717: ROM path %s", rom.romPath.c_str());
        wqx::Initialize(rom);
        wqx::LoadNC1020();
        self.hasAudio = NO;
    }
}

- (void)runTimeSlice:(size_t)milliseconds {
    [_lock lock];
    @try {
        if (self.isNC3000) wqx::nc3000::RunTimeSlice(milliseconds, false);
        else wqx::RunTimeSlice(milliseconds, false);
    } @finally {
        [_lock unlock];
    }
}

- (void)setKey:(uint8_t)keyCode down:(BOOL)down {
    [_lock lock];
    @try {
        // Key-code conversion lives here in the encapsulation layer: the keyboard
        // views emit the app's raw key codes; each core gets whatever it expects.
        // NC3000's code->matrix mapping is the single source of truth in
        // nc3000_keymap.h, applied by wqx::nc3000::SetKey; NC1020 uses raw codes.
        if (self.isNC3000) {
            wqx::nc3000::SetKey(keyCode, down ? TRUE : FALSE);
        } else {
            wqx::SetKey(keyCode, down ? TRUE : FALSE);
        }
    } @finally {
        [_lock unlock];
    }
}

- (BOOL)copyLcdBuffer:(uint8_t *)buffer greyMode:(BOOL *)outGreyMode {
    if (outGreyMode) *outGreyMode = NO;
    // Called from the main thread on every drawRect.  tryLock keeps the main
    // thread non-blocking: if the simulation thread holds the lock (up to
    // ~20ms), skip this frame rather than stalling UI (drawRect handles NO).
    if (![_lock tryLock]) return NO;
    @try {
        bool ok;
        if (self.isNC3000) {
            ok = wqx::nc3000::CopyLcdBuffer(buffer);
            // Capture the mode under the same lock as the copy so the mode
            // cannot change between copying and decoding on the main thread.
            if (outGreyMode) *outGreyMode = wqx::nc3000::IsGreyMode() ? YES : NO;
        } else {
            ok = wqx::CopyLcdBuffer(buffer);  // NC1020 is always 1bpp
        }
        return ok;
    } @finally {
        [_lock unlock];
    }
}

- (void)loadState {
    [_lock lock];
    @try {
        if (self.isNC3000) wqx::nc3000::LoadState();
        else wqx::LoadNC1020();
    } @finally {
        [_lock unlock];
    }
}

- (void)saveState {
    [_lock lock];
    @try {
        if (self.isNC3000) wqx::nc3000::SaveState();
        else wqx::SaveNC1020();
    } @finally {
        [_lock unlock];
    }
}

- (size_t)readAudio:(int16_t *)out frames:(size_t)frames {
    if (!self.isNC3000) return 0;  // NC1020 has no audio
    return wqx::nc3000::ReadAudio(out, frames);
}

- (uint32_t)audioSampleRate {
    return self.isNC3000 ? wqx::nc3000::AudioSampleRate() : 44100;
}

@end
