//
//  LWWQXLCDDecoder.h
//  Boxes
//
//  Pure LCD raw-buffer -> padded alpha-buffer decoding shared by
//  LWWQXLCDView and its unit tests. No UIKit / CoreGraphics dependency.
//

#import <Foundation/Foundation.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// NC3000 4-grey palette (white -> black): alpha is inverted so darker LCD
/// levels are more opaque, matching the 1bpp path.
extern const uint8_t LWWQXLCDGreyAlpha[4];

/// Build the 1bpp (8 alpha bytes/byte) and 2bpp (4 alpha bytes/byte) lookup tables.
void LWWQXLCDBuildAlphaTables(uint8_t alpha1bpp[256 * 8], uint8_t alpha2bpp[256 * 4]);

/// Raw byte count for a 1bpp frame of the given geometry (row-aligned).
NSUInteger LWWQXLCD1bppBytes(NSUInteger pixelWidth, NSUInteger pixelHeight);

/// Padded alpha row stride (a multiple of 8 pixels).
NSUInteger LWWQXLCDAlphaStride(NSUInteger pixelWidth);

/// Decode `raw` into `dst` (alpha bytes). Returns NO when `dstCapacity` is
/// too small for the geometry, or when pixelWidth/pixelHeight are zero.
/// For widths that are a multiple of 8 (no padded column, e.g. 160px
/// NC1020/NC3000), clears the first column of every row to preserve legacy
/// rendering. Padded 159px BBK4980 rows keep their first column, which is a
/// real pixel in the core's framebuffer.
BOOL LWWQXLCDDecodeFrame(const uint8_t *raw, size_t rawCapacity, BOOL greyMode,
                         NSUInteger pixelWidth, NSUInteger pixelHeight,
                         const uint8_t *alpha1bpp, const uint8_t *alpha2bpp,
                         uint8_t *dst, size_t dstCapacity);

#ifdef __cplusplus
}
#endif
