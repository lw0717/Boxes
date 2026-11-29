/* nc3000_dsp.h - the *host* side of the NC3000 <-> SPCE061A link.
 *
 * Every function here mirrors one routine inside NC3KSYSNOR.nor, so the
 * emulated 061 sees exactly the byte sequences the real NC3000 sends:
 *
 *   NC3000 (SPDC1064)                     routine (bank0 / CPU address)
 *   ---------------------------------------------------------------------
 *   wait for the 061's ready line         $FABE   (polls IO 0x0E bit4)
 *   send one byte                         $FB1C   (poll $3B bit5, write $3A)
 *   receive one byte                      $FB49   (poll $3C bit4, read $3A)
 *   link handshake   0xBB 0x0A / 0xBB 0xFA  $F9E9
 *   stop  with ack   0xAA 0x00 -> 0xAA 0x00 $FA44
 *   sleep            0xAA 0x01 (no ack)     $FA71
 *   end              0xAA 0x02 (no ack)     $FA83
 *   end   with ack   0xAA 0x03 -> 0xAA 0x00 $FA98
 *   start decoder    0x99 <param>           $FAE3   (bank0B: $9AC1)
 *   volume           0x44 <0..max>          $FAEE   (max = RAM 0x0A98)
 *   speed            0x55 <table[i]>        $FB01   (table 06 09 0C 0F 12)
 *   stream block     0x33 + 15 bytes        $FC7D   (STREAM_CMD2)
 *   stream packet    0x22 + len + payload   $FCB6   (STREAM_CMD1)
 *   TTS record       0x11 0x03 r3 cnt r4    bank0B $9B27..$9B63
 *   TTS header       0x11 0x01 <count>      bank0B $9AFA..$9B0F
 *   feed/eof         "ring drained" then more data (IOB14 low pulse)
 *
 * The 061 drives its ready/busy line on port B bit14 (the firmware clears
 * 0xBFFF of P_IOB_Buffer in its packet sink, and $CD02 tests the same bit),
 * and it samples port B bit2 as "host can take data" while sending.
 */
#ifndef NC3000_DSP_H
#define NC3000_DSP_H

#include <stdint.h>
#include "spce061a.h"

#define N3_RXQ 256

typedef struct {
    spce_t  *m;                 /* the emulated SPCE061A */
    uint8_t  rx[N3_RXQ];        /* bytes the 061 sent to the host */
    uint32_t rx_head, rx_tail;
    uint32_t rx_overrun;

    uint32_t gap;               /* emulated instructions between bytes */
    uint32_t steps;             /* total emulated instructions run */

    /* audio pacing (same policy as the proven streaming host) */
    uint32_t fire_every, fire_count, fires_held;
    /* 1 = never hold the audio FIQ when the decode buffer looks drained.
     * The hold was tuned for A1600; for S200 the refill itself is driven by
     * the same FIQ, so holding it stalls the DAC and produces "flat" samples. */
    uint32_t no_hold;
    /* Advance the peripheral clock only once every N instructions - lets a host
     * slow the audio clock down relative to the CPU without touching the
     * firmware's own TimerA programming. */
    uint32_t tick_div;

    /* 1 = the *host* drives the DAC clock (spce_timer_fire_audio) instead of
     * audio_pace() counting instructions.  Needed by the NC3000 emulator: the
     * firmware's UART polling hands the 061 far more instructions than its
     * 4.8:1 crystal ratio, which would otherwise make the audio run fast and
     * turn speech into noise.  Standalone tools leave this 0. */
    uint32_t audio_off;

    /* diagnostics */
    uint32_t sent, recvd, timeouts;
    uint8_t  hist[4];           /* last bytes sent */
} nc3000_link_t;

void n3_init(nc3000_link_t *l, spce_t *m, uint32_t gap);
void n3_run(nc3000_link_t *l, uint32_t steps);
void n3_run_steps(nc3000_link_t *l, uint32_t steps);   /* alias, no audio gating */

/* ---- 可选的 dynarec 加速器（x86-64）-------------------------------------
 * 引擎本体在 emu/unsp_jit_x64.c；入口由主程序用 n3_set_jit() 注册进来：
 *   - 注册了且 `NC3_JIT=1` → n3_run_steps() 先让 JIT 跑（JIT 内部逐条调用
 *     与解释器**同一个** pre/post 钩子，返回条数），剩下的照旧走解释器；
 *   - 没注册（老工装 tcc 的 word.exe / s200_map.exe … 只链 nc3000_dsp.c + unsp.c）
 *     或 JIT 不可用（32 位 / 非 x86-64）→ 全解释器，行为一字不变。
 */
typedef struct n3_jit_ops {
    void *(*create)(void);
    void  (*destroy)(void *j);
    void  (*set_hooks)(void *j, void (*pre)(void *ctx), void (*post)(void *ctx), void *ctx);
    void  (*reset)(void *j);
    uint32_t (*run)(void *j, unsp_t *cpu, uint32_t budget);
    uint32_t (*run_one)(void *j, unsp_t *cpu, uint32_t budget);
    void  (*stats)(void *j, uint32_t *blocks, uint32_t *bytes, uint32_t *flushes);
} n3_jit_ops;
void n3_set_jit(const n3_jit_ops *ops);
/* 丢掉已翻译的块（换固件 / 重新 init 之前必须调用）*/
void n3_jit_reset(void);
/* 诊断：已翻译块数 / 代码缓存用量 / 缓存清空次数（没启用时都是 0）*/
void n3_jit_stats(uint32_t *blocks, uint32_t *bytes, uint32_t *flushes);

/* --- primitives (BIOS routines) --------------------------------------- */
int  n3_ready(nc3000_link_t *l);                    /* $FABE: 1 = ready    */
int  n3_send(nc3000_link_t *l, uint8_t b);          /* $FB1C: 1 = accepted */
int  n3_recv(nc3000_link_t *l, uint8_t *b);         /* $FB49: 1 = got byte */
void n3_flush_rx(nc3000_link_t *l);

/* --- commands ---------------------------------------------------------- */
int  n3_link(nc3000_link_t *l);                     /* 0xBB 0x0A           */
int  n3_stop_ack(nc3000_link_t *l);                 /* 0xAA 0x00 + ack     */
int  n3_sleep(nc3000_link_t *l);                    /* 0xAA 0x01           */
int  n3_end(nc3000_link_t *l);                      /* 0xAA 0x02           */
int  n3_end_ack(nc3000_link_t *l);                  /* 0xAA 0x03 + ack     */
int  n3_start(nc3000_link_t *l, uint8_t param);     /* 0x99 <param>        */
int  n3_volume(nc3000_link_t *l, uint8_t level);    /* 0x44 <level>        */
int  n3_speed(nc3000_link_t *l, uint8_t idx);       /* 0x55 <table[idx]>   */
int  n3_tts_header(nc3000_link_t *l, uint8_t count);/* 0x11 0x01 <count>   */
int  n3_tts_record(nc3000_link_t *l, uint8_t r3, uint8_t cnt, uint8_t r4);
int  n3_stream2(nc3000_link_t *l, const uint8_t *blk15);  /* 0x33 + 15 B   */
int  n3_stream1(nc3000_link_t *l, uint16_t len, const uint8_t *payload);

/* The 061's ready/busy output, as the NC3000 sees it on IO 0x0E bit4
 * (= the emulator's spce_dsp_busy(), i.e. port B bit14). */
static inline int n3_busy(const nc3000_link_t *l)
{
    return spce_dsp_busy(l->m);
}

#endif /* NC3000_DSP_H */
