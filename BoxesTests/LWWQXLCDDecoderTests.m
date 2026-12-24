//
//  LWWQXLCDDecoderTests.m
//  BoxesTests
//
//  Pure decoding tests for 1bpp and NC3000 4-grey LCD buffers, including the
//  padded 159x96 BBK4980 row stride that once caused garbled output.
//

#import <XCTest/XCTest.h>
#import "LWWQXLCDDecoder.h"
#include <string.h>

@interface LWWQXLCDDecoderTests : XCTestCase {
    uint8_t _alpha1bpp[256 * 8];
    uint8_t _alpha2bpp[256 * 4];
}
@end

@implementation LWWQXLCDDecoderTests

- (void)setUp {
    [super setUp];
    LWWQXLCDBuildAlphaTables(_alpha1bpp, _alpha2bpp);
}

- (void)testAlphaTables {
    // 1bpp: MSB is leftmost pixel.
    XCTAssertEqual(_alpha1bpp[0x80 * 8 + 0], 0xFF);
    XCTAssertEqual(_alpha1bpp[0x80 * 8 + 7], 0x00);
    XCTAssertEqual(_alpha1bpp[0x01 * 8 + 7], 0xFF);
    XCTAssertEqual(_alpha1bpp[0x55 * 8 + 0], 0x00);
    XCTAssertEqual(_alpha1bpp[0x55 * 8 + 1], 0xFF);
    // 2bpp: 0x1B = 00 01 10 11 (white -> black).
    XCTAssertEqual(_alpha2bpp[0x1B * 4 + 0], LWWQXLCDGreyAlpha[0]);
    XCTAssertEqual(_alpha2bpp[0x1B * 4 + 1], LWWQXLCDGreyAlpha[1]);
    XCTAssertEqual(_alpha2bpp[0x1B * 4 + 2], LWWQXLCDGreyAlpha[2]);
    XCTAssertEqual(_alpha2bpp[0x1B * 4 + 3], LWWQXLCDGreyAlpha[3]);
}

- (void)test1bppDecode160x80ClearsFirstColumn {
    XCTAssertEqual(LWWQXLCD1bppBytes(160, 80), 1600);
    XCTAssertEqual(LWWQXLCDAlphaStride(160), 160);

    uint8_t raw[1600];
    memset(raw, 0xFF, sizeof(raw));
    uint8_t dst[160 * 80];
    XCTAssertTrue(LWWQXLCDDecodeFrame(raw, sizeof(raw), NO, 160, 80,
                                      _alpha1bpp, _alpha2bpp, dst, sizeof(dst)));
    for (NSUInteger row = 0; row < 80; ++row) {
        XCTAssertEqual(dst[row * 160], 0, @"first column should be erased (row %lu)", (long)row);
        XCTAssertEqual(dst[row * 160 + 1], 0xFF);
        XCTAssertEqual(dst[row * 160 + 159], 0xFF);
    }
}

- (void)test1bppDecodeBBK4980PaddedStrideIsolatesRows {
    XCTAssertEqual(LWWQXLCD1bppBytes(159, 96), 1920);
    XCTAssertEqual(LWWQXLCDAlphaStride(159), 160);

    uint8_t raw[1920];
    memset(raw, 0, sizeof(raw));
    raw[20] = 0xC0;  // row 1, pixels 0 and 1 (row 1 starts at byte 20)
    uint8_t dst[160 * 96];
    XCTAssertTrue(LWWQXLCDDecodeFrame(raw, sizeof(raw), NO, 159, 96,
                                      _alpha1bpp, _alpha2bpp, dst, sizeof(dst)));
    XCTAssertEqual(dst[1 * 160 + 0], 0xFF, @"BBK4980 pixel 0 is a real pixel");
    XCTAssertEqual(dst[1 * 160 + 1], 0xFF, @"lit dot on row 1 pixel 1");
    XCTAssertEqual(dst[1 * 160 + 2], 0x00);
    XCTAssertEqual(dst[0 * 160 + 159], 0x00, @"row 1 must not bleed into row 0");
    XCTAssertEqual(dst[2 * 160 + 1], 0x00, @"row 1 must not bleed into row 2");
}

- (void)test4GreyDecode160x80 {
    uint8_t raw[3200];
    memset(raw, 0x1B, sizeof(raw));
    uint8_t dst[160 * 80];
    XCTAssertTrue(LWWQXLCDDecodeFrame(raw, sizeof(raw), YES, 160, 80,
                                      _alpha1bpp, _alpha2bpp, dst, sizeof(dst)));
    XCTAssertEqual(dst[0], 0, @"first column erased");
    for (NSUInteger i = 1; i < 160 * 80; ++i) {
        uint8_t expected = (i % 160 == 0) ? 0 : LWWQXLCDGreyAlpha[i % 4];
        XCTAssertEqual(dst[i], expected, @"alpha index %lu", (long)i);
    }
}

- (void)testRejectsInvalidGeometryOrCapacity {
    uint8_t raw[1600] = {0};
    uint8_t dst[160 * 80] = {0};
    XCTAssertFalse(LWWQXLCDDecodeFrame(raw, sizeof(raw), NO, 0, 80,
                                       _alpha1bpp, _alpha2bpp, dst, sizeof(dst)));
    XCTAssertFalse(LWWQXLCDDecodeFrame(raw, sizeof(raw), NO, 160, 80,
                                       _alpha1bpp, _alpha2bpp, dst, sizeof(dst) - 1));
    XCTAssertFalse(LWWQXLCDDecodeFrame(NULL, sizeof(raw), NO, 160, 80,
                                       _alpha1bpp, _alpha2bpp, dst, sizeof(dst)));
}

@end
