//
//  LWWQXLCDView.m
//  nc1020
//
//  Created by eric on 15/8/20.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXLCDView.h"
#import "LWWQXMachineBackend.h"
#import "LWWQXLCDDecoder.h"
#import "LWWQXLCDRenderer.h"
#import "LWDisplaySettings.h"
#import "UIColor+LW.h"
#import <QuartzCore/QuartzCore.h>

#define LCD_WIDTH 160
#define LCD_HEIGHT 80
// 1bpp 有效像素区：drawRect 按这 1600 字节展开（`每字节 8 像素`）。
#define WQX_LCD_BUFF_SIZE 1600
// 实际分配容量：NC3000 灰阶模式下 CopyLcdBuffer 会写 3200 字节（2bpp，
// 4 灰阶），drawRect 按 IsGreyMode 解码全部 3200 字节铺满 160x80；
// 1bpp 模式只写/解码前 1600 字节。按最大写入量分配避免灰阶下堆越界。
#define WQX_LCD_CAPACITY LWWQX_LCD_MAX_BYTES

@implementation LWWQXLCDView
{
    uint8_t *_wqcLcdBuffer;
    uint8_t *_iosLcdBuffer;
    // Last raw backend buffer + mode, used to skip redundant draws when the
    // emulated screen has not changed (common on idle/text screens).
    uint8_t *_lastWqcBuffer;
    BOOL _lastGreyMode;
    BOOL _lastMachineSleeping;
    BOOL _lastDrawValid;
    CGSize _lastDrawSize;
    // Byte -> expanded alpha lookup tables.  Decoding becomes a memcpy per
    // source byte instead of per-pixel bit shifts at 50fps.
    uint8_t _alpha1bpp[256 * 8];
    uint8_t _alpha2bpp[256 * 4];
    // Built once from _iosLcdBuffer; drawing a new CGImage every frame at
    // 50fps is unnecessary.  The data provider reads the buffer directly, so
    // pixel updates are visible without recreating the image.
    CGImageRef _lcdImage;
    UIImage *_lcdUIImage;
    UIColor *_backgroundColor;
    uint8_t _backgroundGray;
    // Optional upscaled frame (edge-aware / MMPX modes).
    LWLCDRenderMode _renderMode;
    UIImage *_enhancedUIImage;
    CGSize _enhancedSize;
    // Native LCD geometry from the backend. 160x80 (NC1020/NC3000) by default;
    // BBK4980 is 159x96. Derived buffers/masks are rebuilt when it changes.
    NSUInteger _pixelW, _pixelH;
    NSUInteger _lcd1bppBytes;   // ceil(_pixelW/8) * _pixelH
    NSUInteger _rawCapacity;    // grey 2bpp bytes or _lcd1bppBytes
    NSUInteger _iosCapacity;    // padded alpha bytes (_iosStride * _pixelH)
    NSUInteger _iosStride;      // byte-aligned alpha row stride (160)
}

- (void)invalidateEnhancedImage {
    _enhancedUIImage = nil;
    _enhancedSize = CGSizeZero;
}

// Build the small enhanced frame (2x/3x subpixels). It is later drawn into
// the same aligned rect as the pixel mode with nearest-neighbour scaling, so
// no mode leaves an uncovered border.
- (void)rebuildEnhancedImageForSize:(CGSize)size {
    NSUInteger outW = 0, outH = 0;
    uint8_t *alpha = NULL;

    if (_renderMode == LWLCDRenderModeMMPX) {
        outW = _pixelW * 2;
        outH = _pixelH * 2;
        if (!LWWQXLCDRenderMMPX(_iosLcdBuffer, _pixelW, _pixelH, _iosStride, &alpha)) {
            return;
        }
    } else {
        NSUInteger factor = (_renderMode == LWLCDRenderModeScale2x) ? 2 : 3;
        outW = _pixelW * factor;
        outH = _pixelH * factor;
        if (!LWWQXLCDRenderScaleX(_iosLcdBuffer, _pixelW, _pixelH, _iosStride,
                                  factor, outW, outH, &alpha)) {
            return;
        }
    }

    CGImageRef image = LWWQXLCDCreateGrayImage(alpha, outW, outH, _backgroundGray);
    free(alpha);
    if (!image) return;
    // UIImage handles UIKit's flipped drawRect: coordinate system.
    [self invalidateEnhancedImage];
    _enhancedUIImage = [UIImage imageWithCGImage:image];
    CGImageRelease(image);
    _enhancedSize = size;
}

- (void)displayModeDidChange:(NSNotification *)notification {
    LWLCDRenderMode mode = [LWDisplaySettings sharedManager].renderMode;
    if (mode == _renderMode) return;
    _renderMode = mode;
    [self invalidateEnhancedImage];
    [self setNeedsDisplay];
}

// (Re)allocate the raw/alpha buffers and rebuild the CGImage mask for the
// current backend geometry. Called from initVars and from setBackend:.
- (void)rebuildGeometryForWidth:(NSUInteger)w height:(NSUInteger)h {
    if (w == 0 || h == 0) { w = LCD_WIDTH; h = LCD_HEIGHT; }
    _pixelW = w;
    _pixelH = h;
    // 1bpp rows are byte-aligned: 159 px -> 20 bytes/row -> 160 alpha bytes
    // after 8x expansion. The alpha buffer and CGImage row stride MUST use the
    // padded 160, not 159, or each row overflows into the next and the picture
    // shifts/garbles (seen on BBK4980).
    NSUInteger rowBytes = (w + 7) / 8;
    NSUInteger alphaStride = rowBytes * 8;  // 160 for both 160x80 and 159x96
    _lcd1bppBytes = rowBytes * h;
    // NC3000 grey always uses the fixed 3200-byte capacity (160x80 2bpp).
    _rawCapacity = MAX(WQX_LCD_CAPACITY, _lcd1bppBytes);
    _iosCapacity = alphaStride * h;  // padded alpha bytes
    _iosStride = alphaStride;

    free(_wqcLcdBuffer);
    free(_lastWqcBuffer);
    free(_iosLcdBuffer);
    _wqcLcdBuffer = (uint8_t *)calloc(_rawCapacity, 1);
    _lastWqcBuffer = (uint8_t *)calloc(_rawCapacity, 1);
    _iosLcdBuffer = (uint8_t *)calloc(_iosCapacity, 1);

    if (_lcdImage) { CGImageRelease(_lcdImage); _lcdImage = NULL; }
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, _iosLcdBuffer,
                                                              _iosCapacity, NULL);
    // A CGImageMask maps sample 0 -> transparent and 0xFF -> opaque, which is
    // the OPPOSITE of the old CGBitmapContextImage(kCGImageAlphaOnly) path this
    // replaced. Decode [1,0] restores the original polarity for both 1bpp and
    // NC3000 4-grey data.
    const CGFloat decode[2] = { 1.0, 0.0 };
    _lcdImage = CGImageMaskCreate((size_t)_pixelW, (size_t)_pixelH, 8, 8,
                                  (size_t)_iosStride, provider, decode, false);
    CGDataProviderRelease(provider);
    _lcdUIImage = [UIImage imageWithCGImage:_lcdImage];
    [self invalidateEnhancedImage];
    _lastDrawValid = NO;
}

- (void)initVars {
    LWWQXLCDBuildAlphaTables(_alpha1bpp, _alpha2bpp);
    [self rebuildGeometryForWidth:LCD_WIDTH height:LCD_HEIGHT];

    _backgroundColor = [UIColor lcdBackgroundColor];
    CGFloat red = 0, green = 0, blue = 0, alpha = 0;
    if ([_backgroundColor getRed:&red green:&green blue:&blue alpha:&alpha]) {
        _backgroundGray = (uint8_t)llround(((red + green + blue) / 3.0) * 255.0);
    } else {
        _backgroundGray = 0xC1;
    }
    _renderMode = [LWDisplaySettings sharedManager].renderMode;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(displayModeDidChange:)
                                                 name:LWLCDRenderModeDidChangeNotification
                                               object:nil];
    self.opaque = YES;
    self.contentMode = UIViewContentModeRedraw;
}

- (id)init {
    if (self = [super init]) {
        [self initVars];
        return self;
    }
    return nil;
}

- (id)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        [self initVars];
        return self;
    }
    return nil;
}

// A different backend may have a completely different LCD payload.  Drop the
// cached snapshot so the next draw cannot reuse the previous machine's frame.
- (void)setBackend:(LWWQXMachineBackend *)backend {
    if (_backend != backend) {
        _backend = backend;
        CGSize px = backend ? [backend lcdPixelSize] : CGSizeMake(LCD_WIDTH, LCD_HEIGHT);
        [self rebuildGeometryForWidth:(NSUInteger)px.width height:(NSUInteger)px.height];
        _lastMachineSleeping = NO;
    }
}

- (void) dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    CGImageRelease(_lcdImage);
    _lcdImage = NULL;
    [self invalidateEnhancedImage];
    free(_wqcLcdBuffer);
    free(_lastWqcBuffer);
    free(_iosLcdBuffer);
    _wqcLcdBuffer = NULL;
    _lastWqcBuffer = NULL;
    _iosLcdBuffer = NULL;
}

// Draw an app-owned status pill over the emulated pixels.  It is deliberately
// outside the LCD buffer: sleep is a machine state reported by the backend,
// not something the firmware draws.
- (void)drawSleepingOverlayInRect:(CGRect)rect {
    NSString *title = @"休眠中";
    CGFloat fontSize = MIN(MAX(CGRectGetHeight(rect) * 0.16, 11.0), 20.0);
    UIFont *font = [UIFont boldSystemFontOfSize:fontSize];
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = NSTextAlignmentCenter;
    paragraph.lineBreakMode = NSLineBreakByClipping;
    NSDictionary *attributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: [UIColor whiteColor],
        NSParagraphStyleAttributeName: paragraph,
    };
    CGSize textSize = [title sizeWithAttributes:attributes];
    CGFloat padX = fontSize * 0.75;
    CGFloat padY = fontSize * 0.40;
    CGFloat badgeWidth = MIN(textSize.width + padX * 2.0, CGRectGetWidth(rect) - 8.0);
    CGFloat badgeHeight = MIN(textSize.height + padY * 2.0, CGRectGetHeight(rect) - 8.0);
    CGRect badge = CGRectMake(CGRectGetMidX(rect) - badgeWidth / 2.0,
                              CGRectGetMidY(rect) - badgeHeight / 2.0,
                              badgeWidth, badgeHeight);

    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);
    CGContextSetBlendMode(ctx, kCGBlendModeNormal);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:badge
                                                    cornerRadius:MIN(badgeHeight / 2.0, 8.0)];
    [[UIColor colorWithWhite:0.08 alpha:0.82] setFill];
    [path fill];
    [[UIColor colorWithWhite:1.0 alpha:0.22] setStroke];
    path.lineWidth = 1.0;
    [path stroke];

    // Center the line box inside the pill, not the pill's top-left corner.
    // UIKit's drawInRect: is top-aligned unless the rect matches the line box.
    CGFloat textHeight = MAX(textSize.height, font.lineHeight);
    CGRect textRect = CGRectMake(CGRectGetMinX(badge) + padX * 0.5,
                                 CGRectGetMidY(badge) - textHeight / 2.0,
                                 badgeWidth - padX,
                                 textHeight);
    [title drawInRect:textRect withAttributes:attributes];
    CGContextRestoreGState(ctx);
}

// Paint the emulated frame from the already-decoded alpha buffer.  The
// buffer may be from the previous successful copy (e.g. when copyLcdBuffer:
// failed because the simulation thread held the lock), so this stays a pure
// draw and never changes any cache bookkeeping.
- (void)drawLCDFrameWithSize:(CGSize)size sleeping:(BOOL)sleeping {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);

    CGContextSetBlendMode(ctx, kCGBlendModeClear);
    CGContextSetFillColorWithColor(ctx, [[UIColor clearColor] CGColor]);
    CGContextFillRect(ctx, self.bounds);

    CGContextSetBlendMode(ctx, kCGBlendModeNormal);
    CGContextSetFillColorWithColor(ctx, [_backgroundColor CGColor]);
    CGContextFillRect(ctx, self.bounds);
    CGContextRestoreGState(ctx);

    // Keep pixels style.
    CGContextSetAllowsAntialiasing(ctx, false);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);

    if (_lastDrawValid) {
        // Every mode draws into the same integer-device-pixel aligned rect,
        // so switching modes never changes the outer border.
        CGFloat scale = self.window ? self.window.screen.scale : UIScreen.mainScreen.scale;
        CGRect aligned = LWWQXLCDPixelAlignedDrawRect(size, _pixelW, _pixelH, scale);
        if (_renderMode == LWLCDRenderModePixel) {
            [_lcdUIImage drawInRect:aligned
                          blendMode:kCGBlendModeSourceOut
                              alpha:1.0f];
        } else {
            if (!_enhancedUIImage || !CGSizeEqualToSize(_enhancedSize, size)) {
                [self rebuildEnhancedImageForSize:size];
            }
            if (_enhancedUIImage) {
                [_enhancedUIImage drawInRect:aligned];
            } else {
                [_lcdUIImage drawInRect:aligned
                              blendMode:kCGBlendModeSourceOut
                                  alpha:1.0f];
            }
        }
    }

    if (sleeping) {
        [self drawSleepingOverlayInRect:self.bounds];
    }
}

// Only override drawRect: if you perform custom drawing.
// An empty implementation adversely affects performance during animation.
- (void)drawRect:(CGRect)rect {
    BOOL greyMode = NO;
    BOOL sleeping = self.backend ? [self.backend isMachineSleeping] : NO;
    BOOL copied = self.backend ? [self.backend copyLcdBuffer:_wqcLcdBuffer greyMode:&greyMode] : NO;
    if (!copied) {
        // Keep the pending LCD dirty flag: the simulation thread may simply
        // have held the lock, or the core may have no valid LCD address yet.
        // Paint the cached frame plus the sleep overlay anyway, and track the
        // new sleep state so a later successful copy does not repaint an
        // already-correct overlay.
        CGSize size = self.bounds.size;
        [self drawLCDFrameWithSize:size sleeping:sleeping];
        _lastMachineSleeping = sleeping;
        _lastDrawSize = size;
        if (!_lastDrawValid) {
            // A freshly created/rebuilt view has no cached frame to fall back
            // on, so a failed tryLock leaves a blank LCD with no redraw
            // scheduled while the emulated screen is static (e.g. right after
            // switching keyboard layouts). Retry once the core lock is free;
            // 16ms is deliberately off the runner's 20ms slice period to avoid
            // phase-locking onto the locked window.
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.016 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [weakSelf setNeedsDisplay];
            });
        }
        return;
    }
    // Tell the backend this frame is consumed.  The method re-checks the
    // buffer under the lock, so a change made after our copy stays dirty.
    [self.backend acknowledgeLcdChangesWithBuffer:_wqcLcdBuffer
                                         greyMode:greyMode
                                  machineSleeping:sleeping];

    CGSize size = self.bounds.size;
    size_t rawBytes = greyMode ? WQX_LCD_CAPACITY : _lcd1bppBytes;
    // The emulation loop only asks for a redraw when the backend reports a
    // change, but still compare the copied buffer so redundant decode and
    // CoreGraphics work is skipped.  layer.contents is checked so a discarded
    // backing store is repainted.  Sleep is part of the displayed state too.
    if (_lastDrawValid && self.layer.contents != nil &&
        (_renderMode == LWLCDRenderModePixel || _enhancedUIImage != nil) &&
        greyMode == _lastGreyMode &&
        sleeping == _lastMachineSleeping &&
        CGSizeEqualToSize(size, _lastDrawSize) &&
        memcmp(_wqcLcdBuffer, _lastWqcBuffer, rawBytes) == 0) {
        return;
    }

    LWWQXLCDDecodeFrame(_wqcLcdBuffer, _rawCapacity, greyMode,
                        _pixelW, _pixelH, _alpha1bpp, _alpha2bpp,
                        _iosLcdBuffer, _iosCapacity);
    [self invalidateEnhancedImage];

    memcpy(_lastWqcBuffer, _wqcLcdBuffer, rawBytes);
    _lastGreyMode = greyMode;
    _lastMachineSleeping = sleeping;
    _lastDrawValid = YES;
    _lastDrawSize = size;

    [self drawLCDFrameWithSize:size sleeping:sleeping];
}
@end
