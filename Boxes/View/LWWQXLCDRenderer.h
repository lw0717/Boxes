//
//  LWWQXLCDRenderer.h
//  Boxes
//
//  LCD display modes: nearest-neighbour pixel alignment, edge-aware
//  Scale2x/Scale3x, and MMPX 2x. Pure C / CoreGraphics; no UIKit dependency
//  so it can be unit-tested outside the app.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef NS_ENUM(NSInteger, LWLCDRenderMode) {
    /// 原版像素：整数设备像素对齐的最近邻放大（默认）。
    LWLCDRenderModePixel = 0,
    /// 边缘锐化 2×2（EPX/Scale2x + 对角棋盘格约束）。
    LWLCDRenderModeScale2x = 3,
    /// 边缘锐化 3×3（Scale3x + 对角棋盘格约束）。
    LWLCDRenderModeScale3x = 4,
    /// MMPX 2×（McGuire & Gagiu, JCGT 2021，MIT，见 MMPX/）。
    /// Values 3/4/5 are kept from earlier builds so persisted choices stay
    /// valid; other legacy values fall back to LWLCDRenderModePixel.
    LWLCDRenderModeMMPX = 5,
};

/// Edge-aware integer upscaling (EPX/Scale2x for `factor = 2`, Scale3x for
/// `factor = 3`). Each source dot becomes `factor * factor` pure black/white
/// subpixels, chosen from the surrounding cardinal and diagonal neighbours.
/// Only a true diagonal checkerboard connects a corner, so L-shaped stroke
/// junctions stay square instead of rounding into blobs. `outW` / `outH` must
/// equal `srcW * factor` / `srcH * factor`. Caller frees `*outAlpha`.
BOOL LWWQXLCDRenderScaleX(const uint8_t *src, NSUInteger srcW, NSUInteger srcH,
                          NSUInteger srcStride, NSUInteger factor,
                          NSUInteger outW, NSUInteger outH,
                          uint8_t **outAlpha);

/// MMPX 2x magnification (McGuire & Gagiu, JCGT 2021). Input is ink coverage
/// (0 = background, 255 = ink) with row stride `srcStride`; output is
/// `srcW * 2 * srcH * 2` ink-coverage bytes. Caller frees `*outAlpha`.
BOOL LWWQXLCDRenderMMPX(const uint8_t *src, NSUInteger srcW, NSUInteger srcH,
                        NSUInteger srcStride, uint8_t **outAlpha);

/// Convert an ink-coverage buffer into an opaque sRGB 8-bit-per-channel
/// CGImage: `gray = bgGray * (1 - alpha / 255)`. Caller releases the image.
CGImageRef LWWQXLCDCreateGrayImage(const uint8_t *alpha, NSUInteger width,
                                   NSUInteger height, uint8_t bgGray);

/// Largest integer device-pixel scale at which every source dot occupies an
/// identical k x k block and still fits in `boundsSize`. Returns the centred
/// draw rect in points, with origin and size aligned to the device pixel grid.
CGRect LWWQXLCDPixelAlignedDrawRect(CGSize boundsSize, NSUInteger pixelW,
                                    NSUInteger pixelH, CGFloat screenScale);

#ifdef __cplusplus
}
#endif
