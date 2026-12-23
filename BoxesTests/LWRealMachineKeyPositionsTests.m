//
//  LWRealMachineKeyPositionsTests.m
//  BoxesTests
//
//  Sanity checks for the OpenCV-generated real-machine key rectangles.
//

#import <XCTest/XCTest.h>
#import "LWRealMachineKeyPositions.h"

@interface LWRealMachineKeyPositionsTests : XCTestCase
@end

@implementation LWRealMachineKeyPositionsTests

static const CGFloat kImageWidth = 1086;
static const CGFloat kImageHeight = 1448;

- (void)checkKeys:(const LWRealKeySpec *)keys
            count:(NSInteger)count
          lcdRect:(CGRect)lcdRect
    requireUnique:(BOOL)requireUnique {
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (NSInteger i = 0; i < count; ++i) {
        LWRealKeySpec key = keys[i];
        CGRect rect = CGRectMake(key.x, key.y, key.w, key.h);
        XCTAssertGreaterThan(key.w, 0, @"key %ld width", (long)i);
        XCTAssertGreaterThan(key.h, 0, @"key %ld height", (long)i);
        XCTAssertGreaterThanOrEqual(CGRectGetMinX(rect), 0, @"key %ld outside image", (long)i);
        XCTAssertGreaterThanOrEqual(CGRectGetMinY(rect), 0, @"key %ld outside image", (long)i);
        XCTAssertLessThanOrEqual(CGRectGetMaxX(rect), kImageWidth, @"key %ld outside image", (long)i);
        XCTAssertLessThanOrEqual(CGRectGetMaxY(rect), kImageHeight, @"key %ld outside image", (long)i);
        XCTAssertTrue(CGRectIsNull(CGRectIntersection(rect, lcdRect)),
                      @"key %ld overlaps LCD", (long)i);
        if (requireUnique) {
            NSNumber *code = @(key.keyCode);
            XCTAssertFalse([seen containsObject:code], @"duplicate keycode %@ at index %ld", code, (long)i);
            [seen addObject:code];
        }
    }
}

- (void)testNC1020KeyRectsAreInsideCanvasAndUnique {
    [self checkKeys:kLWRealKeysNC1020 count:kLWRealKeyCountNC1020
           lcdRect:kLWRealLCDRectNC1020 requireUnique:YES];
    XCTAssertEqual(kLWRealKeyCountNC1020, 54);
}

- (void)testNC3000KeyRectsAreInsideCanvas {
    // NC3000 intentionally maps some duplicated function keys (e.g. Network).
    [self checkKeys:kLWRealKeysNC3000 count:kLWRealKeyCountNC3000
           lcdRect:kLWRealLCDRectNC3000 requireUnique:NO];
    XCTAssertEqual(kLWRealKeyCountNC3000, 59);
    BOOL hasPower = NO;
    for (NSInteger i = 0; i < kLWRealKeyCountNC3000; ++i) {
        if (kLWRealKeysNC3000[i].keyCode == kWQXNC3000KeyPower) hasPower = YES;
    }
    XCTAssertTrue(hasPower, @"NC3000 real-machine layout must include power key");
}

- (void)testBBK4980CoversAll60Gam4980Keycodes {
    [self checkKeys:kLWRealKeysBBK4980 count:kLWRealKeyCountBBK4980
           lcdRect:kLWRealLCDRectBBK4980 requireUnique:YES];
    XCTAssertEqual(kLWRealKeyCountBBK4980, 60);
    NSMutableSet *codes = [NSMutableSet set];
    for (NSInteger i = 0; i < kLWRealKeyCountBBK4980; ++i) {
        [codes addObject:@(kLWRealKeysBBK4980[i].keyCode)];
    }
    for (NSInteger code = 0; code <= 0x3B; ++code) {
        XCTAssertTrue([codes containsObject:@(code)], @"missing gam4980 keycode 0x%02lx", (long)code);
    }
}

@end
