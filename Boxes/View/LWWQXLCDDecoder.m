//
//  LWWQXLCDDecoder.m
//  Boxes
//

#import "LWWQXLCDDecoder.h"
#include <string.h>

const uint8_t LWWQXLCDGreyAlpha[4] = {255 - 245, 255 - 180, 255 - 105, 255 - 0};

NSUInteger LWWQXLCDAlphaStride(NSUInteger pixelWidth) {
    return ((pixelWidth + 7) / 8) * 8;
}

NSUInteger LWWQXLCD1bppBytes(NSUInteger pixelWidth, NSUInteger pixelHeight) {
    return ((pixelWidth + 7) / 8) * pixelHeight;
}

void LWWQXLCDBuildAlphaTables(uint8_t alpha1bpp[256 * 8], uint8_t alpha2bpp[256 * 4]) {
    for (int byte = 0; byte < 256; ++byte) {
        for (int j = 0; j < 8; ++j) {
            alpha1bpp[byte * 8 + j] = (byte & (1 << (7 - j))) ? 0xFF : 0x00;
        }
        for (int j = 0; j < 4; ++j) {
            uint8_t value = (uint8_t)((byte >> (6 - j * 2)) & 0x03);
            alpha2bpp[byte * 4 + j] = LWWQXLCDGreyAlpha[value];
        }
    }
}

BOOL LWWQXLCDDecodeFrame(const uint8_t *raw, size_t rawCapacity, BOOL greyMode,
                         NSUInteger pixelWidth, NSUInteger pixelHeight,
                         const uint8_t *alpha1bpp, const uint8_t *alpha2bpp,
                         uint8_t *dst, size_t dstCapacity) {
    if (!raw || !dst || !alpha1bpp || !alpha2bpp || pixelWidth == 0 || pixelHeight == 0) {
        return NO;
    }
    if (pixelWidth > NSUIntegerMax - 7 || pixelHeight > NSUIntegerMax / ((pixelWidth + 7) / 8 * 8)) {
        return NO;
    }
    NSUInteger stride = LWWQXLCDAlphaStride(pixelWidth);
    NSUInteger required = stride * pixelHeight;
    if (dstCapacity < required) return NO;

    memset(dst, 0, required);
    if (greyMode) {
        // NC3000 4-grey mode: 2 bits per pixel, 4 alpha bytes per raw byte.
        size_t greyBytes = MIN(rawCapacity, required / 4);
        for (size_t i = 0; i < greyBytes; ++i) {
            memcpy(dst + i * 4, alpha2bpp + raw[i] * 4, 4);
        }
    } else {
        // 1bpp: 8 alpha bytes per raw byte. Row-aligned stride keeps 159px
        // BBK4980 rows from bleeding into each other.
        NSUInteger rawBytes = LWWQXLCD1bppBytes(pixelWidth, pixelHeight);
        size_t limited = MIN((size_t)rawBytes, rawCapacity);
        for (size_t i = 0; i < limited; ++i) {
            memcpy(dst + i * 8, alpha1bpp + raw[i] * 8, 8);
        }
    }

    // NC1020/NC3000 (160x80, no padded column) historically erase the first
    // column of every row. BBK4980 is 159x96 with a padded 160-alpha row
    // stride; its raw byte 0 bit 7 is a real pixel (x=0) written by the core,
    // so erasing dst[row * stride] would blank a real 1-pixel left border.
    if (pixelWidth % 8 == 0) {
        for (NSUInteger row = 0; row < pixelHeight; ++row) {
            dst[row * stride] = 0;
        }
    }
    return YES;
}
