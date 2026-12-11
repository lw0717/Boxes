//
//  LWWQXLCDView.m
//  nc1020
//
//  Created by eric on 15/8/20.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import "LWWQXLCDView.h"
#import "LWWQXMachineBackend.h"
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
#define IOS_LCD_BUFF_SIZE 1600*8

// NC3000 grey palette from the reference core (white -> black).  Alpha is
// inverted so a darker LCD level is more opaque, matching the 1bpp path.
static const uint8_t kGreyAlpha[4] = {255 - 245, 255 - 180, 255 - 105, 255 - 0};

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
}

- (void)initVars {
    _wqcLcdBuffer = (uint8_t *)malloc(WQX_LCD_CAPACITY);
    _lastWqcBuffer = (uint8_t *)malloc(WQX_LCD_CAPACITY);
    _iosLcdBuffer = (uint8_t *)malloc(IOS_LCD_BUFF_SIZE);
    memset(_lastWqcBuffer, 0, WQX_LCD_CAPACITY);

    for (int byte = 0; byte < 256; ++byte) {
        for (int j = 0; j < 8; ++j) {
            _alpha1bpp[byte * 8 + j] = (byte & (1 << (7 - j))) ? 0xFF : 0x00;
        }
        for (int j = 0; j < 4; ++j) {
            uint8_t value = (uint8_t)((byte >> (6 - j * 2)) & 0x03);
            _alpha2bpp[byte * 4 + j] = kGreyAlpha[value];
        }
    }

    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, _iosLcdBuffer,
                                                              IOS_LCD_BUFF_SIZE, NULL);
    // A CGImageMask maps sample 0 -> transparent and 0xFF -> opaque, which is
    // the OPPOSITE of the old CGBitmapContextImage(kCGImageAlphaOnly) path this
    // replaced.  Without the decode table below, sourceOut punches out lit
    // pixels instead of blank ones and the whole LCD renders inverted (black
    // background instead of grey).  Decode [1,0] restores the original polarity
    // for both 1bpp and NC3000 4-grey data.
    const CGFloat decode[2] = { 1.0, 0.0 };
    _lcdImage = CGImageMaskCreate(LCD_WIDTH, LCD_HEIGHT, 8, 8, LCD_WIDTH,
                                  provider, decode, false);
    CGDataProviderRelease(provider);
    _lcdUIImage = [UIImage imageWithCGImage:_lcdImage];

    _backgroundColor = [UIColor lcdBackgroundColor];
    // The view always paints its own background over the full bounds.
    self.opaque = YES;
    // A skipped frame must not leave a stale, stretched bitmap after rotation
    // or a size change.
    self.contentMode = UIViewContentModeRedraw;
}

- (id)init {
    if ([super init]) {
        [self initVars];
        return self;
    } else {
        return Nil;
    }
}

- (id)initWithFrame:(CGRect)frame {
    if ([super initWithFrame:frame]) {
        [self initVars];


        return self;
    } else {
        return Nil;
    }
}

// A different backend may have a completely different LCD payload.  Drop the
// cached snapshot so the next draw cannot reuse the previous machine's frame.
- (void)setBackend:(LWWQXMachineBackend *)backend {
    if (_backend != backend) {
        _backend = backend;
        _lastDrawValid = NO;
        _lastMachineSleeping = NO;
    }
}

- (void) dealloc {
    CGImageRelease(_lcdImage);
    _lcdImage = NULL;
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
        [_lcdUIImage drawInRect:CGRectMake(0, 0, size.width - 1, size.height - 1)
                      blendMode:kCGBlendModeSourceOut
                          alpha:1.0f];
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
        return;
    }
    // Tell the backend this frame is consumed.  The method re-checks the
    // buffer under the lock, so a change made after our copy stays dirty.
    [self.backend acknowledgeLcdChangesWithBuffer:_wqcLcdBuffer
                                         greyMode:greyMode
                                  machineSleeping:sleeping];

    CGSize size = self.bounds.size;
    size_t rawBytes = greyMode ? WQX_LCD_CAPACITY : WQX_LCD_BUFF_SIZE;
    // The emulation loop only asks for a redraw when the backend reports a
    // change, but still compare the copied buffer so redundant decode and
    // CoreGraphics work is skipped.  layer.contents is checked so a discarded
    // backing store is repainted.  Sleep is part of the displayed state too.
    if (_lastDrawValid && self.layer.contents != nil &&
        greyMode == _lastGreyMode &&
        sleeping == _lastMachineSleeping &&
        CGSizeEqualToSize(size, _lastDrawSize) &&
        memcmp(_wqcLcdBuffer, _lastWqcBuffer, rawBytes) == 0) {
        return;
    }

    if (greyMode) {
        // NC3000 4-grey mode: 3200 bytes, 2 bits per pixel (4 pixels/byte).
        // 3200 * 4 = 12800 = 160*80 alpha bytes, filling the whole screen.
        for (int i = 0; i < WQX_LCD_CAPACITY; ++i) {
            memcpy(_iosLcdBuffer + i * 4, _alpha2bpp + _wqcLcdBuffer[i] * 4, 4);
        }
    } else {
        // Normal 1bpp: 1600 bytes, 8 pixels/byte.
        for (int i = 0; i < WQX_LCD_BUFF_SIZE; ++i) {
            memcpy(_iosLcdBuffer + i * 8, _alpha1bpp + _wqcLcdBuffer[i] * 8, 8);
        }
    }

    // Erases first column pixels of the lcd buffer.
    for (int i = 0; i < LCD_HEIGHT; i++) {
        _iosLcdBuffer[i * LCD_WIDTH] = 0;
    }

    memcpy(_lastWqcBuffer, _wqcLcdBuffer, rawBytes);
    _lastGreyMode = greyMode;
    _lastMachineSleeping = sleeping;
    _lastDrawValid = YES;
    _lastDrawSize = size;

    [self drawLCDFrameWithSize:size sleeping:sleeping];
}
@end
