/* a1600_player.c - A1600 (.a16) player for STM32F4 + CubeMX HAL.
 *
 * Uses the A1600 decoder kernel extracted from the 061.dat firmware
 * (a1600_image.c, 40 KB, const -> flash) on top of the u'nSP core (unsp.c).
 * Only the compressed stream needs RAM: it lives in an 8 KB sliding window
 * (unsp_t.win) instead of the desktop build's 128 KB image array.
 *
 * Audio: I2S, 8 kHz, 16 bit, master TX, DMA.  One A1600 frame is 128 samples
 * (16 ms), so the DMA buffer is two frames and each half-transfer callback
 * decodes exactly one frame - no extra ring buffer, no drift.
 *
 * Sources:
 *   - built-in clip  demo_a16[] in flash (plays and loops after reset)
 *   - USART2 stream  'A' + u32 length, then one 256-byte block per 0x06 ack
 *                    (work/stream_a16.py implements the host side)
 *
 * Console (USART1, 115200 8N1, polled RX so no NVIC change is needed):
 *   h = help, p = play clip, s = stop, l = loop, S = stats, i = info,
 *   m = measure how fast one frame decodes (real time needs 62.5 frames/s)
 *
 * ── 和 emulator.c 共用同一份工程 ────────────────────────────────────────
 * 两个 Target 的编译清单完全一样，靠宏二选一：
 *   APP_FULL  = 1  -> 编译 emulator.c（整机模拟器），本文件被排除
 *   APP_A1600 = 1  -> 编译本文件（A1600 专用播放器）
 * 两个宏都不定义时（别的工程，比如 F407VE 那份）本文件照常编译，所以这个模块
 * 可以单独拿走用。
 */
#if !defined(APP_FULL) || !APP_FULL

#include <string.h>
#include <stdio.h>

#include "main.h"
#include "unsp.h"
#include "a1600.h"
#include "a1600_player.h"

extern const uint16_t a1600_image[];
extern const uint32_t a1600_image_count;
extern const uint16_t a1600_image_first;
extern const uint8_t  demo_a16[];
extern const uint32_t demo_a16_size;

/* hi2s2 / huart1 / huart2 come from the CubeMX project (see a1600_player.h) */

#define A1600_KERNEL_END  0xD200u
#define OUT_RATE          8000u
#define FRAME_SAMPLES     A1600_FRAME_SAMPLES      /* 128 */

#define WINDOW_WORDS      4096                     /* 8 KB sliding window */
#define STAGE_BYTES       12288                    /* 12 KB stream staging */
#define BLOCK_BYTES       256                      /* ack granularity */

static uint16_t window[WINDOW_WORDS];
/* The driver reads the stream through uint16_t* (then memcpy), and Keil's
 * memcpy/ldm needs 4-byte alignment, so back the byte staging buffer with
 * uint32_t storage instead of relying on a byte array's alignment. */
static uint32_t stage_store[(STAGE_BYTES + 3) / 4];
#define stage ((uint8_t *)(void *)stage_store)
static uint32_t stage_len, stream_total, stream_rx, stream_asked;
static uint8_t  streaming, stream_started, stream_done, stream_overflow;

static int16_t  half_buf[2][FRAME_SAMPLES];        /* ping-pong for the DMA */
static volatile uint8_t half_pending;
static a1600_t  dec;
static uint8_t  playing, loop_on = 1;
static int16_t  silence[FRAME_SAMPLES];

static uint32_t stat_frames, stat_silence, stat_err, stat_blocks, bench_frames;

static volatile uint8_t  rx_ring[512];
static volatile uint16_t rx_head, rx_tail;
static volatile uint8_t  rx_byte;          /* HAL_UART_Receive_IT target */

/* ---------------------------------------------------------------- console */
static void dbg(const char *s)
{
    HAL_UART_Transmit(&huart1, (uint8_t *)s, (uint16_t)strlen(s), 100);
}

static void dbg_num(const char *label, uint32_t v)
{
    char b[48];
    snprintf(b, sizeof b, "%s%lu\r\n", label, (unsigned long)v);
    dbg(b);
}

/* ------------------------------------------------------------- audio source */
int a1600_player_play_buffer(const uint8_t *data, uint32_t size)
{
    streaming = 0;
    if (a1600_start(&dec, data, size) < 0)
        return -1;
    playing = 1;
    return 0;
}

static int play_demo(void)
{
    int r = a1600_player_play_buffer(demo_a16, demo_a16_size);
    dbg(r == 0 ? "playing built-in clip\r\n" : "clip rejected\r\n");
    return r;
}

void a1600_player_stop(void)
{
    playing = 0;
    streaming = 0;
    memset(half_buf, 0, sizeof half_buf);
}

/* Set when the clip ended and should be restarted; the restart itself runs
 * from the main loop, not from the DMA interrupt (a1600_start() runs the
 * kernel for a while and has no business inside an ISR). */
static volatile uint8_t restart_pending;

/* Decode one frame into dst.  Returns 1 when real audio was produced. */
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
            if (loop_on)
                restart_pending = 1;        /* restarted by the main loop */
            else
                playing = 0;
        } else if (stream_done) {
            playing = 0;
            dbg("stream finished\r\n");
        }
    }
    return 0;
}

/* --------------------------------------------------------------- streaming */
enum { RX_IDLE, RX_LEN, RX_DATA };
static uint8_t rx_state, len_bytes[4];
static uint32_t len_n;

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
                stream_started = 0;
                stream_done = 0;
                stream_rx = stream_asked = 0;
                stage_len = 0;
                dbg("stream mode: send length + data\r\n");
            } else if (b == 'S') {
                a1600_player_stop();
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
        default:                                    /* RX_DATA */
            if (stream_rx >= stream_total) {
                stream_done = 1;
                break;
            }
            if (stage_len < STAGE_BYTES) {
                stage[stage_len++] = b;
                dec.file_words = stage_len / 2;
            } else {
                stream_overflow++;
            }
            stream_rx++;
            break;
        }
    }
}

/* The first bytes tell us whether the host sent the .a16 length field. */
static void stream_try_start(void)
{
    uint32_t declared, off = 0, size;
    if (rx_state != RX_DATA || stream_started || stage_len < 8)
        return;
    declared = (uint32_t)stage[0] | ((uint32_t)stage[1] << 8) |
               ((uint32_t)stage[2] << 16) | ((uint32_t)stage[3] << 24);
    if (declared == stream_total - 4)
        off = 4;
    memmove(stage, stage + off, stage_len - off);
    stage_len -= off;
    size = stage_len & ~1u;
    a1600_init_split(&dec, a1600_image, a1600_image_first, A1600_KERNEL_END,
                     window, WINDOW_WORDS);
    if (a1600_start(&dec, stage, size) < 0) {
        stat_err++;
        dbg("stream: not an A1600 file\r\n");
        streaming = 0;
        rx_state = RX_IDLE;
        return;
    }
    stream_started = 1;
    playing = 1;
    dbg_num("bitrate index=", (uint32_t)dec.param_index);
    dbg("streaming!\r\n");
}

static void stream_service(void)
{
    uint32_t pos, keep;
    if (!streaming || !stream_started)
        return;
    if (dec.file_pos > BLOCK_BYTES) {              /* slide the consumed part out */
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
        HAL_UART_Transmit(&huart2, (uint8_t *)"\x06", 1, 20);  /* ask the host */
    }
    if (stream_rx >= stream_total && rx_state == RX_DATA) {
        stream_done = 1;
        rx_state = RX_IDLE;
    }
}

/* ------------------------------------------------------------------ console */
static void stats(void)
{
    dbg_num("frames decoded=", stat_frames);
    dbg_num("silence frames=", stat_silence);
    dbg_num("decode errors=", stat_err);
    dbg_num("play seconds=", (stat_frames * FRAME_SAMPLES) / OUT_RATE);
    dbg_num("streaming=", streaming);
    dbg_num("stream bytes=", stream_rx);
    dbg_num("stream blocks=", stat_blocks);
    dbg_num("stream overflows=", stream_overflow);
    dbg_num("staging bytes=", stage_len);
    dbg_num("bitrate index=", (uint32_t)dec.param_index);
    dbg_num("frames per 200ms=", bench_frames);
}

static void console(void)
{
    /* USART1 has no NVIC enabled in this project, so poll it. */
    while (__HAL_UART_GET_FLAG(&huart1, UART_FLAG_RXNE)) {
        uint8_t c = (uint8_t)(huart1.Instance->DR & 0xFF);
        switch (c) {
        case 'h':
            dbg("A1600 player: p=play s=stop l=loop S=stats i=info m=bench\r\n"
                "stream: 'A' + u32 len, then 256-byte blocks after each 0x06\r\n");
            break;
        case 'p': play_demo(); break;
        case 's': a1600_player_stop(); dbg("stopped\r\n"); break;
        case 'l': loop_on ^= 1; dbg(loop_on ? "loop on\r\n" : "loop off\r\n"); break;
        case 'S': stats(); break;
        case 'i':
            dbg_num("kernel words=", a1600_image_count);
            dbg_num("kernel base=", a1600_image_first);
            dbg_num("window words=", WINDOW_WORDS);
            dbg_num("staging bytes=", STAGE_BYTES);
            dbg_num("demo bytes=", demo_a16_size);
            dbg_num("a1600_check(demo)=",
                    (uint32_t)a1600_check(demo_a16, demo_a16_size));
            break;
        case 'm': {
            uint32_t t0 = HAL_GetTick(), f = 0;
            int16_t tmp[FRAME_SAMPLES];
            play_demo();
            while (HAL_GetTick() - t0 < 200) {
                if (a1600_decode(&dec, tmp) <= 0)
                    play_demo();
                f++;
            }
            bench_frames = f;
            dbg_num("frames per 200 ms=", f);
            dbg_num("=> frames/s=", f * 5);
            dbg("real time needs 62.5 frames/s; >500 is comfortable\r\n");
            play_demo();
            break;
        }
        default: break;
        }
    }
}

/* ------------------------------------------------------------------- HAL ISRs */
void HAL_I2S_TxHalfCpltCallback(I2S_HandleTypeDef *hi2s)
{
    if (hi2s == &hi2s2) {
        fill_frame(half_buf[0]);           /* the half the DMA is not reading */
        half_pending = 1;
    }
}

void HAL_I2S_TxCpltCallback(I2S_HandleTypeDef *hi2s)
{
    if (hi2s == &hi2s2) {
        fill_frame(half_buf[1]);
        half_pending = 1;
        /* With a circular DMA the transfer never stops.  If the CubeMX DMA is
         * still in normal mode, restart it here so the audio keeps flowing
         * (the HAL has already put the handle back into READY state). */
        if (hi2s->hdmatx && hi2s->hdmatx->Init.Mode != DMA_CIRCULAR)
            HAL_I2S_Transmit_DMA(hi2s, (uint16_t *)half_buf,
                                 2 * FRAME_SAMPLES);
    }
}

void HAL_UART_RxCpltCallback(UART_HandleTypeDef *huart)
{
    if (huart == &huart2) {
        uint16_t next = (uint16_t)((rx_head + 1) & (sizeof rx_ring - 1));
        if (next != rx_tail)
            rx_ring[rx_head] = rx_byte, rx_head = next;
        else
            stream_overflow++;
        HAL_UART_Receive_IT(&huart2, (uint8_t *)&rx_byte, 1);
    }
}

void HAL_UART_ErrorCallback(UART_HandleTypeDef *huart)
{
    if (huart == &huart2)
        HAL_UART_Receive_IT(&huart2, (uint8_t *)&rx_byte, 1);
}

/* ---------------------------------------------------------------------- API */
int a1600_player_init(void)
{
    memset(silence, 0, sizeof silence);

    dbg("\r\n--- A1600 player ---\r\n");
    dbg_num("kernel words=", a1600_image_count);
    dbg_num("demo bytes=", demo_a16_size);
    dbg_num("a1600_check(demo)=",
            (uint32_t)a1600_check(demo_a16, demo_a16_size));

    a1600_init_split(&dec, a1600_image, a1600_image_first, A1600_KERNEL_END,
                     window, WINDOW_WORDS);
    if (play_demo() != 0)
        return -1;

    /* prefill both halves, then let the DMA run forever */
    fill_frame(half_buf[0]);
    fill_frame(half_buf[1]);
    HAL_I2S_Transmit_DMA(&hi2s2, (uint16_t *)half_buf, 2 * FRAME_SAMPLES);

    HAL_UART_Receive_IT(&huart2, (uint8_t *)&rx_byte, 1);
    dbg("h = help\r\n");
    return 0;
}

void a1600_player_service(void)
{
    if (restart_pending) {
        restart_pending = 0;
        play_demo();
    }
    console();
    stream_rx_pump();
    stream_try_start();
    stream_service();
}

#endif /* !defined(APP_FULL) || !APP_FULL */

