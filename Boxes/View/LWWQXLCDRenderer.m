//
//  LWWQXLCDRenderer.m
//  Boxes
//

#import "LWWQXLCDRenderer.h"
#import "MMPX/mmpx.h"
#include <limits.h>
#include <math.h>
#include <stdlib.h>

static void LWWQXFreeGrayData(void *info, const void *data, size_t size) {
    (void)info;
    (void)size;
    free((void *)data);
}

static inline uint8_t LWWQXInkBit(uint8_t v) {
    return v >= 128 ? 1 : 0;
}

BOOL LWWQXLCDRenderScaleX(const uint8_t *src, NSUInteger srcW, NSUInteger srcH,
                          NSUInteger srcStride, NSUInteger factor,
                          NSUInteger outW, NSUInteger outH,
                          uint8_t **outAlpha) {
    if (!outAlpha) return NO;
    *outAlpha = NULL;
    if (!src || srcW == 0 || srcH == 0 || srcStride < srcW ||
        srcH > NSUIntegerMax / srcStride ||
        (factor != 2 && factor != 3) || outW == 0 || outH == 0 ||
        srcW > NSUIntegerMax / factor || srcH > NSUIntegerMax / factor ||
        outW != srcW * factor || outH != srcH * factor ||
        outW > NSUIntegerMax / outH) {
        return NO;
    }

    uint8_t *dst = (uint8_t *)calloc(outW * outH, 1);
    if (!dst) return NO;
    const NSUInteger lastX = srcW - 1, lastY = srcH - 1;

    for (NSUInteger y = 0; y < srcH; ++y) {
        for (NSUInteger x = 0; x < srcW; ++x) {
            uint8_t vE = src[y * srcStride + x];
            uint8_t vB = y > 0 ? src[(y - 1) * srcStride + x] : vE;
            uint8_t vH = y < lastY ? src[(y + 1) * srcStride + x] : vE;
            uint8_t vD = x > 0 ? src[y * srcStride + x - 1] : vE;
            uint8_t vF = x < lastX ? src[y * srcStride + x + 1] : vE;
            uint8_t vA = (y > 0 && x > 0) ? src[(y - 1) * srcStride + x - 1] : vE;
            uint8_t vC = (y > 0 && x < lastX) ? src[(y - 1) * srcStride + x + 1] : vE;
            uint8_t vG = (y < lastY && x > 0) ? src[(y + 1) * srcStride + x - 1] : vE;
            uint8_t vI = (y < lastY && x < lastX) ? src[(y + 1) * srcStride + x + 1] : vE;

            uint8_t bE = LWWQXInkBit(vE), bB = LWWQXInkBit(vB);
            uint8_t bH = LWWQXInkBit(vH), bD = LWWQXInkBit(vD);
            uint8_t bF = LWWQXInkBit(vF), bA = LWWQXInkBit(vA);
            uint8_t bC = LWWQXInkBit(vC), bG = LWWQXInkBit(vG), bI = LWWQXInkBit(vI);
            uint8_t o[9];

            // Require the diagonal neighbour to match the centre so only a
            // true checkerboard (diagonal stroke) gets connected. Plain
            // Scale2x/3x also fills L-shaped stroke junctions, which turns
            // horizontal/vertical crossings into round blobs on 1bpp fonts.
            if (factor == 2) {
                if (bB != bH && bD != bF) {
                    o[0] = (bD == bB && bA == bE) ? vD : vE;
                    o[1] = (bB == bF && bC == bE) ? vF : vE;
                    o[2] = (bD == bH && bG == bE) ? vD : vE;
                    o[3] = (bH == bF && bI == bE) ? vF : vE;
                } else {
                    o[0] = o[1] = o[2] = o[3] = vE;
                }
            } else {
                // Scale3x: 3x3 subpixels from the 8 neighbours
                //   A B C / D E F / G H I
                BOOL nw = (bD == bB && bD != bH && bB != bF && bA == bE);
                BOOL ne = (bB == bF && bB != bD && bF != bH && bC == bE);
                BOOL sw = (bH == bD && bH != bF && bD != bB && bG == bE);
                BOOL se = (bH == bF && bH != bD && bF != bB && bI == bE);

                for (int k = 0; k < 9; ++k) o[k] = vE;
                if (bB != bH && bD != bF) {
                    if (nw) o[0] = vD;
                    if ((nw && bE != bC) || (ne && bE != bA)) o[1] = vB;
                    if (ne) o[2] = vF;
                    if ((sw && bE != bA) || (nw && bE != bG)) o[3] = vD;
                    if ((ne && bE != bI) || (se && bE != bC)) o[5] = vF;
                    if (sw) o[6] = vD;
                    if ((sw && bE != bI) || (se && bE != bG)) o[7] = vH;
                    if (se) o[8] = vF;
                }
            }

            for (NSUInteger j = 0; j < factor; ++j) {
                uint8_t *row = dst + (y * factor + j) * outW + x * factor;
                for (NSUInteger i = 0; i < factor; ++i) {
                    row[i] = o[j * factor + i];
                }
            }
        }
    }

    *outAlpha = dst;
    return YES;
}

BOOL LWWQXLCDRenderMMPX(const uint8_t *src, NSUInteger srcW, NSUInteger srcH,
                        NSUInteger srcStride, uint8_t **outAlpha) {
    if (!outAlpha) return NO;
    *outAlpha = NULL;
    if (!src || srcW == 0 || srcH == 0 || srcStride < srcW ||
        srcH > NSUIntegerMax / srcStride ||
        srcW > (NSUInteger)INT_MAX / 2 || srcH > (NSUInteger)INT_MAX / 2 ||
        srcW > NSUIntegerMax / 2 || srcH > NSUIntegerMax / 2 ||
        // up needs (2 * srcW) * (2 * srcH) * sizeof(uint32_t) bytes.
        (srcW * 2) > NSUIntegerMax / (srcH * 2) / sizeof(uint32_t)) {
        return NO;
    }
    NSUInteger w = srcW * 2, h = srcH * 2;
    uint32_t *abgr = (uint32_t *)malloc(srcW * srcH * sizeof(uint32_t));
    uint32_t *up = (uint32_t *)malloc(w * h * sizeof(uint32_t));
    uint8_t *dst = (uint8_t *)malloc(w * h);
    if (!abgr || !up || !dst) {
        free(abgr);
        free(up);
        free(dst);
        return NO;
    }
    // MMPX resolves ambiguous patterns assuming a dark foreground, so map
    // ink coverage (255 = ink) to darkness (0 = ink) before scaling.
    for (NSUInteger y = 0; y < srcH; ++y) {
        for (NSUInteger x = 0; x < srcW; ++x) {
            uint8_t darkness = (uint8_t)(255 - src[y * srcStride + x]);
            abgr[y * srcW + x] = 0xFF000000u | ((uint32_t)darkness << 16)
                               | ((uint32_t)darkness << 8) | darkness;
        }
    }
    mmpx_scale2x(abgr, up, (int)srcW, (int)srcH);
    for (NSUInteger i = 0; i < w * h; ++i) {
        dst[i] = (uint8_t)(255 - (up[i] & 0xFF));
    }
    free(abgr);
    free(up);
    *outAlpha = dst;
    return YES;
}

CGImageRef LWWQXLCDCreateGrayImage(const uint8_t *alpha, NSUInteger width,
                                   NSUInteger height, uint8_t bgGray) {
    if (!alpha || width == 0 || height == 0 || width > NSUIntegerMax / height ||
        width > SIZE_MAX / 3 || height > SIZE_MAX / (width * 3)) {
        return NULL;
    }
    size_t bytes = width * height * 3;
    uint8_t *rgb = (uint8_t *)malloc(bytes);
    if (!rgb) return NULL;

    uint8_t lut[256];
    for (int a = 0; a < 256; ++a) {
        lut[a] = (uint8_t)(bgGray - (bgGray * a + 127) / 255);
    }
    for (size_t i = 0; i < width * height; ++i) {
        uint8_t v = lut[alpha[i]];
        rgb[i * 3] = rgb[i * 3 + 1] = rgb[i * 3 + 2] = v;
    }

    // sRGB matches [UIColor lcdBackgroundColor] on wide-gamut displays.
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, rgb, bytes,
                                                              LWWQXFreeGrayData);
    CGImageRef image = CGImageCreate(width, height, 8, 24, width * 3, space,
                                     kCGBitmapByteOrderDefault, provider, NULL,
                                     false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
    if (!image) free(rgb);
    return image;
}

CGRect LWWQXLCDPixelAlignedDrawRect(CGSize boundsSize, NSUInteger pixelW,
                                    NSUInteger pixelH, CGFloat screenScale) {
    if (boundsSize.width <= 1.0 || boundsSize.height <= 1.0 ||
        pixelW == 0 || pixelH == 0) {
        return CGRectZero;
    }
    if (screenScale <= 0.0) screenScale = 1.0;
    CGFloat availW = (boundsSize.width - 1.0) * screenScale;
    CGFloat availH = (boundsSize.height - 1.0) * screenScale;
    CGFloat k = floor(MIN(availW / (CGFloat)pixelW, availH / (CGFloat)pixelH));
    if (k < 1.0) k = 1.0;

    CGFloat outWPx = (CGFloat)pixelW * k;
    CGFloat outHPx = (CGFloat)pixelH * k;
    CGFloat xPx = floor(((boundsSize.width * screenScale) - outWPx) / 2.0);
    CGFloat yPx = floor(((boundsSize.height * screenScale) - outHPx) / 2.0);
    return CGRectMake(xPx / screenScale, yPx / screenScale,
                      outWPx / screenScale, outHPx / screenScale);
}
