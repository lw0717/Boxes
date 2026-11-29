/* a1600.c - drive the firmware's A1600 decoder with the u'nSP core. */
#include "a1600.h"
#include <string.h>

#define RAM_OUT_BUF   0x011E        /* kernel scratch/output buffer, 128 words */
#define RET_ADDR      0x1000        /* sentinel "return address" inside RAM */

#define VAR_MODE      0x0437        /* 0 = banked stream, 1 = plain pointer */
#define VAR_STREAM    0x04C0        /* input stream pointer */
#define VAR_OUT       0x0439        /* output buffer pointer */
#define VAR_PARAM     0x0793        /* bitrate index parsed from the header */

#define FN_CLEAR      0xB5D4
#define FN_INIT       0xB5D6
#define FN_DECODE     0xB5E6

#define WINDOW_WORDS  (A1600_STREAM_LIMIT - A1600_STREAM_ADDR)   /* 0x6800 words */
#define WINDOW_MARGIN 64        /* refill when the kernel gets this close to the end */

static const uint8_t *find_header(const uint8_t *data, uint32_t size,
                                  uint32_t *stream_size, int *index);
static uint32_t call_fn(a1600_t *d, uint16_t addr, uint32_t budget);

static uint32_t window_words(const a1600_t *d)
{
    return d->window_words ? d->window_words : WINDOW_WORDS;
}

static uint16_t *window_base(a1600_t *d)
{
    if (d->window)
        return d->window;
    return d->image + (A1600_STREAM_ADDR - A1600_ROM_BASE);
}

/* Pull more of the file into the emulated window.  Called with the window empty
 * at load time, and later when the kernel's read pointer nears the window end:
 * the unread tail is moved to the start and [VAR_STREAM] is adjusted, so the
 * decoder keeps running seamlessly (the kernel only ever reads through
 * [VAR_STREAM] word by word). */
static void window_pull(a1600_t *d)
{
    uint16_t *base = window_base(d);
    uint32_t space = window_words(d) - d->win_words;
    uint32_t take = d->file_words - d->file_pos;
    if (take > space)
        take = space;
    if (!take)
        return;
    memcpy(base + d->win_words, d->file + d->file_pos, take * sizeof(uint16_t));
    d->file_pos += take;
    d->win_words += take;
}

static void window_pull_if_needed(a1600_t *d)
{
    uint16_t ptr = d->cpu.ram[VAR_STREAM];
    uint32_t used;
    if (d->file_pos >= d->file_words)
        return;
    if (ptr < A1600_STREAM_ADDR + WINDOW_MARGIN)
        return;
    used = ptr - A1600_STREAM_ADDR;
    if (used + WINDOW_MARGIN < d->win_words)
        return;                                   /* still enough ahead */
    if (d->win_words > used) {                    /* move the unread tail down */
        memmove(window_base(d), window_base(d) + used,
                (d->win_words - used) * sizeof(uint16_t));
        d->win_words -= used;
    } else {
        d->win_words = 0;
    }
    d->cpu.ram[VAR_STREAM] = A1600_STREAM_ADDR;
    window_pull(d);
}

static uint32_t call_fn(a1600_t *d, uint16_t addr, uint32_t budget)
{
    unsp_t *c = &d->cpu;
    c->r[0] = 0x07FF;
    c->r[7] = addr;
    /* emulate "call addr": push return address + SR */
    c->ram[0x07FF] = RET_ADDR;
    c->ram[0x07FE] = c->r[6];
    c->r[0] = 0x07FD;
    return unsp_run_until(c, RET_ADDR, budget);
}

void a1600_init(a1600_t *d, const uint16_t *image)
{
    memset(d, 0, sizeof(*d));
    d->cpu.rom = image;
    d->cpu.rom_base = A1600_ROM_BASE;
    d->cpu.rom_end = A1600_ROM_END;
}

/* Small-MCU layout: kernel straight out of flash, stream in a RAM window. */
void a1600_init_split(a1600_t *d, const uint16_t *kernel, uint16_t kernel_base,
                      uint16_t kernel_end, uint16_t *win, uint32_t win_words)
{
    memset(d, 0, sizeof(*d));
    d->cpu.rom = kernel;
    d->cpu.rom_base = kernel_base;
    d->cpu.rom_end = kernel_end;
    d->window = win;
    d->window_words = win_words;
    d->cpu.win = win;
    d->cpu.win_base = A1600_STREAM_ADDR;
    d->cpu.win_end = (uint16_t)(A1600_STREAM_ADDR + win_words);
    d->image = NULL;
}

/* Parse the header and start decoding; same contract as a1600_load() but
 * without needing a writable 0x10000-word image array. */
int a1600_start(a1600_t *d, const uint8_t *data, uint32_t size)
{
    uint32_t words, stream_size = 0;
    int index = 0;

    if (!data || size < 8)
        return -1;
    data = find_header(data, size, &stream_size, &index);
    if (!data)
        return -4;
    words = stream_size / 2;
    if (!words)
        return -1;

    d->file = (const uint16_t *)data;
    d->file_words = words;
    d->file_pos = 0;
    d->win_words = 0;

    call_fn(d, FN_CLEAR, 4000);
    d->cpu.ram[VAR_MODE] = 1;                     /* plain pointer mode */
    d->cpu.ram[VAR_STREAM] = A1600_STREAM_ADDR;
    window_pull(d);
    if (!call_fn(d, FN_INIT, 200000))
        return -2;
    d->param_index = d->cpu.ram[VAR_PARAM];
    if (d->param_index != index)
        d->param_index = index;
    d->frames = 0;
    return 0;
}

/* Locate the parameter word: skip the 4-byte length field when it really is one
 * (it equals size-4), otherwise accept a file that already starts at "xx 80". */
static const uint8_t *find_header(const uint8_t *data, uint32_t size,
                                  uint32_t *stream_size, int *index)
{
    uint16_t param;
    uint32_t declared;

    if (size >= 4) {
        declared = (uint32_t)data[0] | ((uint32_t)data[1] << 8) |
                   ((uint32_t)data[2] << 16) | ((uint32_t)data[3] << 24);
        if (declared == size - 4) {          /* normal .a16 with length field */
            data += 4;
            size -= 4;
        }
    }
    if (size < 2)
        return NULL;
    param = (uint16_t)(data[0] | (data[1] << 8));
    if ((param & A1600_PARAM_MASK) != A1600_PARAM_TAG)
        return NULL;                         /* not "xx 80" */
    if ((param & 0xFF) < A1600_PARAM_MIN || (param & 0xFF) > A1600_PARAM_MAX)
        return NULL;                         /* xx outside 04..09 */
    *index = (param & 0xFF) - A1600_PARAM_BIAS;
    *stream_size = size;
    return data;
}

int a1600_check(const uint8_t *data, uint32_t size)
{
    uint32_t stream_size = 0;
    int index = 0;
    if (!data || !size)
        return -1;
    if (!find_header(data, size, &stream_size, &index))
        return -4;
    return index;
}

int a1600_load(a1600_t *d, uint16_t *image, const uint8_t *data, uint32_t size)
{
    uint32_t words, stream_size = 0;
    int index = 0;
    if (size < 8)
        return -1;
    data = find_header(data, size, &stream_size, &index);
    if (!data)
        return -4;                  /* header is not "xx 80"                */
    words = stream_size / 2;
    if (!words)
        return -1;

    /* The stream may live anywhere (RAM, flash, SD); here the caller keeps the
     * whole file in memory and the driver pulls it into the emulated window in
     * chunks, so there is no size limit. */
    d->image = image;
    d->file = (const uint16_t *)data;   /* little-endian words, see note below */
    d->file_words = words;
    d->file_pos = 0;
    d->win_words = 0;

    call_fn(d, FN_CLEAR, 4000);                       /* clear kernel workspace */
    d->cpu.ram[VAR_MODE] = 1;                         /* plain pointer mode     */
    d->cpu.ram[VAR_STREAM] = A1600_STREAM_ADDR;
    window_pull(d);                                   /* first chunk            */
    if (!call_fn(d, FN_INIT, 200000))                 /* parse the file header  */
        return -2;
    d->param_index = d->cpu.ram[VAR_PARAM];
    if (d->param_index != index)    /* the kernel derives it from the same byte */
        d->param_index = index;
    d->frames = 0;
    return 0;
}

int a1600_decode(a1600_t *d, int16_t out[A1600_FRAME_SAMPLES])
{
    int i;
    unsp_t *c = &d->cpu;
    window_pull_if_needed(d);
    if (c->ram[VAR_STREAM] >= A1600_STREAM_ADDR + d->win_words &&
        d->file_pos >= d->file_words)
        return 0;                                     /* stream finished       */
    if (!call_fn(d, FN_DECODE, 400000))
        return -1;
    for (i = 0; i < A1600_FRAME_SAMPLES; i++)
        out[i] = (int16_t)c->ram[RAM_OUT_BUF + i];
    d->frames++;
    return A1600_FRAME_SAMPLES;
}
