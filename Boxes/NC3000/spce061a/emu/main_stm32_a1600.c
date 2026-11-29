/* main_stm32_a1600.c - STM32F411 A1600 (.a16) player.
 *
 * This is the "just make it play" path: instead of emulating the whole 061.dat
 * firmware (see main_stm32.c), it runs only the A1600 decoder kernel that was
 * extracted from that firmware (a1600_image.c - byte-identical to the copy
 * inside 061.dat, verified against the desktop player) on top of the u'nSP
 * core, and sends the 8 kHz PCM it produces to I2S.
 *
 * Why it fits a 128 KB part: the desktop player needs one 0x10000-word (128 KB)
 * image array; here the kernel is read straight out of flash
 * (rom_base = 0x8200, 40 KB) and only the compressed stream sits in RAM, in an
 * 8 KB sliding window (unsp_t.win).  Verified on the host: the split layout
 * decodes byte-identically to the reference player.
 *
 * Two ways to make sound:
 *   1. built-in clip (demo_a16.c in flash) - plays and loops right after reset
 *   2. UART streaming on USART2: host sends 'A' + u32 length, then waits for a
 *      0x06 after which it sends one 256-byte block (work/stream_a16.py does
 *      this); the stream is the plain .a16 file.
 *
 * Debug console on USART1 (115200 8N1): h p s l S i m
 *
 * CubeMX: I2S2 master TX 16 bit 8 kHz, DMA1 Stream4 circular with half+full
 * interrupts; USART1 TX/RX, USART2 RX interrupt; clock 96-100 MHz.
 */
#include <string.h>
#include <stdio.h>

#include "main.h"
#include "unsp.h"
#include "a1600.h"

extern const uint16_t a1600_image[];
extern const uint32_t a1600_image_count;
extern const uint16_t a1600_image_first;      /* 0x8200 */
extern const uint8_t  demo_a16[];
extern const uint32_t demo_a16_size;

extern I2S_HandleTypeDef  hi2s2;
extern UART_HandleTypeDef huart1;             /* debug console */
extern UART_HandleTypeDef huart2;             /* stream input  */

#define KERNEL_END      0xD200u
#define OUT_RATE        8000u
#define FRAME_SAMPLES   A1600_FRAME_SAMPLES   /* 128 samples = 16 ms */

#define WINDOW_WORDS    4096                  /* 8 KB sliding input window */

#define STAGE_BYTES     12288                 /* 12 KB stream staging buffer */
#define BLOCK_BYTES     256                   /* host sends one block per ack */

static uint16_t window[WINDOW_WORDS];
static uint8_t  stage[STAGE_BYTES];
static uint32_t stage_len;                    /* bytes currently held */
static uint32_t stream_total, stream_rx, stream_asked;
static uint8_t  streaming, stream_hdr_done, stream_done, stream_overflow;

static int16_t  i2s_buf[2 * FRAME_SAMPLES];
static volatile uint8_t half_done, full_done;
static a1600_t  dec;
static uint8_t  playing = 1, loop = 1;
static int16_t  silence[FRAME_SAMPLES];

static uint32_t stat_frames, stat_silence, stat_err, stat_blocks;
static uint32_t bench_frames;

static volatile uint8_t  chip_rx_byte, dbg_rx_byte;
static volatile uint8_t  rx_ring[512];
static volatile uint16_t rx_head, rx_tail;

/* ---------------------------------------------------------------- debug UART */
static void dbg(const char *s)
{
    HAL_UART_Transmit(&huart1, (uint8_t *)s, (uint16_t)strlen(s), 50);
}

static void dbg_char(uint8_t c)
{
    HAL_UART_Transmit(&huart1, &c, 1, 50);
}

static void dbg_num(const char *label, uint32_t v)
{
    char b[48];
    snprintf(b, sizeof b, "%s%lu\r\n", label, (unsigned long)v);
    dbg(b);
}

/* ------------------------------------------------------------- audio source */
static void start_demo(void)
{
    streaming = 0;
    playing = 1;
    if (a1600_start(&dec, demo_a16, demo_a16_size) >= 0)
        dbg("playing built-in clip\r\n");
    else
        dbg("demo clip rejected\r\n");
}

/* Decode one frame into dst; returns 1 when real audio was produced.  At the
 * end of the built-in clip it restarts (loop), and in streaming mode it emits
 * silence until the host delivers the next block. */
static int fill_frame(int16_t *dst)
{
    int n = 0;
    if (playing)
        n = a1600_decode(&dec, dst);
    if (n == FRAME_SAMPLES) {
        stat_frames++;
        return 1;
    }
    if (n < 0)
        stat_err++;
    memcpy(dst, silence, sizeof silence);
    stat_silence++;
    if (n == 0 && playing) {
        if (!streaming) {
            if (loop)
                start_demo();
        } else if (stream_done) {
            playing = 0;
            dbg("stream finished\r\n");
        }
    }
    return 0;
}

/* --------------------------------------------------------------- streaming */
/* Host protocol (all on USART2):
 *   'A' <u32 length LE>          switch to streaming mode
 *   then the plain .a16 file in 256-byte blocks: the firmware sends one 0x06
 *   for every block it can take, the host answers with that block.
 *   'S' (only before the first data byte) aborts.
 * ------------------------------------------------------------------------- */
enum { RX_IDLE, RX_LEN, RX_DATA };

static uint8_t  rx_state;
static uint8_t  len_bytes[4];
static uint32_t len_n;

static void streaming_note(void)
{
    dbg("stream mode: send length + data\r\n");
}

static void stream_rx_pump(void)
{
    while (rx_head != rx_tail) {
        uint8_t b = rx_ring[rx_tail];
        rx_tail = (uint16_t)((rx_tail + 1) & (sizeof rx_ring - 1));
        switch (rx_state) {
        case RX_IDLE:
            if (b == 'A') {
                rx_state = RX_LEN;
                len_n = 0;
                streaming = 1;
                stream_hdr_done = 0;
                stream_done = 0;
                stream_rx = stream_asked = 0;
                stage_len = 0;
                streaming_note();
            } else if (b == 'S') {
                playing = 0;
                dbg("stopped\r\n");
            }
            break;
        case RX_LEN:
            len_bytes[len_n++] = b;
            if (len_n == 4) {
                stream_total = (uint32_t)len_bytes[0] |
                               ((uint32_t)len_bytes[1] << 8) |
                               ((uint32_t)len_bytes[2] << 16) |
                               ((uint32_t)len_bytes[3] << 24);
                dbg_num("stream length=", stream_total);
                rx_state = RX_DATA;
            }
            break;
        default:                                  /* RX_DATA */
            if (stream_rx >= stream_total) {
                stream_done = 1;
                break;                            /* ignore trailing bytes */
            }
            if (stage_len < STAGE_BYTES) {
                stage[stage_len++] = b;
                dec.file_words = stage_len / 2;   /* the whole words are visible */
            } else {
                stream_overflow++;
            }
            stream_rx++;
            break;
        }
    }
}

/* First bytes decide the header layout; then hand the buffer to the driver. */
static void stream_try_start(void)
{
    uint32_t declared, off = 0, size;
    if (rx_state != RX_DATA || stream_hdr_done)
        return;
    if (stage_len < 8)
        return;
    declared = (uint32_t)stage[0] | ((uint32_t)stage[1] << 8) |
               ((uint32_t)stage[2] << 16) | ((uint32_t)stage[3] << 24);
    if (declared == stream_total - 4)
        off = 4;                              /* drop the 4-byte length field */
    memmove(stage, stage + off, stage_len - off);
    stage_len -= off;
    size = stage_len & ~1u;                   /* keep the driver word aligned */
    a1600_init_split(&dec, a1600_image, a1600_image_first, KERNEL_END,
                     window, WINDOW_WORDS);
    if (a1600_start(&dec, stage, size) < 0) {
        stat_err++;
        dbg("stream: not an A1600 file\r\n");
        streaming = 0;
        rx_state = RX_IDLE;
        return;
    }
    stream_hdr_done = 1;
    playing = 1;
    dbg_num("bitrate index=", (uint32_t)dec.param_index);
    dbg("streaming!\r\n");
}

static void stream_service(void)
{
    uint32_t pos, keep;
    if (!streaming || !stream_hdr_done)
        return;
    if (dec.file_pos > BLOCK_BYTES) {         /* slide the consumed part out */
        pos = dec.file_pos;
        keep = (dec.file_words > pos) ? dec.file_words - pos : 0;
        memmove(stage, stage + pos * 2, keep * 2);
        stage_len = keep * 2;
        dec.file = (const uint16_t *)(const void *)stage;
        dec.file_words = keep;
        dec.file_pos = 0;
    }
    while (!stream_done && stream_asked + BLOCK_BYTES <= stream_total &&
           stage_len <= STAGE_BYTES - BLOCK_BYTES) {
        stream_asked += BLOCK_BYTES;
        stat_blocks++;
        dbg_char(0x06);                       /* "send one 256-byte block" */
    }
    if (stream_rx >= stream_total && rx_state == RX_DATA) {
        stream_done = 1;
        rx_state = RX_IDLE;
    }
}

/* ------------------------------------------------------------------ console */
static void help(void)
{
    dbg("A1600 player\r\n"
        "  p = play built-in clip   s = stop   l = loop on/off\r\n"
        "  S = stats   i = info   m = measure decode speed\r\n"
        "  streaming: 'A' + u32 length, then one 256-byte block per 0x06\r\n");
}

static void stats(void)
{
    dbg_num("frames decoded=", stat_frames);
    dbg_num("silence frames=", stat_silence);
    dbg_num("decode errors=", stat_err);
    dbg_num("play seconds=", (stat_frames * FRAME_SAMPLES) / OUT_RATE);
    dbg_num("streaming=", streaming);
    dbg_num("stream bytes in=", stream_rx);
    dbg_num("stream blocks=", stat_blocks);
    dbg_num("stream overflows=", stream_overflow);
    dbg_num("staging bytes=", stage_len);
    dbg_num("bitrate index=", (uint32_t)dec.param_index);
    dbg_num("speed frames/200ms=", bench_frames);
}

void HAL_UART_RxCpltCallback(UART_HandleTypeDef *huart)
{
    if (huart == &huart2) {
        uint16_t next = (uint16_t)((rx_head + 1) & (sizeof rx_ring - 1));
        if (next != rx_tail) {
            rx_ring[rx_head] = chip_rx_byte;
            rx_head = next;
        } else {
            stream_overflow++;                    /* host sent too fast */
        }
        HAL_UART_Receive_IT(&huart2, (uint8_t *)&chip_rx_byte, 1);
        return;
    }
    if (huart == &huart1) {
        switch (dbg_rx_byte) {
        case 'h': help(); break;
        case 'p': start_demo(); break;
        case 's': playing = 0; streaming = 0; dbg("stopped\r\n"); break;
        case 'l': loop ^= 1; dbg(loop ? "loop on\r\n" : "loop off\r\n"); break;
        case 'S': stats(); break;
        case 'i':
            dbg_num("kernel words=", a1600_image_count);
            dbg_num("kernel base=", a1600_image_first);
            dbg_num("kernel end=", KERNEL_END);
            dbg_num("window words=", WINDOW_WORDS);
            dbg_num("staging bytes=", STAGE_BYTES);
            dbg_num("demo bytes=", demo_a16_size);
            dbg_num("a1600_check(demo)=",
                    (uint32_t)a1600_check(demo_a16, demo_a16_size));
            dbg_num("param index=", (uint32_t)dec.param_index);
            break;
        case 'm': {
            uint32_t t0 = HAL_GetTick(), f = 0;
            int16_t tmp[FRAME_SAMPLES];
            start_demo();
            while (HAL_GetTick() - t0 < 200) {
                if (a1600_decode(&dec, tmp) <= 0)
                    start_demo();
                f++;
            }
            bench_frames = f;
            dbg_num("frames per 200 ms=", f);
            dbg_num("=> frames/s=", f * 5);
            dbg("need 62.5 frames/s for 8 kHz real time\r\n");
            a1600_start(&dec, demo_a16, demo_a16_size);
            break;
        }
        default: break;
        }
        HAL_UART_Receive_IT(&huart1, (uint8_t *)&dbg_rx_byte, 1);
    }
}

void HAL_I2S_TxHalfCpltCallback(I2S_HandleTypeDef *hi2s)
{
    (void)hi2s;
    half_done = 1;
}

void HAL_I2S_TxCpltCallback(I2S_HandleTypeDef *hi2s)
{
    (void)hi2s;
    full_done = 1;
}

/* --------------------------------------------------------------------- init */
void player_init(void)
{
    memset(silence, 0, sizeof silence);
    dbg("\r\nA1600 player (STM32F411)\r\n");
    dbg_num("  kernel words=", a1600_image_count);
    dbg_num("  demo clip bytes=", demo_a16_size);
    dbg_num("  a1600_check(demo)=",
            (uint32_t)a1600_check(demo_a16, demo_a16_size));
    start_demo();
    fill_frame(i2s_buf);                       /* prefill both DMA halves */
    fill_frame(i2s_buf + FRAME_SAMPLES);
}

int main(void)
{
    HAL_Init();
    SystemClock_Config();
    MX_GPIO_Init();
    MX_DMA_Init();
    MX_I2S2_Init();
    MX_USART1_UART_Init();
    MX_USART2_UART_Init();

    HAL_UART_Receive_IT(&huart1, (uint8_t *)&dbg_rx_byte, 1);
    HAL_UART_Receive_IT(&huart2, (uint8_t *)&chip_rx_byte, 1);

    player_init();
    HAL_I2S_Transmit_DMA(&hi2s2, (uint16_t *)i2s_buf, 2 * FRAME_SAMPLES);

    for (;;) {
        if (half_done) {
            half_done = 0;
            fill_frame(i2s_buf);
        }
        if (full_done) {
            full_done = 0;
            fill_frame(i2s_buf + FRAME_SAMPLES);
        }
        stream_rx_pump();
        stream_try_start();
        stream_service();
    }
}
