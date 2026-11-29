//
//  LWWQXMachineBackend.mm
//  nc1020
//

#import "LWWQXMachineBackend.h"
#import "LWWQXArchive.h"
#import "LWWQXArchiveManager.h"
#import "LWFileTools.h"
#import "nc1020.h"
#import "nc3000_bridge.h"

@interface LWWQXMachineBackend ()
@property (nonatomic, strong) LWWQXArchive *archive;
@property (nonatomic, assign) BOOL isNC3000;
@property (nonatomic, assign) BOOL hasAudio;
@end

@implementation LWWQXMachineBackend

- (instancetype)initWithArchive:(LWWQXArchive *)archive {
    if (self = [super init]) {
        self.archive = archive;
        self.isNC3000 = (archive.machine == 1);
    }
    return self;
}

- (void)initializeCore {
    LWWQXArchiveManager *mgr = [LWWQXArchiveManager sharedInstance];
    if (self.isNC3000) {
        wqx::nc3000::NC3000Config config = [mgr nc3000ConfigWithArchive:self.archive];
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
        wqx::WqxRom rom = [mgr wqxRomWithArchive:self.archive];
        NSLog(@"lw0717: RAM path %s", rom.norFlashPath.c_str());
        NSLog(@"lw0717: ROM path %s", rom.romPath.c_str());
        wqx::Initialize(rom);
        wqx::LoadNC1020();
        self.hasAudio = NO;
    }
}

- (void)runTimeSlice:(size_t)milliseconds {
    if (self.isNC3000) {
        wqx::nc3000::RunTimeSlice(milliseconds, false);
    } else {
        wqx::RunTimeSlice(milliseconds, false);
    }
}

- (void)setKey:(uint8_t)keyCode down:(BOOL)down {
    if (self.isNC3000) {
        wqx::nc3000::SetKey(keyCode, down ? TRUE : FALSE);
    } else {
        wqx::SetKey(keyCode, down ? TRUE : FALSE);
    }
}

- (BOOL)copyLcdBuffer:(uint8_t *)buffer {
    return self.isNC3000
        ? wqx::nc3000::CopyLcdBuffer(buffer)
        : wqx::CopyLcdBuffer(buffer);
}

- (void)loadState {
    if (self.isNC3000) wqx::nc3000::LoadState();
    else wqx::LoadNC1020();
}

- (void)saveState {
    if (self.isNC3000) wqx::nc3000::SaveState();
    else wqx::SaveNC1020();
}

@end
