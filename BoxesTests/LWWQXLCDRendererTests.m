//
//  LWWQXLCDRendererTests.m
//  BoxesTests
//

#import <XCTest/XCTest.h>
#import "LWWQXLCDRenderer.h"

@interface LWWQXLCDRendererTests : XCTestCase
@end

@implementation LWWQXLCDRendererTests

static void LWWQXFillSolid(uint8_t *buf, NSUInteger stride, NSUInteger w, NSUInteger h, uint8_t value) {
    for (NSUInteger y = 0; y < h; ++y) {
        memset(buf + y * stride, value, w);
    }
}

- (void)testScale2xConnectsDiagonalOnlyAndLeavesLJunctionsSquare {
    const NSUInteger w = 3, h = 3, stride = 3, factor = 2;
    NSUInteger outW = w * factor, outH = h * factor;
    uint8_t *out = NULL;

    // Checkerboard around the centre: true diagonal stroke -> fill TL corner.
    uint8_t diagonal[9] = {
          0, 255,   0,
        255,   0,   0,
          0,   0,   0,
    };
    XCTAssertTrue(LWWQXLCDRenderScaleX(diagonal, w, h, stride, factor, outW, outH, &out));
    XCTAssertEqual(out[(1 * factor + 0) * outW + (1 * factor + 0)], 255);
    XCTAssertEqual(out[(1 * factor + 0) * outW + (1 * factor + 1)], 0);
    XCTAssertEqual(out[(1 * factor + 1) * outW + (1 * factor + 0)], 0);
    for (NSUInteger i = 0; i < outW * outH; ++i) {
        XCTAssertTrue(out[i] == 0 || out[i] == 255);
    }
    free(out);

    // L-shaped junction (NW is ink too): must NOT round into a blob.
    uint8_t corner[9] = {
        255, 255,   0,
        255,   0,   0,
          0,   0,   0,
    };
    XCTAssertTrue(LWWQXLCDRenderScaleX(corner, w, h, stride, factor, outW, outH, &out));
    XCTAssertEqual(out[(1 * factor + 0) * outW + (1 * factor + 0)], 0);
    free(out);
}

- (void)testScale3xConnectsDiagonalOnlyAndRejectsInvalidGeometry {
    const NSUInteger w = 3, h = 3, stride = 3, factor = 3;
    NSUInteger outW = w * factor, outH = h * factor;
    uint8_t *out = NULL;

    uint8_t diagonal[9] = {
          0, 255,   0,
        255,   0,   0,
          0,   0,   0,
    };
    XCTAssertTrue(LWWQXLCDRenderScaleX(diagonal, w, h, stride, factor, outW, outH, &out));
    XCTAssertEqual(out[(1 * factor + 0) * outW + (1 * factor + 0)], 255);
    XCTAssertEqual(out[(1 * factor + 0) * outW + (1 * factor + 1)], 0);
    for (NSUInteger i = 0; i < outW * outH; ++i) {
        XCTAssertTrue(out[i] == 0 || out[i] == 255);
    }
    free(out);

    uint8_t corner[9] = {
        255, 255,   0,
        255,   0,   0,
          0,   0,   0,
    };
    XCTAssertTrue(LWWQXLCDRenderScaleX(corner, w, h, stride, factor, outW, outH, &out));
    XCTAssertEqual(out[(1 * factor + 0) * outW + (1 * factor + 0)], 0);
    free(out);

    LWWQXFillSolid(corner, stride, w, h, 255);
    XCTAssertTrue(LWWQXLCDRenderScaleX(corner, w, h, stride, factor, outW, outH, &out));
    for (NSUInteger i = 0; i < outW * outH; ++i) {
        XCTAssertEqual(out[i], 255);
    }
    free(out);

    uint8_t *bad = (uint8_t *)0x1;
    XCTAssertFalse(LWWQXLCDRenderScaleX(corner, w, h, stride, 4, w * 4, h * 4, &bad));
    XCTAssertTrue(bad == NULL);
    XCTAssertFalse(LWWQXLCDRenderScaleX(corner, w, h, stride, 2, 17, 18, &bad));
    XCTAssertTrue(bad == NULL);
}

- (void)testMMPX2xProducesPureTwoLevelOutputAndRejectsInvalidArgs {
    const NSUInteger w = 8, h = 8, stride = 8;
    uint8_t src[64] = { 0 };
    for (NSUInteger i = 0; i < 6; ++i) src[i * stride + i] = 255;
    for (NSUInteger x = 1; x < 6; ++x) src[4 * stride + x] = 255;
    for (NSUInteger y = 1; y < 6; ++y) src[y * stride + 5] = 255;

    uint8_t *out = NULL;
    XCTAssertTrue(LWWQXLCDRenderMMPX(src, w, h, stride, &out));
    XCTAssertTrue(out != NULL);
    for (NSUInteger i = 0; i < (w * 2) * (h * 2); ++i) {
        XCTAssertTrue(out[i] == 0 || out[i] == 255);
    }
    free(out);

    LWWQXFillSolid(src, stride, w, h, 255);
    XCTAssertTrue(LWWQXLCDRenderMMPX(src, w, h, stride, &out));
    for (NSUInteger i = 0; i < (w * 2) * (h * 2); ++i) XCTAssertEqual(out[i], 255);
    free(out);

    LWWQXFillSolid(src, stride, w, h, 0);
    XCTAssertTrue(LWWQXLCDRenderMMPX(src, w, h, stride, &out));
    for (NSUInteger i = 0; i < (w * 2) * (h * 2); ++i) XCTAssertEqual(out[i], 0);
    free(out);
    out = NULL;

    // Clamp-to-border regression: alternate solid ink / solid background so a
    // recycled heap block may hold the opposite luma. MMPX's right/bottom
    // 3-pixel border must never read past abgr and leak 255 into a blank frame.
    for (NSUInteger round = 0; round < 8; ++round) {
        LWWQXFillSolid(src, stride, w, h, 255);
        XCTAssertTrue(LWWQXLCDRenderMMPX(src, w, h, stride, &out));
        free(out);
        out = NULL;

        LWWQXFillSolid(src, stride, w, h, 0);
        XCTAssertTrue(LWWQXLCDRenderMMPX(src, w, h, stride, &out));
        for (NSUInteger i = 0; i < (w * 2) * (h * 2); ++i) XCTAssertEqual(out[i], 0);
        free(out);
        out = NULL;
    }

    uint8_t *bad = (uint8_t *)0x1;
    XCTAssertFalse(LWWQXLCDRenderMMPX(NULL, w, h, stride, &bad));
    XCTAssertTrue(bad == NULL);
}

- (void)testPadded159PixelStrideDoesNotBleedRows {
    // BBK4980 geometry: 159 visible dots with a 160-byte row stride. The
    // padded 160th column is always 0 and must not darken the rightmost dot.
    const NSUInteger w = 159, h = 96, stride = 160;
    uint8_t *src = (uint8_t *)calloc(stride * h, 1);
    LWWQXFillSolid(src, stride, w, h, 255);

    for (NSUInteger factor = 2; factor <= 3; ++factor) {
        NSUInteger ow = w * factor, oh = h * factor;
        uint8_t *out = NULL;
        XCTAssertTrue(LWWQXLCDRenderScaleX(src, w, h, stride, factor, ow, oh, &out));
        for (NSUInteger y = 0; y < oh; ++y) {
            XCTAssertEqual(out[y * ow + (w - 1) * factor + factor / 2], 255);
        }
        free(out);
    }

    uint8_t *mmpx = NULL;
    XCTAssertTrue(LWWQXLCDRenderMMPX(src, w, h, stride, &mmpx));
    for (NSUInteger y = 0; y < h * 2; ++y) {
        XCTAssertEqual(mmpx[y * (w * 2) + (w - 1) * 2], 255);
        XCTAssertEqual(mmpx[y * (w * 2) + (w - 1) * 2 + 1], 255);
    }
    free(mmpx);
    free(src);
}

- (void)testPixelAlignedDrawRectUsesIntegerDevicePixels {
    // 353 x 176.5 pt @3x -> 1059 x 529.5 px; 160x80 dots fit 6x6 px each.
    CGRect rect = LWWQXLCDPixelAlignedDrawRect(CGSizeMake(353.0, 176.5),
                                               160, 80, 3.0);
    XCTAssertEqual(rect.size.width * 3.0, 960.0);
    XCTAssertEqual(rect.size.height * 3.0, 480.0);
    XCTAssertEqual(rect.origin.x * 3.0, 49.0);
    XCTAssertEqual(rect.origin.y * 3.0, 24.0);
    XCTAssertLessThanOrEqual(CGRectGetMaxX(rect) * 3.0, 1058.0);
    XCTAssertLessThanOrEqual(CGRectGetMaxY(rect) * 3.0, 528.5);

    // BBK4980: 159 x 96 dots, 2x scale on a 400 x 260 pt surface.
    CGRect bbk = LWWQXLCDPixelAlignedDrawRect(CGSizeMake(400.0, 260.0),
                                              159, 96, 2.0);
    XCTAssertEqual(bbk.size.width * 2.0, 795.0);   // k = 5
    XCTAssertEqual(bbk.size.height * 2.0, 480.0);
    XCTAssertEqual(bbk.origin.x * 2.0, 2.0);
    XCTAssertEqual(bbk.origin.y * 2.0, 20.0);

    XCTAssertTrue(CGRectEqualToRect(LWWQXLCDPixelAlignedDrawRect(CGSizeZero, 160, 80, 3.0),
                                    CGRectZero));
}

- (void)testGrayImageMapsInkCoverageToBackgroundGray {
    const NSUInteger w = 4, h = 2;
    uint8_t alpha[w * h] = { 0, 255, 128, 0, 255, 0, 0, 255 };
    CGImageRef image = LWWQXLCDCreateGrayImage(alpha, w, h, 0xC1);
    XCTAssertTrue(image != NULL);

    uint8_t pixels[w * h] = { 0 };
    CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(pixels, w, h, 8, w, space,
                                             kCGBitmapByteOrderDefault);
    XCTAssertTrue(ctx != NULL);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
    XCTAssertEqual(pixels[0], 0xC1);
    XCTAssertEqual(pixels[1], 0x00);
    XCTAssertEqual(pixels[2], 0x60);  // 193 * (1 - 128/255) ≈ 96
    XCTAssertEqual(pixels[4], 0x00);
    CGContextRelease(ctx);
    CGColorSpaceRelease(space);
    CGImageRelease(image);
}

@end
