/* nc3000_dsp.c - host-side model of the NC3000's SPCE061A link (see .h). */
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include "unsp.h"
#include "nc3000_dsp.h"

/* ---- chip -> host ------------------------------------------------------ */
static void rx_cb(void *ctx, uint8_t byte)
{
    nc3000_link_t *l = (nc3000_link_t *)ctx;
    if ((uint32_t)(l->rx_head - l->rx_tail) >= N3_RXQ) {
        l->rx_overrun++;
        return;
    }
    l->rx[l->rx_head++ % N3_RXQ] = byte;
}

void n3_init(nc3000_link_t *l, spce_t *m, uint32_t gap)
{
    memset(l, 0, sizeof *l);
    l->m = m;
    l->gap = gap ? gap : 40;
    l->fire_every = 1538;               /* instructions per output sample */
    m->uart_tx = rx_cb;
    m->uart_tx_ctx = l;
}

void n3_flush_rx(nc3000_link_t *l)
{
    l->rx_tail = l->rx_head;
}

/* ---- execution with the audio clock the real host provides ------------- */
static void audio_pace(nc3000_link_t *l)
{
    spce_t *m = l->m;

    /* The host owns the DAC clock (NC3000 emulator: see audio_off in the .h). */
    if (l->audio_off)
        return;
    /* The chip only opens the audio gate (bit12 of [0x0000]) once a stream is
     * running; until then TimerA must not fire, exactly like the real board
     * where the decoder has not armed it yet. */
    if (!(m->cpu.ram[0x0000] & 0x1000u))
        return;
    if (++l->fire_count < l->fire_every)
        return;
    if (l->no_hold) {                    /* data-driven: fire unconditionally */
        l->fire_count = 0;
        spce_timer_fire_audio(m);
        return;
    }
    /* Do not let the FIQ run past the end of the output half it is playing. */
    {
        uint16_t rp = m->cpu.ram[0x04C1], len = m->cpu.ram[0x04CD];
        if ((uint16_t)(rp - 0x019Fu) < len) {
            l->fire_count = 0;
            spce_timer_fire_audio(m);
        } else {
            l->fire_count = l->fire_every;   /* retry soon */
            l->fires_held++;
        }
    }
}

/* ---- 每指令的宿主钩子 ----------------------------------------------------
 * 解释器循环与 dynarec 发射出来的代码调用的是**同一对**函数：JIT 只是把“指令”
 * 那一步换成原生代码，前后的顺序（poll → 指令 → tick/音频/计数）一字不变。
 * 所以要改“每条指令的宿主语义”，改这里一处就同时改了 JIT 与解释器。 */
static void step_pre(void *ctx)
{
    nc3000_link_t *l = (nc3000_link_t *)ctx;
    spce_poll_irq(l->m);
}
static void step_post(void *ctx)
{
    nc3000_link_t *l = (nc3000_link_t *)ctx;
    if (l->tick_div <= 1 || (l->steps % l->tick_div) == 0)
        spce_tick(l->m, 1);
    audio_pace(l);
    l->steps++;
}

/* ---- 可选的 dynarec（NC3_JIT=1，见 nc3000_dsp.h）---- */
static const n3_jit_ops *g_jit_ops;          /* 主程序注册进来的加速器 */
static void            *g_jit;               /* 引擎实例（没启用/不可用时为 0）*/
static int              g_jit_state = -1;    /* -1 未定，0 不用，1 用 */

void n3_set_jit(const n3_jit_ops *ops) { g_jit_ops = ops; }

void n3_jit_reset(void)
{
    if (g_jit && g_jit_ops && g_jit_ops->reset) g_jit_ops->reset(g_jit);
}

void n3_jit_stats(uint32_t *blocks, uint32_t *bytes, uint32_t *flushes)
{
    if (blocks)  *blocks  = 0;
    if (bytes)   *bytes   = 0;
    if (flushes) *flushes = 0;
    if (g_jit && g_jit_ops && g_jit_ops->stats)
        g_jit_ops->stats(g_jit, blocks, bytes, flushes);
}

/* 第一次真的要用 061 之前决定走不走 JIT（只判一次）*/
static void jit_prepare(nc3000_link_t *l, int nohost)
{
    if (g_jit_state >= 0 || !g_jit_ops) return;
    g_jit_state = getenv("NC3_JIT") ? 1 : 0;
    if (!g_jit_state) return;
    g_jit = g_jit_ops->create();
    if (!g_jit) { g_jit_state = 0; return; }
    g_jit_ops->set_hooks(g_jit, nohost ? NULL : step_pre,
                         nohost ? NULL : step_post, l);
}

/* ---- 差分验证（NC3_JIT_CHECK=1）------------------------------------------
 * 每跑一个块就把状态倒回去用解释器跑同样的条数，逐字节比对 —— 任何“JIT 与
 * 解释器不等价”都会在这里当场炸出来，并且报出块的入口 PC。跑得慢（3 倍工作），
 * 只用于开发/回归。 */
static int jit_check_on(void)
{
    static int v = -1;
    if (v < 0) v = getenv("NC3_JIT_CHECK") ? 1 : 0;
    return v;
}

static void jit_check_report(nc3000_link_t *l, nc3000_link_t *lj, nc3000_link_t *li,
                             spce_t *mj, spce_t *mi, uint16_t pc, uint32_t n)
{
    int k;
    printf("\n[jit-check] 不一致：块入口 PC=%04X，这一块执行了 %u 条\n", pc, n);
    printf("  cpu.r  jit=%04X %04X %04X %04X %04X %04X %04X %04X  sb=%X int_depth=%u\n",
           mj->cpu.r[0], mj->cpu.r[1], mj->cpu.r[2], mj->cpu.r[3],
           mj->cpu.r[4], mj->cpu.r[5], mj->cpu.r[6], mj->cpu.r[7],
           mj->cpu.sb, mj->cpu.int_depth);
    printf("         int=%04X %04X %04X %04X %04X %04X %04X %04X  sb=%X int_depth=%u\n",
           mi->cpu.r[0], mi->cpu.r[1], mi->cpu.r[2], mi->cpu.r[3],
           mi->cpu.r[4], mi->cpu.r[5], mi->cpu.r[6], mi->cpu.r[7],
           mi->cpu.sb, mi->cpu.int_depth);
    printf("  cicount jit=%u int=%u | timerA ctrl=%04X count=%04X dta=%04X frac=%u\n",
           mj->cpu.cicount, mi->cpu.cicount, mi->timer_a_ctrl, mi->timer_a_count,
           mi->timer_a_data, mi->timer_frac);
    printf("  audio head/tail jit=%u/%u int=%u/%u | uart rx head/tail jit=%u/%u int=%u/%u\n",
           mj->audio_head, mj->audio_tail, mi->audio_head, mi->audio_tail,
           mj->uart_rx_head, mj->uart_rx_tail, mi->uart_rx_head, mi->uart_rx_tail);
    printf("  link steps jit=%u int=%u | sent=%u/%u recvd=%u/%u rx h/t=%u/%u vs %u/%u\n",
           lj->steps, li->steps, lj->sent, li->sent, lj->recvd, li->recvd,
           lj->rx_head, lj->rx_tail, li->rx_head, li->rx_tail);
    for (k = 0; k < 0x800; k++)
        if (mj->cpu.ram[k] != mi->cpu.ram[k]) {
            printf("  第一处不同的内部 RAM： [%04X] jit=%04X int=%04X\n", k,
                   mj->cpu.ram[k], mi->cpu.ram[k]);
            break;
        }
    printf("[jit-check] 结束（块 PC=%04X）\n\n", pc);
    (void)l;
    fflush(stdout);
    abort();
}

static uint32_t jit_check_run(nc3000_link_t *l, uint32_t steps)
{
    static spce_t s_m, s_m2;
    static nc3000_link_t s_l, s_l2;
    uint32_t done = 0;

    while (done < steps) {
        uint16_t pc;
        uint32_t n, k;
        memcpy(&s_m, l->m, sizeof s_m);
        memcpy(&s_l, l, sizeof s_l);
        pc = l->m->cpu.r[7];
        n = g_jit_ops->run_one(g_jit, &l->m->cpu, steps - done);
        if (n == 0 || n > steps - done) break;
        memcpy(&s_m2, l->m, sizeof s_m2);
        memcpy(&s_l2, l, sizeof s_l2);
        /* 倒回去，用解释器跑同样的条数 */
        memcpy(l->m, &s_m, sizeof s_m);
        memcpy(l, &s_l, sizeof s_l);
        for (k = 0; k < n; k++) {
            step_pre(l);
            unsp_step(&l->m->cpu);
            step_post(l);
        }
        if (memcmp(l->m, &s_m2, sizeof s_m2) != 0 ||
            memcmp(l, &s_l2, sizeof s_l2) != 0)
            jit_check_report(l, &s_l2, l, &s_m2, l->m, pc, n);
        done += n;
    }
    return done;
}

void n3_run_steps(nc3000_link_t *l, uint32_t steps)
{
    uint32_t done = 0, i;
    /* NC3_JIT_NOHOST=1：只为量"每步宿主调用"占多少（会破坏音质/中断时序，仅测速用）*/
    static int nohost = -1;
    if (nohost < 0) nohost = getenv("NC3_JIT_NOHOST") ? 1 : 0;
    jit_prepare(l, nohost);
    if (g_jit) {
        done = jit_check_on() ? jit_check_run(l, steps)
                              : g_jit_ops->run(g_jit, &l->m->cpu, steps);
        if (done > steps) done = steps;
        if (nohost) l->steps += done;        /* 没装钩子：条数得自己记 */
    }
    if (nohost) {
        for (i = done; i < steps; i++) {
            unsp_step(&l->m->cpu);
            l->steps++;
        }
        return;
    }
    for (i = done; i < steps; i++) {
        step_pre(l);
        unsp_step(&l->m->cpu);
        step_post(l);
    }
}

/* dynarec 准备：指令直方图 dump（NC3_JIT_HIST=1 时由 bridge 在退出时调用） */
void n3_opcode_hist_dump(void)
{
    uint32_t total = 0;
    int i, j;
    for (i = 0; i < 16; i++)
        for (j = 0; j < 8; j++)
            total += unsp_hist[i][j];
    if (!total) { printf("[jit] opcode hist: empty (NC3_JIT_HIST not set?)\n"); return; }
    printf("[jit] opcode hist (op0/op1), total=%u steps:\n", total);
    for (i = 0; i < 16; i++) {
        for (j = 0; j < 8; j++) {
            if (!unsp_hist[i][j]) continue;
            printf("  op0=%X op1=%X : %10u  %5.1f%%\n", i, j, unsp_hist[i][j],
                   100.0 * (double)unsp_hist[i][j] / (double)total);
        }
    }

    /* 精确 opcode：Top 40（JIT 要覆盖哪几条编码，看这张表挑） */
    {
        int n = 0, k;
        uint16_t op[40];
        uint32_t cnt[40];
        uint16_t all[65536];
        int nall = 0;
        for (k = 0; k < 65536; k++) {
            uint32_t c = unsp_hist_op[k];
            if (!c) continue;
            all[nall++] = (uint16_t)k;
            {
                int p;
                for (p = 0; p < n; p++) if (cnt[p] < c) break;
                if (p < 40) {
                    int q;
                    for (q = (n < 39 ? n : 39); q > p; q--) { cnt[q] = cnt[q-1]; op[q] = op[q-1]; }
                    cnt[p] = c; op[p] = (uint16_t)k;
                    if (n < 40) n++;
                }
            }
        }
        printf("[jit] opcode hist (exact 16-bit), distinct=%d, top 40:\n", nall);
        for (k = 0; k < n; k++) {
            uint16_t v = op[k];
            printf("  %04X  op0=%X opa=%X op1=%X opn=%X opb=%X : %10u %5.2f%%\n",
                   v, (v >> 12) & 15, (v >> 9) & 7, (v >> 6) & 7, (v >> 3) & 7, v & 7,
                   cnt[k], 100.0 * (double)cnt[k] / (double)total);
        }
        if (getenv("NC3_JIT_HIST_ALL")) {
            for (k = 0; k < nall; k++)
                printf("[jit-all] %04X %u\n", all[k], unsp_hist_op[all[k]]);
        }
    }
}

void n3_run(nc3000_link_t *l, uint32_t steps)
{
    n3_run_steps(l, steps);
}

/* ---- BIOS primitives --------------------------------------------------- */

/* $FABE: the firmware polls IO 0x0E bit4 and gives up after ~0xFF*0xFF tries.
 * That pin is wired to the 061's ready output (port B bit14). */
int n3_ready(nc3000_link_t *l)
{
    uint32_t i;
    for (i = 0; i < 512; i++) {
        if (!n3_busy(l))
            return 1;
        n3_run_steps(l, 64);
    }
    l->timeouts++;
    return 0;
}

/* $FB1C: poll the UART's TxRDY (P_IOX side is instant here) then hand the
 * byte to the chip's receive FIFO. */
int n3_send(nc3000_link_t *l, uint8_t b)
{
    l->hist[3] = l->hist[2]; l->hist[2] = l->hist[1];
    l->hist[1] = l->hist[0]; l->hist[0] = b;
    spce_uart_rx(l->m, b);
    l->sent++;
    n3_run_steps(l, l->gap);
    return 1;
}

/* $FB49: poll for a byte from the chip.  The firmware's loop counters
 * (X=0xFF, Y=0xFF) bound the wait; we translate that into instructions. */
int n3_recv(nc3000_link_t *l, uint8_t *b)
{
    uint32_t tries;
    for (tries = 0; tries < 512; tries++) {
        if (l->rx_head != l->rx_tail) {
            *b = l->rx[l->rx_tail++ % N3_RXQ];
            l->recvd++;
            return 1;
        }
        n3_run_steps(l, 128);
    }
    l->timeouts++;
    return 0;
}

/* ---- command wrappers -------------------------------------------------- */

static int send2(nc3000_link_t *l, uint8_t a, uint8_t b)
{
    if (!n3_ready(l)) return 0;
    if (!n3_send(l, a)) return 0;
    if (!n3_send(l, b)) return 0;
    return 1;
}

/* $F9E9: 0xBB 0x0A -> expect 0xBB 0xFA.  The firmware retries the whole
 * handshake up to 0x0A times, and waits for the ready line before it. */
int n3_link(nc3000_link_t *l)
{
    int attempt;
    for (attempt = 0; attempt < 10; attempt++) {
        uint8_t a = 0, b = 0;
        n3_flush_rx(l);
        if (!send2(l, 0xBB, 0x0A)) continue;
        n3_run_steps(l, l->gap * 4);
        if (!n3_recv(l, &a) || a != 0xBB) continue;
        if (!n3_recv(l, &b) || b != 0xFA) continue;
        return 1;
    }
    return 0;
}

/* $FA44 / $FCF3: 0xAA 0x00 is the *stop with ack* command; the chip answers
 * 0xAA 0x00 (CE80 handler) once it is not in the direct-play state. */
int n3_stop_ack(nc3000_link_t *l)
{
    int tries;
    uint8_t a = 0, b = 0;
    n3_flush_rx(l);
    if (!send2(l, 0xAA, 0x00)) return 0;
    for (tries = 0; tries < 64; tries++) {
        n3_run_steps(l, 256);
        while (l->rx_head != l->rx_tail) {
            uint8_t x = l->rx[l->rx_tail++ % N3_RXQ];
            if (a == 0) a = x; else { b = x; }
            if (a == 0xAA && b == 0x00) return 1;
            if (a != 0xAA) { a = 0; b = 0; }
        }
    }
    l->timeouts++;
    return 0;
}

/* $FA71: 0xAA 0x01 - sleep, no ack. */
int n3_sleep(nc3000_link_t *l)
{
    return send2(l, 0xAA, 0x01);
}

/* $FA83: 0xAA 0x02 - end, no ack (opens the decode gate in stream mode). */
int n3_end(nc3000_link_t *l)
{
    if (!send2(l, 0xAA, 0x02)) return 0;
    n3_run_steps(l, l->gap * 8);
    return 1;
}

/* $FA98: 0xAA 0x03 is "end with ack"; the chip answers 0xAA 0x00 when its
 * status word still has bit10 set, otherwise the host's wait times out (the
 * real firmware treats that as a soft error and goes to its error path). */
int n3_end_ack(nc3000_link_t *l)
{
    int tries;
    uint8_t a = 0, b = 0;
    n3_flush_rx(l);
    if (!send2(l, 0xAA, 0x03)) return 0;
    for (tries = 0; tries < 64; tries++) {
        n3_run_steps(l, 256);
        while (l->rx_head != l->rx_tail) {
            uint8_t x = l->rx[l->rx_tail++ % N3_RXQ];
            if (a == 0) a = x; else b = x;
            if (a == 0xAA && b == 0x00) return 1;
            if (a != 0xAA) { a = 0; b = 0; }
        }
    }
    l->timeouts++;
    return 0;
}

/* $FAE3: 0x99 <param> - decoder start. */
int n3_start(nc3000_link_t *l, uint8_t param)
{
    return send2(l, 0x99, param);
}

/* $FAEE: 0x44 <min(level, RAM[0x0A98])>. */
int n3_volume(nc3000_link_t *l, uint8_t level)
{
    uint16_t max = l->m->cpu.ram[0x0A98];
    if (max && level > max)
        level = (uint8_t)max;
    return send2(l, 0x44, level);
}

/* $FB01: 0x55 is the speed command; the firmware maps the index through a
 * five-entry table at 0xFB16 and clamps the index to 4. */
int n3_speed(nc3000_link_t *l, uint8_t idx)
{
    static const uint8_t tbl[5] = { 0x06, 0x09, 0x0C, 0x0F, 0x12 };
    if (idx > 4) idx = 4;
    return send2(l, 0x55, tbl[idx]);
}

/* bank0B $9AFA..$9B0F: 0x11 0x01 <count> */
int n3_tts_header(nc3000_link_t *l, uint8_t count)
{
    if (!n3_ready(l)) return 0;
    if (!n3_send(l, 0x11) || !n3_send(l, 0x01) || !n3_send(l, count)) return 0;
    n3_run_steps(l, l->gap * 2);
    return 1;
}

/* bank0B $9B27..$9B63: 0x11 0x03 <r3> <cnt> <r4> for one syllable record. */
int n3_tts_record(nc3000_link_t *l, uint8_t r3, uint8_t cnt, uint8_t r4)
{
    if (!n3_ready(l)) return 0;
    if (!n3_send(l, 0x11) || !n3_send(l, 0x03)) return 0;
    if (!n3_send(l, r3) || !n3_send(l, cnt) || !n3_send(l, r4)) return 0;
    n3_run_steps(l, l->gap * 2);
    return 1;
}

/* $FC7D: 0x33 + 15 payload bytes (STREAM_CMD2). */
int n3_stream2(nc3000_link_t *l, const uint8_t *blk15)
{
    int i;
    if (!n3_ready(l)) return 0;
    if (!n3_send(l, 0x33)) return 0;
    for (i = 0; i < 15; i++)
        if (!n3_send(l, blk15[i])) return 0;
    n3_run_steps(l, l->gap * 2);
    return 1;
}

/* $FCB6: 0x22 + length byte + payload (STREAM_CMD1). */
int n3_stream1(nc3000_link_t *l, uint16_t len, const uint8_t *payload)
{
    uint16_t i;
    if (!n3_ready(l)) return 0;
    if (!n3_send(l, 0x22) || !n3_send(l, (uint8_t)len)) return 0;
    for (i = 0; i < len; i++)
        if (!n3_send(l, payload[i])) return 0;
    n3_run_steps(l, l->gap * 2);
    return 1;
}
