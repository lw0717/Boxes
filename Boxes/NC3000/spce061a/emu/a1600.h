/* a1600.h - SACM A1600 decoder driver.
 *
 * Runs the A1600 kernel that is already linked inside 061.dat (kernel entry
 * 0xB5D4 / 0xB5D6 / 0xB5E6 plus the 64-point FFT at 0xCFE8/0xD113) on top of the
 * u'nSP core, and hands back 8 kHz PCM.
 */
#ifndef A1600_H
#define A1600_H

#include "unsp.h"

/* The player maps the whole 64K-word address space through the core's ROM
 * window (RAM 0x0000-0x07FF and I/O 0x7000-0x7FFF stay reserved), so the
 * compressed stream can live in the otherwise unused area below 0x7000. */
#define A1600_ROM_BASE   0x0800      /* image[0] == address 0x0800 */
#define A1600_ROM_END    0xD200
#define A1600_STREAM_ADDR 0x0800
#define A1600_STREAM_LIMIT 0x7000    /* first I/O address */
#define A1600_IMAGE_WORDS (A1600_ROM_END - A1600_ROM_BASE)
#define A1600_FRAME_SAMPLES 128      /* 256-bit frame, 2 bits/sample */

/* Header layout of an .a16 resource:
 *   [u32 data length][u16 parameter][bitstream...]
 * The parameter word is always 0x80xx ("xx 80" in file order) where xx is the
 * bitrate/mode code minus 4, i.e. xx = 4..9 -> bitrate index 0..5.  The four
 * length bytes may be absent when the resource is stored without them, so the
 * loader also accepts a file that starts directly at the parameter word. */
#define A1600_PARAM_TAG   0x8000u
#define A1600_PARAM_MASK  0xFF00u
#define A1600_PARAM_MIN   0x04u          /* smallest xx */
#define A1600_PARAM_MAX   0x09u          /* largest xx  */
#define A1600_PARAM_BIAS  4              /* index = xx - 4 */

typedef struct {
    unsp_t cpu;
    int    param_index;              /* bitrate/mode index taken from the header */
    int    frames;
    uint32_t stream_end;             /* emulated address one past the stream */
    /* sliding input window (lets files larger than the window be decoded) */
    const uint16_t *file;            /* whole stream as words (header skipped) */
    uint32_t file_words;
    uint32_t file_pos;               /* next word of *file* to pull in */
    uint32_t win_words;              /* valid words currently in the window */
    uint16_t *window;                /* split layout: RAM window (else NULL) */
    uint32_t window_words;           /* its size in words (0 = default) */
    uint16_t *image;                 /* 0x10000-word array, or NULL when the
                                      * split flash-kernel/RAM-window layout is
                                      * used (see a1600_set_window) */
} a1600_t;

/* image must hold 0x10000 words (indexed by address). */
void a1600_init(a1600_t *d, const uint16_t *image);

/* Split layout for small MCUs: `kernel` is read-only (flash, indexed by
 * address - kernel_base, e.g. a1600_image[] with kernel_base 0x8200) and `win`
 * is a small RAM buffer mapped at A1600_STREAM_ADDR that holds the compressed
 * stream.  Use this instead of a1600_init()/a1600_load() with a 128 KB image. */
void a1600_init_split(a1600_t *d, const uint16_t *kernel, uint16_t kernel_base,
                      uint16_t kernel_end, uint16_t *win, uint32_t win_words);

/* Start decoding a raw .a16 stream held in memory (already header-checked by
 * a1600_check when the caller wants to).  `data` may live in flash or RAM and
 * is read word by word through the sliding window. */
int  a1600_start(a1600_t *d, const uint8_t *data, uint32_t size);

/* Format check.  Returns the bitrate index (0..5) when the buffer looks like an
 * A1600 stream, or a negative error code:
 *   -1 too short, -4 parameter word is not "xx 80" / xx out of range. */
int  a1600_check(const uint8_t *data, uint32_t size);

/* Load a raw .a16 file (the 4-byte length header is skipped automatically). */
int  a1600_load(a1600_t *d, uint16_t *image, const uint8_t *data, uint32_t size);

/* Decode one frame; returns the number of samples (0 when the stream is done). */
int  a1600_decode(a1600_t *d, int16_t out[A1600_FRAME_SAMPLES]);

#endif /* A1600_H */
