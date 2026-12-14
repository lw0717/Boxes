//
//  LWWQXFlashOverlayTests.mm
//  BoxesTests
//
//  Round-trips the NC3000 writable-flash overlay format without booting a
//  real ROM: a changed NOR bank must survive save + reload, and an unchanged
//  session must not leave an overlay file behind.
//

#import <XCTest/XCTest.h>
#include "../Boxes/NC3000/src_nc3000/flash_overlay.h"
#include "../Boxes/NC3000/nc3000_bridge.h"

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

@end
