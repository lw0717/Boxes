//
//  LWWQXFlashOverlayTests.mm
//  BoxesTests
//
//  Round-trips the NC3000 writable-flash overlay format without booting a
//  real ROM: a changed NOR bank must survive save + reload, and an unchanged
//  session must not leave an overlay file behind.
//

#import <XCTest/XCTest.h>
#import "LWWQXArchive.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXMachineBackend+Subclassing.h"
#include "../Boxes/NC3000/src_nc3000/flash_overlay.h"
#include "../Boxes/NC3000/nc3000_bridge.h"
#include "../Boxes/NC1020/nc1020.h"

@interface LWWQXFlashOverlayTests : XCTestCase
@property (nonatomic, copy) NSString *overlayPath;
@property (nonatomic, copy) NSString *statePath;
@end

@implementation LWWQXFlashOverlayTests

- (void)setUp {
    [super setUp];
    self.overlayPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"bx_flash_%@.bin", [NSUUID UUID].UUIDString]];
}

- (void)tearDown {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:self.overlayPath error:nil];
    [fm removeItemAtPath:self.statePath error:nil];
    [fm removeItemAtPath:[self.statePath stringByAppendingString:@".state"] error:nil];
    [super tearDown];
}

- (void)testDirtyNorPageSurvivesSaveAndReload {
    std::string path = self.overlayPath.UTF8String;
    const size_t offset = 0x1234;
    uint8_t *nor = LWNorWritableBase();
    uint8_t original = nor[offset];

    LWBeginFlashSession(path);
    nor[offset] = 0xA5;
    LWMarkNorDirty(nor + offset, 1);
    XCTAssertTrue(LWSaveFlashOverlayTo(path));
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:self.overlayPath]);

    nor[offset] = 0x00;
    LWBeginFlashSession(path);
    LWApplyFlashOverlay();
    XCTAssertEqual(nor[offset], 0xA5);

    // Leave the process-global core buffer as we found it for other tests.
    nor[offset] = original;
}

- (void)testCleanSessionRemovesOverlay {
    std::string path = self.overlayPath.UTF8String;
    [@"stale" writeToFile:self.overlayPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    LWBeginFlashSession(path);
    XCTAssertTrue(LWSaveFlashOverlayTo(path));
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:self.overlayPath]);
}

- (void)testAtomicStateWritesToExactPath {
    self.statePath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"bx_state_%@.sts", [NSUUID UUID].UUIDString]];
    wqx::nc3000::SetStatePath(self.statePath.UTF8String);
    XCTAssertTrue(wqx::nc3000::SaveStateAtomic());

    NSFileManager *fm = [NSFileManager defaultManager];
    XCTAssertTrue([fm fileExistsAtPath:self.statePath]);
    // Regression: save_state() appends ".state" to non-empty arguments, so an
    // earlier version silently wrote <state>.sts.state instead of <state>.sts.
    XCTAssertFalse([fm fileExistsAtPath:[self.statePath stringByAppendingString:@".state"]]);
}

- (void)testValidateOverlayAcceptsMissingAndRejectsCorrupt {
    NSString *path = self.overlayPath;
    NSFileManager *fm = [NSFileManager defaultManager];
    // LWValidateFlashOverlayFile itself takes an exact path.
    XCTAssertTrue(LWValidateFlashOverlayFile(path.UTF8String));

    uint8_t *nor = LWNorWritableBase();
    const size_t offset = 0x4321;
    uint8_t original = nor[offset];
    LWBeginFlashSession(path.UTF8String);
    nor[offset] = 0x3C;
    LWMarkNorDirty(nor + offset, 1);
    XCTAssertTrue(LWSaveFlashOverlayTo(path.UTF8String));
    XCTAssertTrue(LWValidateFlashOverlayFile(path.UTF8String));

    NSData *good = [NSData dataWithContentsOfFile:path];
    XCTAssertNotNil(good);

    // Truncated body (cut mid-NOR-entry).
    NSData *truncated = [good subdataWithRange:NSMakeRange(0, good.length - 16)];
    [truncated writeToFile:path atomically:YES];
    XCTAssertFalse(LWValidateFlashOverlayFile(path.UTF8String));

    // Bad magic.
    NSMutableData *badMagic = [good mutableCopy];
    ((uint8_t *)badMagic.mutableBytes)[0] ^= 0xFF;
    [badMagic writeToFile:path atomically:YES];
    XCTAssertFalse(LWValidateFlashOverlayFile(path.UTF8String));

    // Header (25 bytes) claiming a NOR page index far outside nor_buff.
    NSMutableData *badIndex = [NSMutableData dataWithLength:25 + 4 + 0x8000];
    uint8_t *bytes = (uint8_t *)badIndex.mutableBytes;
    // Copy the known-good header layout then patch norCount=1 and index.
    [good getBytes:bytes range:NSMakeRange(0, 25)];
    uint32_t one = 1;
    memcpy(bytes + 12, &one, 4);
    uint32_t hugeIndex = 0x7FFFFFFF;
    memcpy(bytes + 25, &hugeIndex, 4);
    [badIndex writeToFile:path atomically:YES];
    XCTAssertFalse(LWValidateFlashOverlayFile(path.UTF8String));

    nor[offset] = original;
    [self restoreSessionPathsAfterTest];
    [fm removeItemAtPath:path error:nil];
}

- (void)testBridgeLoadStateRejectsCorruptPairWithoutTouchingFlash {
    self.statePath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"bx_load_%@.sts", NSUUID.UUID.UUIDString]];
    NSString *sidecar = [self.statePath stringByAppendingString:@".flash"];
    uint8_t *nor = LWNorWritableBase();
    const size_t offset = 0x5678;
    uint8_t original = nor[offset];

    wqx::nc3000::SetStatePath(self.statePath.UTF8String);
    XCTAssertTrue(wqx::nc3000::SaveStateAtomic());

    nor[offset] = 0x5A;  // live sentinel that a failed load must preserve
    [@"not a valid flash overlay" writeToFile:sidecar atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertFalse(wqx::nc3000::LoadState());
    XCTAssertEqual(nor[offset], 0x5A);

    // Now corrupt the state file (with a missing overlay): still rejected.
    [[NSFileManager defaultManager] removeItemAtPath:sidecar error:nil];
    [@"corrupt state" writeToFile:self.statePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertFalse(wqx::nc3000::LoadState());
    XCTAssertEqual(nor[offset], 0x5A);

    // Missing state file: rejected, not treated as a successful load.
    [[NSFileManager defaultManager] removeItemAtPath:self.statePath error:nil];
    XCTAssertFalse(wqx::nc3000::LoadState());
    XCTAssertEqual(nor[offset], 0x5A);

    nor[offset] = original;
    [self restoreSessionPathsAfterTest];
}

/// Restore all NC3000 core session globals (state path, g_config.state_path,
/// overlay path) and clear dirty maps so later tests see clean defaults.
- (void)restoreSessionPathsAfterTest {
    LWBeginFlashSession("");  // clears dirty maps and temporary overlay path
    LWWQXArchive *archive = [[LWWQXArchive alloc] init];
    archive.machine = LWWQXMachineTypeNC3000;
    archive.directory = @"bx_test_default_session";
    LWWQXMachineBackend *backend = [LWWQXMachineBackend machineWithArchive:archive];
    [backend syncSessionPathToAuto];
}

- (void)testLightweightIntegrityHelpers {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"bx_valid_%@.dir", NSUUID.UUID.UUIDString]];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    // NC3000: a state written by SaveStateAtomic passes header/length checks.
    NSString *nc3State = [dir stringByAppendingPathComponent:@"s.sts"];
    wqx::nc3000::SetStatePath(nc3State.UTF8String);
    XCTAssertTrue(wqx::nc3000::SaveStateAtomic());
    XCTAssertTrue(LWNC3000StateLooksValid(nc3State.UTF8String));

    // Truncated by one byte: must fail.
    NSData *data = [NSData dataWithContentsOfFile:nc3State];
    NSData *cut = [data subdataWithRange:NSMakeRange(0, data.length - 1)];
    [cut writeToFile:nc3State atomically:YES];
    XCTAssertFalse(LWNC3000StateLooksValid(nc3State.UTF8String));

    NSString *nc3Sidecar = [nc3State stringByAppendingString:@".flash"];
    [fm removeItemAtPath:nc3Sidecar error:nil];
    XCTAssertTrue(LWNC3000FlashOverlayLooksValid(nc3Sidecar.UTF8String));
    [@"broken" writeToFile:nc3Sidecar atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertFalse(LWNC3000FlashOverlayLooksValid(nc3Sidecar.UTF8String));

    // NC1020: missing .nor sidecar is valid (legacy), short .nor is not.
    NSString *norPath = [nc3State stringByAppendingString:@".nor"];
    [fm removeItemAtPath:norPath error:nil];
    XCTAssertTrue(LWNC1020NorLooksValid(norPath.UTF8String));
    [@"short nor" writeToFile:norPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertFalse(LWNC1020NorLooksValid(norPath.UTF8String));
    XCTAssertFalse(LWNC1020StateLooksValid(norPath.UTF8String));  // tiny file, not state-sized

    [self restoreSessionPathsAfterTest];
    [fm removeItemAtPath:dir error:nil];
}

- (void)testOverlayQuickCheckAndNC1020ExactLength {
    NSFileManager *fm = [NSFileManager defaultManager];

    // 1. Lightweight UI overlay check accepts a real non-empty overlay but
    // rejects both truncation and trailing bytes, matching full validation.
    const size_t norOffset = 0x2345;
    uint8_t *nor = LWNorWritableBase();
    uint8_t originalNor = nor[norOffset];
    LWBeginFlashSession(self.overlayPath.UTF8String);
    nor[norOffset] = 0x77;
    LWMarkNorDirty(nor + norOffset, 1);
    XCTAssertTrue(LWSaveFlashOverlayTo(self.overlayPath.UTF8String));
    nor[norOffset] = originalNor;

    NSData *good = [NSData dataWithContentsOfFile:self.overlayPath];
    XCTAssertNotNil(good);
    XCTAssertTrue(good.length > 25 + 0x8000);
    XCTAssertTrue(LWNC3000FlashOverlayLooksValid(self.overlayPath.UTF8String));
    XCTAssertTrue(LWValidateFlashOverlayFile(self.overlayPath.UTF8String));

    NSMutableData *trailing = [good mutableCopy];
    uint8_t extra = 0xFF;
    [trailing appendBytes:&extra length:1];
    [trailing writeToFile:self.overlayPath atomically:YES];
    XCTAssertFalse(LWNC3000FlashOverlayLooksValid(self.overlayPath.UTF8String));
    XCTAssertFalse(LWValidateFlashOverlayFile(self.overlayPath.UTF8String));

    NSData *shortCut = [good subdataWithRange:NSMakeRange(0, good.length - 1)];
    [shortCut writeToFile:self.overlayPath atomically:YES];
    XCTAssertFalse(LWNC3000FlashOverlayLooksValid(self.overlayPath.UTF8String));
    XCTAssertFalse(LWValidateFlashOverlayFile(self.overlayPath.UTF8String));
    [fm removeItemAtPath:self.overlayPath error:nil];
    [self restoreSessionPathsAfterTest];

    // 2. NC1020 LoadNC1020Checked must agree with LWNC1020StateLooksValid on
    // exact length: a state file with trailing garbage is bad for both.
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"bx_nc1020_len_%@.dir", NSUUID.UUID.UUIDString]];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *st = [dir stringByAppendingPathComponent:@"slot.sts"];
    NSString *norSidecar = [st stringByAppendingString:@".nor"];
    wqx::SetStatesPath(st.UTF8String);
    wqx::SetNorFlashPath(norSidecar.UTF8String);
    XCTAssertTrue(wqx::SaveNC1020Atomic());

    // Without a ROM boot memmap is unmapped (so do not call Reset/Load here),
    // and SaveNC1020Atomic serializes the zero-init struct with version=0.
    // Write VERSION (0x06 in nc1020.cpp) into the leading size_t field to get
    // a structurally valid state blob of exact sizeof(nc1020_states_t).
    NSData *stateData = [NSData dataWithContentsOfFile:st];
    NSMutableData *validState = [stateData mutableCopy];
    size_t ver = 0x06;
    [validState replaceBytesInRange:NSMakeRange(0, sizeof(ver)) withBytes:&ver];
    [validState writeToFile:st atomically:YES];
    XCTAssertTrue(LWNC1020StateLooksValid(st.UTF8String));

    NSMutableData *stateTrailing = [validState mutableCopy];
    [stateTrailing appendBytes:&extra length:1];
    [stateTrailing writeToFile:st atomically:YES];
    XCTAssertFalse(LWNC1020StateLooksValid(st.UTF8String));

    NSData *stateShort = [validState subdataWithRange:NSMakeRange(0, validState.length - 1)];
    [stateShort writeToFile:st atomically:YES];
    XCTAssertFalse(LWNC1020StateLooksValid(st.UTF8String));

    [fm removeItemAtPath:dir error:nil];
    // Point NC1020's global session paths back at a default AUTO slot.
    LWWQXArchive *archive1020 = [[LWWQXArchive alloc] init];
    archive1020.machine = LWWQXMachineTypeNC1020;
    archive1020.directory = @"bx_test_default_nc1020_session";
    LWWQXMachineBackend *backend1020 = [LWWQXMachineBackend machineWithArchive:archive1020];
    [backend1020 syncSessionPathToAuto];
}

@end
