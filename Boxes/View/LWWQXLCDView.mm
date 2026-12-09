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
#define WQX_LCD_CAPACITY 3200
#define IOS_LCD_BUFF_SIZE 1600*8

@implementation LWWQXLCDView
{
    uint8_t *_wqcLcdBuffer;
    uint8_t *_iosLcdBuffer;
    // Built once from _iosLcdBuffer; drawing a new CGImage every frame at
    // 50fps is unnecessary.  The data provider reads the buffer directly, so
    // pixel updates are visible without recreating the image.
    CGImageRef _lcdImage;
    UIImage *_lcdUIImage;
    UIColor *_backgroundColor;
    UIColor *_foregroundColor;
}

- (void)initVars {
    _wqcLcdBuffer = (uint8_t *)malloc(WQX_LCD_CAPACITY);
    _iosLcdBuffer = (uint8_t *)malloc(IOS_LCD_BUFF_SIZE);

    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, _iosLcdBuffer,
                                                              IOS_LCD_BUFF_SIZE, NULL);
    // Alpha-only images must be created as masks; CGImageCreate returns NULL
    // for the kCGImageAlphaOnly / NULL-colorspace combination.
    _lcdImage = CGImageMaskCreate(LCD_WIDTH, LCD_HEIGHT, 8, 8, LCD_WIDTH,
                                  provider, NULL, false);
    CGDataProviderRelease(provider);
    _lcdUIImage = [UIImage imageWithCGImage:_lcdImage];

    _backgroundColor = [UIColor lcdBackgroundColor];
    _foregroundColor = [UIColor blackColor];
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

- (void) dealloc {
    CGImageRelease(_lcdImage);
    _lcdImage = NULL;
    free(_wqcLcdBuffer);
    free(_iosLcdBuffer);
    _wqcLcdBuffer = NULL;
    _iosLcdBuffer = NULL;
}

// Only override drawRect: if you perform custom drawing.
// An empty implementation adversely affects performance during animation.
- (void)drawRect:(CGRect)rect {

    BOOL greyMode = NO;
    BOOL copied = self.backend ? [self.backend copyLcdBuffer:_wqcLcdBuffer greyMode:&greyMode] : NO;
    if (!copied) return;

    if (greyMode) {
        // NC3000 4-grey mode: 3200 bytes, 2 bits per pixel (4 pixels/byte).
        // Mirrors the reference core's display.cpp grey decoder:
        //   value = (buf[i] >> (6 - j*2)) & 0x03;  pos = i*4 + j
        // 3200 bytes * 4 pixels = 12800 = 160*80, filling the whole screen.
        // The core's grey palette is {245,180,105,0} (white->black); map it to
        // alpha as (255 - level) so darker pixels are more opaque, matching the
        // 1bpp path where a set bit (a "black" pixel) becomes 0xFF.
        static const uint8_t kGreyAlpha[4] = {255 - 245, 255 - 180, 255 - 105, 255 - 0};
        const int greyBytes = WQX_LCD_CAPACITY;  // 3200
        for (int i = 0; i < greyBytes; ++i) {
            uint8_t p = _wqcLcdBuffer[i];
            for (int j = 0; j < 4; ++j) {
                uint8_t value = (uint8_t)((p >> (6 - j * 2)) & 0x03);
                int pos = i * 4 + j;
                if (pos < IOS_LCD_BUFF_SIZE) {
                    _iosLcdBuffer[pos] = kGreyAlpha[value];
                }
            }
        }
    } else {
        // Normal 1bpp: 1600 bytes, 8 pixels/byte.
        int index = 0;
        for (int i=0; i<WQX_LCD_BUFF_SIZE; i++) {
            uint8_t p = _wqcLcdBuffer[i];
            for (int j=0; j<8; j++) {
                _iosLcdBuffer[index++] = (uint8_t) ((p & (1 << (7 - j))) != 0 ? 0xFF : 0x00);
            }
        }
    }

    // Erases first column pixels of the lcd buffer.
    for (int i=0; i<LCD_HEIGHT; i++) {
        _iosLcdBuffer[i*LCD_WIDTH] = 0;
    }

    CGContextRef ctx = UIGraphicsGetCurrentContext();
    [_backgroundColor setFill];
    CGContextSaveGState(ctx);

    CGContextSetBlendMode(ctx, kCGBlendModeClear);
    CGContextSetFillColorWithColor(ctx, [[UIColor clearColor] CGColor]);
    CGContextFillRect(ctx, rect);

    CGContextSetBlendMode(ctx, kCGBlendModeNormal);
    CGContextSetFillColorWithColor(ctx, [_backgroundColor CGColor]);
    CGContextFillRect(ctx, rect);
    CGContextRestoreGState(ctx);

    // Keep pixels style.
    CGContextSetAllowsAntialiasing(ctx, false);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);

    [_lcdUIImage drawInRect:CGRectMake(0, 0, rect.size.width-1, rect.size.height-1)
                  blendMode:kCGBlendModeSourceOut
                      alpha:1.0f];

}
@end
