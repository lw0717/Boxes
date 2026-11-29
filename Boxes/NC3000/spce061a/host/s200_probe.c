/* s200_probe.c - drive the 061 firmware's S200 path and report what happens.
 *
 * Usage: s200_probe <stream.bin> <out.wav> [codec] [mode]
 *   stream.bin : raw bytes to push after the codec select (no 2-byte prefix)
 *   codec      : 0x99 <codec>   (default 0x10 = S200)
 *   mode       : 0 = 0x33 + 15B blocks (STREAM_CMD2), 1 = 0x22 packets
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

extern const uint16_t firmware_061[];

#define FW_BASE      0x8200u
#define FW_END       0x10000u
#define RESET_ENTRY  0xCB9Fu
#define VECTOR_TABLE 0xFC00u
#define HS_LOOP      0x823Eu

/* integer square root (the probe avoids libm so TCC needs no -lm) */
static uint32_t isqrt64(uint64_t n)
{
    uint64_t x, y;
    if (n == 0) return 0;
    x = n; y = (n + 1) / 2;
    while (y < x) { x = y; y = (x + n / x) / 2; }
    return (uint32_t)x;
}

static spce_t m;
static nc3000_link_t link;
static int16_t pcm[1 << 22];
static uint32_t pcm_n;
static int16_t pcm_raw[1 << 22];        /* samples tapped straight from the FIQ ring */
static uint32_t pcm_raw_n;
static int tap_on;
static uint16_t dac_hist[4000][12];
static uint32_t dac_hist_n;
static uint16_t flag_hist[4000][3];      /* [pc, value, pcm_n] for writes to 0x0000 */
static uint32_t flag_hist_n;
static int flag_on;
/* history of writes into the DAC ring, so a railing DAC write can be traced back */
static uint16_t ring_hist[64][5];        /* [pc, addr, value, r2, r4] */
static uint32_t ring_hist_n;
static int ring_log_on;
/* opcode histogram restricted to the S200 kernel window 0x826F..0x8A27 */
static uint32_t op_hist[64];
static int op_hist_on;
static uint32_t fir_cnt, muls_cnt;
static int fm0;
/* top-10-bit opcode-form histograms for the two kernels (to diff their
 * instruction mixes and find forms only the S200 kernel exercises) */
static uint32_t form_s200[1024], form_a1600[1024];
static uint16_t *exact_s200, *exact_a1600;   /* [65536] exact instruction words */
static int form_on;
static uint32_t form_kernel;      /* 0 = S200, 1 = A1600 */
static int align_dbg;             /* how many [839B] snapshots printed */

/* 2026-09-25: limiter / gain taps.
 *
 * The audio FIQ builds one DAC sample per tick:
 *   0xC765  MR = [r2]*[bp], ss, 8   ; 8-tap interpolation (MULS)
 *   0xC766  r3 = [0x0001]           ; DAC volume register
 *   0xC768  MR = r3*r4, us          ; gain multiply
 *   0xC769  cmp r4, 0x0FFC          ; limiter (r4 >= 0x0FFC -> 0x7FDF,
 *                                   ;          r4 < -0x1000 -> 0x8000)
 *   0xC76F  r4 <<= 3; +0x20; ^0x8000 -> P_DAC2_DATA
 *
 * Per MAME ("R3 and R4 together are 'MR' with R4 being the upper part"), the
 * high word of every product lands in R4, so R4 is the sample at both points:
 *   PC 0xC766 -> R4 = decoded sample BEFORE the volume multiply
 *   PC 0xC769 -> R4 = sample the limiter sees (after the volume multiply)
 * Comparing the two says whether the gain stage scales at all, and the DAC
 * WAV is exactly 8*R4+0x20 while the limiter is not clamping.
 *
 * argv[25]: 0 = off (default), 1 = collect + dump <wav>_pre.wav/_lim.wav.
 */
static int lim_on;
static uint32_t pre_n, lim_n, lim_pos_clip, lim_neg_clip;
static int32_t pre_min = 0x7FFFFFFF, pre_max = -0x7FFFFFFF;
static int32_t lim_min = 0x7FFFFFFF, lim_max = -0x7FFFFFFF;
static double pre_sq, lim_sq;
static uint32_t pre_hist[24], lim_hist[24];      /* |v| >> 8 buckets */
static int16_t *pre_dump, *lim_dump;
static uint32_t pre_dump_n, lim_dump_n;
/* every write to the DAC volume register, whatever the command path did */
static uint16_t volw_hist[32][3];                /* pc, value, sample# */
static uint32_t volw_n;

/* 2026-09-25: how much work does the S200 kernel actually do per frame?
 * PC 0x8339 is right after the frame's parameters have been read, so the
 * instruction delta between two hits is the decoder's cost for one frame.
 * The real-time budget is 160 samples x 4 DAC ticks x 1538 = 984 320. */
static int kern_on;
static uint32_t kern_cnt, kern_prev_steps, kern_prev_kern, kern_frames;
static uint32_t kern_cost[512], kern_wall[512];

/* 2026-09-25: FIQ stage counters.  Each audio FIQ writes one DAC sample at
 * 0xC755 and (according to the phase counter) appends one freshly decoded
 * sample to the 8-word FIR ring at 0xC78F.  The two counts should be 4:1. */
static int fiq_on;
static uint32_t cnt_fiq, cnt_dac, cnt_ring, cnt_kick, cnt_c546, cnt_alt;

/* 2026-09-25: which context does the S200 kernel run in, and does the audio
 * FIQ preempt an IRQ handler?  The FIQ at 0xC742 only saves R1 and BP, while
 * it freely clobbers R2/R3/R4 (MUL writes MR = R3:R4) - so if it can fire
 * while the decoder is mid-flight, the decode is corrupted. */
static int ctx_on;
static uint32_t kern_main, kern_irq, kern_fiq;
static uint32_t fiq_preempt_irq, fiq_in_main;
static uint32_t irq_preempt_other;
static uint32_t kern_fiq_armed, kern_fiq_disarmed, fiq_hit_kernel;
static uint32_t kern_tma_armed, kern_tma_disarmed;
static uint32_t cnt_irq7, cnt_irq7_kernel;

/* 2026-09-25: ring-append snapshot.  At 0xC78F the FIQ pops the next decoded
 * sample out of the double buffer at 0x019F (read pointer [0x04C1]) into the
 * 8-word FIR ring.  The decoder writes the *other* half, selected by bit9 of
 * [0x0000] ([0x04C2]).  If the two ever point into the same half the FIQ plays
 * half-written data - so record both pointers with every append.
 * argv[31]: number of appends to log (0 = off). */
static int rsnap_on;
static uint32_t rsnap_n, rsnap_max;
static uint16_t (*rsnap)[6];
static uint16_t ctx_prev_pc;

static int in_kernel_win(uint16_t pc)
{
    return pc >= 0x826Fu && pc < 0x8A27u;
}

static void tr_cb(void *ctx, uint16_t pc, uint16_t op)
{
    (void)ctx;
    if (ctx_on) {
        if (pc == 0xC742u && in_kernel_win(ctx_prev_pc)) fiq_hit_kernel++;
        if (pc == 0xC889u) {                  /* UART IRQ7 handler */
            cnt_irq7++;
            if (in_kernel_win(ctx_prev_pc)) cnt_irq7_kernel++;
        }
        ctx_prev_pc = pc;
        if (in_kernel_win(pc)) {
            if (m.cpu.enable_fiq) kern_fiq_armed++; else kern_fiq_disarmed++;
            if (m.int_ctrl & 0x2000u) kern_tma_armed++; else kern_tma_disarmed++;
        }
        if (pc == 0xC742u) {
            if (m.cpu.irq_depth) fiq_preempt_irq++;
            else fiq_in_main++;
        }
        if (pc == 0x82C6u && m.cpu.irq_depth) irq_preempt_other++;
        if (pc >= 0x826Fu && pc < 0x8A27u) {
            if (m.cpu.fiq_depth) kern_fiq++;
            else if (m.cpu.irq_depth) kern_irq++;
            else kern_main++;
        }
    }
    if (fiq_on) {
        if (pc == 0xC78Fu && rsnap_on && rsnap_n < rsnap_max) {
            rsnap[rsnap_n][0] = (uint16_t)(m.cpu.ram[0x04C1]);   /* read ptr   */
            rsnap[rsnap_n][1] = (uint16_t)(m.cpu.ram[0x04C2]);   /* write ptr  */
            rsnap[rsnap_n][2] = (uint16_t)(m.cpu.ram[0x0000]);   /* flags      */
            rsnap[rsnap_n][3] = (uint16_t)(m.cpu.ram[0x0785]);   /* ring idx   */
            rsnap[rsnap_n][4] = (uint16_t)(m.cpu.r[3]);          /* slot addr  */
            rsnap[rsnap_n][5] = (uint16_t)(m.cpu.r[4]);          /* sample     */
            rsnap_n++;
        }
        if (pc == 0xC742u) cnt_fiq++;
        else if (pc == 0xC755u) cnt_dac++;
        else if (pc == 0xC78Fu) cnt_ring++;
        else if (pc == 0xC035u) cnt_kick++;
        else if (pc == 0xC546u) cnt_c546++;
        else if (pc == 0xC7D8u) cnt_alt++;
    }
    if (kern_on) {
        if (pc >= 0x826Fu && pc < 0x8A27u) kern_cnt++;
        if (pc == 0x8339u && kern_frames < 512) {
            kern_cost[kern_frames] = kern_cnt - kern_prev_kern;
            kern_wall[kern_frames] = link.steps - kern_prev_steps;
            kern_prev_kern = kern_cnt;
            kern_prev_steps = link.steps;
            kern_frames++;
        }
    }
    if (lim_on && (pc == 0xC766u || pc == 0xC769u)) {
        int32_t v = (int16_t)m.cpu.r[4];
        uint32_t b = (uint32_t)(v < 0 ? -v : v) >> 8;
        if (b > 23) b = 23;
        if (pc == 0xC766u) {
            pre_n++; pre_sq += (double)v * v;
            if (v < pre_min) pre_min = v;
            if (v > pre_max) pre_max = v;
            pre_hist[b]++;
            if (pre_dump && pre_dump_n < (1u << 22)) pre_dump[pre_dump_n++] = (int16_t)v;
        } else {
            lim_n++; lim_sq += (double)v * v;
            if (v < lim_min) lim_min = v;
            if (v > lim_max) lim_max = v;
            if (v >= 0x0FFC) lim_pos_clip++;
            else if (v < -0x1000) lim_neg_clip++;
            lim_hist[b]++;
            if (lim_dump && lim_dump_n < (1u << 22)) lim_dump[lim_dump_n++] = (int16_t)v;
        }
    }
    /* same probe as the direct-drive path (s200_map.c), so the two can be
     * compared side by side at the moment 0x8704 returns */
    if (pc == 0x839Bu && align_dbg < 4) {
        int k; uint32_t s1 = 0, s2 = 0; int m1 = 0, m2 = 0, v;
        for (k = 0; k < 80; k++) { v = (int16_t)m.cpu.ram[0x0541 + k]; s1 += (uint32_t)(v * v); if (v > m1) m1 = v; if (-v > m1) m1 = -v; }
        for (k = 80; k < 160; k++) { v = (int16_t)m.cpu.ram[0x0541 + k]; s2 += (uint32_t)(v * v); if (v > m2) m2 = v; if (-v > m2) m2 = -v; }
        printf("  [ROM 839B #%d] exc 1st sum=%u(max %d) 2nd sum=%u(max %d) | "
               "0503=%04X 0504=%04X 0507=%04X 04F4=%04X 06DA=%04X 06DB=%04X 06DC=%04X\n",
               align_dbg, s1, m1, s2, m2,
               m.cpu.ram[0x0503], m.cpu.ram[0x0504], m.cpu.ram[0x0507], m.cpu.ram[0x04F4],
               m.cpu.ram[0x06DA], m.cpu.ram[0x06DB], m.cpu.ram[0x06DC]);
        align_dbg++;
    }
    if (op_hist_on && pc >= 0x826Fu && pc < 0x8A27u)
        op_hist[op & 0x3Fu]++;
    if (op_hist_on && pc >= 0x826Fu && pc < 0x8A27u && m.cpu.fir_mov)
        fir_cnt++;
    if (fm0) m.cpu.fir_mov = 0;
    if (form_on) {
        if (pc >= 0x826Fu && pc < 0x8A27u) form_s200[(op >> 6) & 0x3FF]++;
        if (pc >= 0xB5D0u && pc < 0xC0C4u) form_a1600[(op >> 6) & 0x3FF]++;
        if (exact_s200 && pc >= 0x826Fu && pc < 0x8A27u && exact_s200[op] != 0xFFFF)
            exact_s200[op]++;
        if (exact_a1600 && pc >= 0xB5D0u && pc < 0xC0C4u && exact_a1600[op] != 0xFFFF)
            exact_a1600[op]++;
    }
}

/* The audio FIQ copies one decoded buffer sample per tick into an 8-entry ring
 * at 0x0765..0x076C (061.dat 0xC786: r4 = [r2++]; [r3] = r4).  Tapping that
 * write gives the decoded PCM before the 4-phase interpolator, which keeps
 * railing in our instruction-paced emulation. */
static void wr_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    if (addr == 0x0001u && volw_n < 32) {      /* who writes the DAC volume? */
        volw_hist[volw_n][0] = m.cpu.r[7];
        volw_hist[volw_n][1] = value;
        volw_hist[volw_n][2] = (uint16_t)(pcm_n > 0xFFFF ? 0xFFFF : pcm_n);
        volw_n++;
    }
    if (tap_on && addr >= 0x0765u && addr <= 0x076Cu &&
        pcm_raw_n < (uint32_t)(sizeof pcm_raw / sizeof pcm_raw[0]))
        pcm_raw[pcm_raw_n++] = (int16_t)value;
    if (flag_on && addr == 0x0000u && flag_hist_n < 4000) {
        flag_hist[flag_hist_n][0] = m.cpu.r[7];
        flag_hist[flag_hist_n][1] = value;
        flag_hist[flag_hist_n][2] = (uint16_t)(pcm_n > 0xFFFF ? 0xFFFF : pcm_n);
        flag_hist_n++;
    }
    if (ring_log_on && addr >= 0x0765u && addr <= 0x076Cu) {
        ring_hist[ring_hist_n & 63][0] = m.cpu.r[7];
        ring_hist[ring_hist_n & 63][1] = addr;
        ring_hist[ring_hist_n & 63][2] = value;
        ring_hist[ring_hist_n & 63][3] = m.cpu.r[2];
        ring_hist[ring_hist_n & 63][4] = m.cpu.r[4];
        ring_hist_n++;
    }
}

static uint32_t ramp_n = 0;     /* DAC ramp length in samples (0 = off) */

static void dac_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    /* DAC ramp (the official SACM contract: Ramp-Up at play, Ramp-Dn at stop).
     * ramp_n==0 disables it.  Applied to the sample we record/hand out. */
    if (ramp_n && pcm_n < ramp_n) {
        int32_t d = (int32_t)value - 0x8000;
        d = (int32_t)((int64_t)d * (int64_t)pcm_n / (int64_t)ramp_n);
        value = (uint16_t)(d + 0x8000);
    }
    if (addr == 0x7016u && pcm_n < (uint32_t)(sizeof pcm / sizeof pcm[0])) {
        pcm[pcm_n++] = (int16_t)((int32_t)value - 0x8000);
        if (dac_hist_n < 4000) {
            int32_t d = (int32_t)value - 0x8000;
            if (d > 30000 || d < -30000) {
                int r;
                dac_hist[dac_hist_n][0] = m.cpu.r[7];
                dac_hist[dac_hist_n][1] = value;
                dac_hist[dac_hist_n][2] = m.cpu.ram[0x076F];   /* phase */
                dac_hist[dac_hist_n][3] = m.cpu.ram[0x0785];   /* ring index */
                for (r = 0; r < 8; r++)
                    dac_hist[dac_hist_n][4 + r] = m.cpu.ram[0x0765 + r];
                if (dac_hist_n < 6 && ring_hist_n >= 8) {
                    uint32_t q;
                    printf("  [ring writes before rail #%u] ", (unsigned)dac_hist_n);
                    for (q = ring_hist_n - 8; q < ring_hist_n; q++)
                        printf("pc%04X[%04X]<-%04X(r2=%04X) ", ring_hist[q & 63][0],
                               ring_hist[q & 63][1], ring_hist[q & 63][2],
                               ring_hist[q & 63][3]);
                    printf("\n");
                }
                if (dac_hist_n == 1) {          /* full picture of the audio buffer */
                    uint32_t q;
                    printf("  [buffer 0x019F..0x02DF at first rail] 04C1=%04X 04CD=%04X "
                           "sys0..5 = %04X %04X %04X %04X %04X %04X\n",
                           m.cpu.ram[0x04C1], m.cpu.ram[0x04CD],
                           m.cpu.ram[0x0000], m.cpu.ram[0x0001], m.cpu.ram[0x0002],
                           m.cpu.ram[0x0003], m.cpu.ram[0x0004], m.cpu.ram[0x0005]);
                    for (q = 0x019F; q < 0x02E0; q += 16) {
                        int r2b;
                        printf("   %04X:", q);
                        for (r2b = 0; r2b < 16; r2b++) printf(" %04X", m.cpu.ram[q + r2b]);
                        printf("\n");
                    }
                }
                dac_hist_n++;
            }
        }
    }
}

static void write_wav_buf(const char *path, uint32_t rate, const int16_t *buf, uint32_t n0)
{
    FILE *f = fopen(path, "wb");
    uint32_t i, n = n0, data = n * 2, riff = 36 + data;
    uint8_t h[44];
    if (!f) { printf("cannot write %s\n", path); return; }
    memcpy(h, "RIFF", 4); memcpy(h + 4, &riff, 4); memcpy(h + 8, "WAVE", 4);
    memcpy(h + 12, "fmt ", 4);
    i = 16; memcpy(h + 16, &i, 4);
    h[20] = 1; h[21] = 0; h[22] = 1; h[23] = 0;
    memcpy(h + 24, &rate, 4); memcpy(h + 28, &rate, 4);
    h[32] = 2; h[33] = 0; h[34] = 16; h[35] = 0;
    memcpy(h + 36, "data", 4); memcpy(h + 40, &data, 4);
    fwrite(h, 1, 44, f);
    if (n) fwrite(buf, 2, n, f);
    fclose(f);
    printf("wrote %s: %u samples @ %u Hz (%.2f s)\n", path, (unsigned)n,
           (unsigned)rate, rate ? (double)n / rate : 0.0);
}

static void write_wav(const char *path, uint32_t rate)
{
    write_wav_buf(path, rate, pcm, pcm_n);
}

static void snap(const char *tag)
{
    printf("  %-22s 04CE=%04X 04C0=%04X 04D2=%04X 04E3=%04X 0504=%04X "
           "0713=%04X 0000=%04X 0714=%04X pcm=%u\n",
           tag, m.cpu.ram[0x04CE], m.cpu.ram[0x04C0], m.cpu.ram[0x04D2],
           m.cpu.ram[0x04E3], m.cpu.ram[0x0504], m.cpu.ram[0x0713],
           m.cpu.ram[0x0000], m.cpu.ram[0x0714], (unsigned)pcm_n);
}

int main(int argc, char **argv)
{
    int hook_want = 0, hook_got = 0;
    /* argv[23]: pace the feed by DAC time.  One 5-byte S200 frame is 20 ms,
     * i.e. 639 DAC samples at the firmware's 32 kHz (Fosc/2/769).  0 = off. */
    uint32_t feed_gap = argc > 23 ? (uint32_t)strtoul(argv[23], 0, 0) : 0;
    uint32_t last_feed_pcm = 0;
    static uint8_t strm[1 << 21];
    const char *in = argc > 1 ? argv[1] : "../out/vnt_s1_from4.bin";
    const char *wav = argc > 2 ? argv[2] : "build/s200_probe.wav";
    int codec = argc > 3 ? (int)strtol(argv[3], 0, 0) : 0x10;
    int mode = argc > 4 ? atoi(argv[4]) : 0;
    uint32_t blk_delay = argc > 7 ? (uint32_t)strtoul(argv[7], 0, 0) : 0;
    uint32_t pcm_cap = argc > 9 ? (uint32_t)strtoul(argv[9], 0, 0) : 1200000u;
    int no_state = argc > 10 ? atoi(argv[10]) : 0;   /* feed whenever not busy */
    int no_end40 = argc > 11 ? atoi(argv[11]) : 0;   /* do not send END at block 40 */
    int data_start = argc > 12 ? atoi(argv[12]) : -1; /* where the audio data starts */
    int use22 = argc > 13 ? atoi(argv[13]) : 0;       /* send data as 0x22 <n> instead of 0x33+15 */
    uint32_t blk = argc > 14 ? (uint32_t)strtoul(argv[14], 0, 0) : 15;
    int clr12 = argc > 15 ? atoi(argv[15]) : 0;       /* force [0x0000] bit12 = 0 */
    fm0 = argc > 16 ? atoi(argv[16]) : 0;             /* force fir_mov = 0 after every insn */
    if (argc > 18) link.tick_div = (uint32_t)strtoul(argv[18], 0, 0);
    uint32_t len, i, pos, k;
    FILE *f;

    f = fopen(in, "rb");
    if (!f) { printf("cannot open %s\n", in); return 1; }
    len = (uint32_t)fread(strm, 1, sizeof strm, f);
    fclose(f);
    printf("stream %s: %u bytes, first: ", in, len);
    for (i = 0; i < 16 && i < len; i++) printf("%02x ", strm[i]);
    printf("\n");

    spce_init(&m, firmware_061, FW_BASE, FW_END);
    for (i = 0; i < 11; i++)
        m.cpu.vec_area[i] = firmware_061[VECTOR_TABLE + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.io_trace = dac_cb;
    m.cpu.wr_trace = wr_cb;
    m.cpu.wr_trace_ctx = NULL;
    m.cpu.trace = tr_cb;
    m.cpu.trace_ctx = NULL;
    exact_s200 = (uint16_t *)calloc(65536, sizeof(uint16_t));
    exact_a1600 = (uint16_t *)calloc(65536, sizeof(uint16_t));
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = RESET_ENTRY;
    n3_init(&link, &m, 40);
    /* audio pacing: instructions between TimerA FIQ fires (default 1538) */
    if (argc > 5) link.fire_every = (uint32_t)strtoul(argv[5], 0, 0);
    /* instructions the host burns per byte while pushing the link (BIOS $FB1C
     * polls the UART status, so the real 6502 is far slower than gap=40) */
    if (argc > 6) link.gap = (uint32_t)strtoul(argv[6], 0, 0);
    if (argc > 8) link.no_hold = (uint32_t)strtoul(argv[8], 0, 0);
    /* S200 refills its output half from the *same* TimerA FIQ that plays it, so
     * the "hold the FIQ when the half looks drained" heuristic (tuned for
     * A1600) must stay off: with the hold on, the service starves and the
     * playback buffer is read while it is being written (measured: 494 railing
     * DAC writes in 20 frames of silence; with no_hold: 1). */
    else if (codec != 0x40) link.no_hold = 1;
    if (argc > 29 && atoi(argv[29]) > 0) {   /* argv[29]: log N ring appends */
        rsnap_max = (uint32_t)atoi(argv[29]);
        rsnap = (uint16_t (*)[6])calloc(rsnap_max, sizeof(*rsnap));
        if (rsnap) { rsnap_on = 1; printf("  [snap] logging %u ring appends\n", rsnap_max); }
    }
    printf("pacing: %u instructions per DAC sample\n", (unsigned)link.fire_every);

    for (i = 0; i < 4000000u && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    printf("boot -> 0x823E: %s\n", m.cpu.r[7] == HS_LOOP ? "OK" : "FAIL");
    printf("link 0xBB0A: %s\n", n3_link(&link) ? "OK 0xBBFA" : "FAIL");
    snap("after link");

    {   /* does the 0x44 command actually reach the DAC volume register? */
        uint16_t v0 = m.cpu.ram[0x0001];
        n3_volume(&link, argc > 20 ? atoi(argv[20]) : 8);   /* test the DAC limiter */
        printf("  [vol] 0001: %04X -> %04X\n", v0, m.cpu.ram[0x0001]);
    }
    printf("  [vol] level=%d  0A98(max)=%04X  04C9=%04X\n",
           argc > 20 ? atoi(argv[20]) : 8, m.cpu.ram[0x0A98], m.cpu.ram[0x04C9]);
    /* 2026-09-24: the 0x44 command never reaches 0xC562, so the DAC volume
     * register [0x0001] stays at 0x8000 (unity) and every loud frame rails.
     * argv[21] forces it to a sane level (same fix as the S600 probe). */
    if (argc > 21) {
        /* DAC volume register = [0x0001], multiplied into every sample at
         * 0xC768 as value/65536.  The 061's own level table is *linear*
         * (ROM 0xC6B2: index i -> i*0x1000, NOT the Multi_SACM perceptual
         * curve in SACM_API.asm:2674), so argv[21] <= 15 is a LEVEL and
         * anything larger is taken as a raw register value. */
        static const uint16_t vol_level[16] = {
            0x0000, 0x1000, 0x2000, 0x3000, 0x4000, 0x5000, 0x6000, 0x7000,
            0x8000, 0x9000, 0xA000, 0xB000, 0xC000, 0xD000, 0xE000, 0xF000
        };
        uint16_t fv = (uint16_t)strtol(argv[21], 0, 0);
        if (fv <= 15) {
            printf("  [vol] level %u -> T_SACM_Volume_Level = %04X\n",
                   fv, vol_level[fv]);
            fv = vol_level[fv];
        }
        m.cpu.ram[0x0001] = fv;
        printf("  [vol] forced [0x0001] = %04X\n", fv);
    }
    /* 2026-09-24: decoder hook.  PC 0x8339 is the first instruction after the
     * frame's parameters have been read (they live in RAM 0x04E5..0x04F1), so
     * stopping there shows exactly what the decoder got for this frame.
     * argv[22]: 0 = off, N = print the first N hits. */
    if (argc > 22 && atoi(argv[22]) > 0) {
        hook_want = atoi(argv[22]);
        printf("  [hook] will print %d hits of PC=0x8339"
               " (frame params in 0x04E5..0x04F1)\n", hook_want);
    }
    if (argc > 24) {                    /* argv[24]: DAC ramp length (samples) */
        ramp_n = (uint32_t)strtoul(argv[24], 0, 0);
        printf("  [ramp] DAC ramp-up over %u samples\n", ramp_n);
    }
    if (argc > 25) {                    /* argv[25]: limiter/gain taps */
        lim_on = atoi(argv[25]) != 0;
        if (lim_on) {
            pre_dump = (int16_t *)calloc(1u << 22, sizeof(int16_t));
            lim_dump = (int16_t *)calloc(1u << 22, sizeof(int16_t));
            printf("  [gain] limiter taps ON: PC 0xC766 (pre-gain R4) "
                   "and PC 0xC769 (limiter input R4)\n");
        }
    }
    if (argc > 26) {                    /* argv[26]: per-frame decoder cost */
        kern_on = atoi(argv[26]) != 0;
        if (kern_on) printf("  [cost] per-frame decoder instrumentation ON\n");
    }
    if (argc > 27) {                    /* argv[27]: FIQ stage counters */
        fiq_on = atoi(argv[27]) != 0;
        if (fiq_on) printf("  [fiq] stage counters ON\n");
    }
    if (argc > 28) {                    /* argv[28]: interrupt-context counters */
        ctx_on = atoi(argv[28]) != 0;
        if (ctx_on) printf("  [ctx] interrupt-context counters ON\n");
    }
    n3_speed(&link, 3);
    n3_run_steps(&link, 4000);

    /* stop -> sleep -> wake, the way the BIOS re-arms the link */
    n3_stop_ack(&link);
    for (i = 0; i < 1000 && m.cpu.ram[0x0000] != 0; i++) n3_run_steps(&link, 4096);
    n3_sleep(&link);
    n3_run_steps(&link, 200000);
    n3_sleep(&link);
    n3_run_steps(&link, 100000);
    printf("re-link: %s\n", n3_link(&link) ? "OK" : "FAIL");
    snap("after wake");

    n3_start(&link, (uint8_t)codec);
    printf("sent 0x99 %02X\n", codec);
    for (i = 0; i < 400 && m.cpu.ram[0x04CE] == 0; i++) n3_run_steps(&link, 4096);
    snap("after 0x99");
    tap_on = 1;                       /* start tapping the decoded-sample ring */
    flag_on = 1;
    ring_log_on = 1;
    op_hist_on = 1;
    form_on = 1;

    if (mode >= 8) {           /* force the audio gate open (mode 8/9/10) */
        m.cpu.ram[0x0000] |= 0x1000;
        printf("forced audio gate: 0000=%04X\n", m.cpu.ram[0x0000]);
        mode -= 8;
    }

    /* the proven NC3000 streaming loop: only push when IOB14 says "wants more"
     * and the parser state ([0x0714] & 7) is back to 0 */
    {
        uint32_t budget = 0, blocks = 0;
        int end_sent = 0;
        pos = 0;
        /* mode 2/3 = the real bank-9 ROM protocol (INT $0950 PlayFile):
         *   0x99 <pm>  then  0x22 <n> <n header bytes>  then 0x33 blocks.
         * A1600 sends 2 header bytes (the 0x8007 word) and streams from +2;
         * S200 sends 6 (u32 length + u16 config) and streams from +6. */
        if (mode == 2 || mode == 3) {
            uint32_t hlen = (codec == 0x40) ? 2 : 6;
            /* The kernel's stream-header parse (0x8254) reads FOUR words: the
             * u32 length, the u16 config - and then the *first data word*.
             * So the 0x22 packet must carry the 6-byte container header *plus*
             * the first 2 payload bytes (8 bytes), otherwise the bit reader
             * starts from the wrong word and the whole stream is shifted.
             * Verified: RAM ends up as 02F1 0000 0008 74DE for t_zero3. */
            if (codec != 0x40) hlen = 8;
            if (data_start >= 0) hlen = (uint32_t)data_start;
            for (k = 0; k < 400 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            n3_stream1(&link, (uint16_t)hlen, strm);
            for (k = 0; k < 400; k++) n3_run_steps(&link, 64);
            pos = hlen;
            if (data_start >= 0) pos = (uint32_t)data_start;
            printf("sent 0x22 %u header: ", hlen);
            for (i = 0; i < hlen; i++) printf("%02x ", strm[i]);
            printf("\n");
            {   /* where did the 061's packet parser put the stream, and where
                 * does the kernel think it is?  (0xC46B programs [0x04C0]) */
                uint16_t p = m.cpu.ram[0x04C0];
                printf("  [align] 04C0=%04X 04C8=%04X 04C7=%04X 04E3=%04X 04D2=%04X\n",
                       p, m.cpu.ram[0x04C8], m.cpu.ram[0x04C7],
                       m.cpu.ram[0x04E3], m.cpu.ram[0x04D2]);
                printf("  [align] RAM 011E..0129:");
                for (i = 0; i < 12; i++) printf(" %04X", m.cpu.ram[0x011E + i]);
                printf("\n  [align] RAM @04C0:");
                for (i = 0; i < 12; i++) printf(" %04X", m.cpu.ram[(uint16_t)(p + i)]);
                printf("\n  [align] want header words: %02X%02X %02X%02X %02X%02X %02X%02X\n",
                       strm[1], strm[0], strm[3], strm[2], strm[5], strm[4],
                       strm[7], strm[6]);
            }
            if (mode == 3) pos = hlen;      /* same, kept for later variants */
        }
        if (mode == 9) {   /* start stream from the first byte after the param */
            pos = 2;
        }
        /* in paced mode the run is driven by DAC time, so a huge step budget
         * just wastes wall-clock; cap it unless the caller passed one. */
        while (budget < (feed_gap ? 400000000u : 12000000000u) &&
               pcm_n < pcm_cap && pos < len) {
            uint16_t st = (uint16_t)(m.cpu.ram[0x0714] & 7u);
            if (hook_want > hook_got) {
                int q;
                n3_run_steps(&link, 1);        /* single-step: don't skip 0x8339 */
                if (m.cpu.r[7] == 0x8339) {
                    printf("    hit#%d block=%u pos=%u  params 04E5..:",
                           hook_got, blocks, (unsigned)pos);
                    for (q = 0x04E5; q <= 0x04F1; q++)
                        printf(" %04X", m.cpu.ram[q]);
                    printf("\n");
                    hook_got++;
                }
            } else {
                n3_run_steps(&link, 64);
            }
            if (clr12) m.cpu.ram[0x0000] &= (uint16_t)~0x1000u;
            budget += 64;
            if (n3_busy(&link))
                continue;
            if (st == 0 || no_state) {
                /* prime a few frames first (a real host pre-fills the ring),
                 * then pace the rest by DAC time */
                if (feed_gap && blocks >= 6 &&
                    (uint32_t)(pcm_n - last_feed_pcm) < feed_gap)
                    continue;                    /* wait for DAC time to pass */
                if (len - pos >= blk) {
                    if (use22) n3_stream1(&link, (uint16_t)blk, strm + pos);
                    else n3_stream2(&link, strm + pos);
                    pos += blk;
                    blocks++;
                    last_feed_pcm = (uint32_t)pcm_n;
                    if (blk_delay) n3_run_steps(&link, blk_delay);
                    /* decoder hook: after each fed block, single-step until the
                     * decoder has consumed a frame (PC 0x8339 = params loaded),
                     * then print what it got next to the bytes we just sent. */
                    if (hook_want > hook_got) {
                        int s;
                        for (s = 0; s < 20000 && hook_got < hook_want; s++) {
                            int q;
                            n3_run_steps(&link, 1);
                            if (m.cpu.r[7] != 0x8339)
                                continue;
                            printf("    hit#%d block=%u bytes:", hook_got, blocks);
                            for (q = 0; q < blk && q < 16; q++)
                                printf("%02X", strm[pos - blk + q]);
                            printf("  params 04E5..:");
                            for (q = 0x04E5; q <= 0x04F1; q++)
                                printf(" %04X", m.cpu.ram[q]);
                            printf("\n");
                            hook_got++;
                        }
                    }
                    if (blocks == 40 && !end_sent && !no_end40) { n3_end(&link); end_sent = 1; }
                } else {
                    n3_stream1(&link, (uint16_t)(len - pos), strm + pos);
                    pos = len;
                }
            } else {
                for (k = 0; k < 16 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            }
        }
        printf("fed %u/%u bytes in %u blocks, budget=%u\n",
               (unsigned)pos, (unsigned)len, (unsigned)blocks, (unsigned)budget);
        /* 2026-09-24: what did the firmware actually program into TimerA, and
         * what rate does our model derive from it?  S200 should be 8000 Hz. */
        printf("  [clk] timer_a_data=%04X ctrl=%04X -> model rate=%u Hz\n",
               m.timer_a_data, m.timer_a_ctrl, (unsigned)spce_dac_sample_rate(&m));
        printf("link: sent=%u recvd=%u timeouts=%u rx_overrun=%u | "
               "uart_rx_drops=%u audio_overruns=%u\n",
               (unsigned)link.sent, (unsigned)link.recvd, (unsigned)link.timeouts,
               (unsigned)link.rx_overrun, (unsigned)m.uart_rx_drops,
               (unsigned)m.audio_overruns);
    }
    snap("after stream");
    tap_on = 0;
    flag_on = 0;
    ring_log_on = 0;
    op_hist_on = 0;
    form_on = 0;
    n3_end(&link);

    {
        uint32_t budget = 0;
        /* the FIQ stops on its own once the firmware has played the last
         * buffer out, so stop as soon as the DAC has been quiet for a while
         * instead of burning the whole instruction budget */
        uint32_t quiet = 0, seen = pcm_n;
        while (budget < 400000000u && pcm_n < 400000u && quiet < 2000000u) {
            n3_run_steps(&link, 4096);
            budget += 4096;
            if (pcm_n == seen) quiet += 4096; else { seen = pcm_n; quiet = 0; }
        }
    printf("decoded %u samples (%u instructions since boot)\n",
               (unsigned)pcm_n, (unsigned)link.steps);
    }
    {   /* where does the audio FIQ read samples from? (0xC4AC uses 0x019F) */
        uint32_t a2, b2;
        printf("--- RAM 0x0190..0x0220 (FIQ pull buffer) ---\n");
        for (a2 = 0x0190; a2 < 0x0220; a2 += 8) {
            printf("%04X:", a2);
            for (b2 = 0; b2 < 8; b2++) printf(" %04X", m.cpu.ram[a2 + b2]);
            printf("\n");
        }
        printf("--- RAM 0x0540..0x05D0 (S200 kernel synth buffer, 0x8772) ---\n");
        for (a2 = 0x0540; a2 < 0x05D0; a2 += 8) {
            printf("%04X:", a2);
            for (b2 = 0; b2 < 8; b2++) printf(" %04X", m.cpu.ram[a2 + b2]);
            printf("\n");
        }
        printf("04C1=%04X 04C2=%04X 04CD=%04X 04D4=%04X 0765..076C:",
               m.cpu.ram[0x04C1], m.cpu.ram[0x04C2], m.cpu.ram[0x04CD], m.cpu.ram[0x04D4]);
        for (b2 = 0x0765; b2 <= 0x076C; b2++) printf(" %04X", m.cpu.ram[b2]);
        printf("  076E=%04X 076F=%04X 0785=%04X\n", m.cpu.ram[0x076E],
               m.cpu.ram[0x076F], m.cpu.ram[0x0785]);
    }
    write_wav(wav, spce_dac_sample_rate(&m));
    {   /* where do the railing DAC writes come from? */
        uint32_t h;
        printf("--- railing DAC writes: %u captured ---\n", (unsigned)dac_hist_n);
        for (h = 0; h < dac_hist_n && h < 16; h++) {
            int r;
            printf("  #%u dac=%04X pc=%04X phase=%u idx=%u ring:", (unsigned)h,
                   dac_hist[h][1], dac_hist[h][0], dac_hist[h][2], dac_hist[h][3]);
            for (r = 0; r < 8; r++) printf(" %04X", dac_hist[h][4 + r]);
            printf("\n");
        }
    }
    {   /* who writes [0x0000] (the playback/record gate word)? */
        uint32_t h, shown = 0;
        printf("--- writes to [0x0000]: %u captured ---\n", (unsigned)flag_hist_n);
        for (h = 0; h < flag_hist_n && shown < 40; h++) {
            uint16_t v = flag_hist[h][1];
            if (h && v == flag_hist[h - 1][1]) continue;   /* only changes */
            printf("  #%u pc=%04X value=%04X (bit12=%d bit13=%d bit11=%d bit9=%d) at sample~%u\n",
                   (unsigned)h, flag_hist[h][0], v, (v >> 12) & 1, (v >> 13) & 1,
                   (v >> 11) & 1, (v >> 9) & 1, flag_hist[h][2]);
            shown++;
        }
    }
    {   /* opcode mix inside the S200 kernel window */
        int o;
        printf("--- S200 kernel opcode histogram (0x826F..0x8A27, op&0x3F) ---\n");
        printf("--- fir_mov was set for %u of those instructions ---\n", (unsigned)fir_cnt);
        for (o = 0; o < 64; o++)
            if (op_hist[o])
                printf("  op%02X: %u\n", o, (unsigned)op_hist[o]);
    }
    {   /* instruction forms used by S200 but never by the (validated) A1600 kernel */
        int k, shown = 0;
        printf("--- instruction forms only the S200 kernel uses (key = op>>6) ---\n");
        for (k = 0; k < 1024 && shown < 40; k++)
            if (form_s200[k] && !form_a1600[k]) {
                printf("  form %03X (word ~%04X): %u\n", k, k << 6, (unsigned)form_s200[k]);
                shown++;
            }
    }
    printf("MULS inner products that overflowed a 32-bit accumulator: %u\n",
           (unsigned)unsp_muls_ovf);
    if (exact_s200 && exact_a1600) {
        int k, shown = 0;
        printf("--- exact instruction words executed by S200 but never by A1600 ---\n");
        for (k = 0; k < 65536 && shown < 60; k++) {
            if (exact_s200[k] >= 64 && exact_a1600[k] == 0) {
                printf("  %04X  x%u\n", k, (unsigned)exact_s200[k]);
                shown++;
            }
        }
    }
    if (argc > 19 && exact_s200) {
        FILE *hf = fopen(argv[19], "wb");
        if (hf) {
            fwrite(exact_s200, sizeof(uint16_t), 65536, hf);
            fwrite(exact_a1600, sizeof(uint16_t), 65536, hf);
            fclose(hf);
            printf("exact instruction histograms written to %s\n", argv[19]);
        }
    }
    if (argc > 17) {                    /* dump both form histograms for diffing */
        FILE *hf = fopen(argv[17], "w");
        int k;
        if (hf) {
            for (k = 0; k < 1024; k++)
                fprintf(hf, "%03X %u %u\n", k, (unsigned)form_s200[k], (unsigned)form_a1600[k]);
            fclose(hf);
            printf("form histogram written to %s\n", argv[17]);
        }
    }
    {   /* the tapped decode-buffer stream (no interpolator) */
        char raw[512];
        const char *dot = strrchr(wav, '.');
        size_t base = dot ? (size_t)(dot - wav) : strlen(wav);
        if (base > sizeof raw - 16) base = sizeof raw - 16;
        memcpy(raw, wav, base); raw[base] = 0;
        strcat(raw, "_tap.wav");
        write_wav_buf(raw, spce_dac_sample_rate(&m), pcm_raw, pcm_raw_n);
    }
    if (lim_on) {
        char o[512];
        const char *dot = strrchr(wav, '.');
        size_t base = dot ? (size_t)(dot - wav) : strlen(wav);
        uint32_t b;
        printf("--- gain / limiter taps ---\n");
        printf("  pre-gain  PC 0xC766: n=%u min=%d max=%d rms=%u\n",
               (unsigned)pre_n, pre_n ? (int)pre_min : 0, pre_n ? (int)pre_max : 0,
               isqrt64(pre_n ? (uint64_t)(pre_sq / pre_n) : 0));
        printf("  limiter   PC 0xC769: n=%u min=%d max=%d rms=%u  clip +%u / -%u\n",
               (unsigned)lim_n, lim_n ? (int)lim_min : 0, lim_n ? (int)lim_max : 0,
               isqrt64(lim_n ? (uint64_t)(lim_sq / lim_n) : 0),
               (unsigned)lim_pos_clip, (unsigned)lim_neg_clip);
        printf("  |v|>>8 hist  pre:");
        for (b = 0; b < 24; b++) if (pre_hist[b]) printf(" %u:%u", (unsigned)b, (unsigned)pre_hist[b]);
        printf("\n                  post:");
        for (b = 0; b < 24; b++) if (lim_hist[b]) printf(" %u:%u", (unsigned)b, (unsigned)lim_hist[b]);
        printf("\n");
        printf("  [0x0001] (DAC volume) = %04X, writes: %u\n",
               m.cpu.ram[0x0001], (unsigned)volw_n);
        for (b = 0; b < volw_n; b++)
            printf("    pc=%04X value=%04X at sample %u\n", volw_hist[b][0],
                   volw_hist[b][1], volw_hist[b][2]);
        if (base > sizeof o - 24) base = sizeof o - 24;
        memcpy(o, wav, base); o[base] = 0; strcat(o, "_pre.wav");
        write_wav_buf(o, spce_dac_sample_rate(&m), pre_dump, pre_dump_n);
        memcpy(o, wav, base); o[base] = 0; strcat(o, "_lim.wav");
        write_wav_buf(o, spce_dac_sample_rate(&m), lim_dump, lim_dump_n);
    }
    if (kern_on && kern_frames) {
        uint32_t i, cmin = 0xFFFFFFFFu, cmax = 0, csum = 0;
        uint32_t wmin = 0xFFFFFFFFu, wmax = 0, wsum = 0;
        for (i = 0; i < kern_frames; i++) {
            if (kern_cost[i] < cmin) cmin = kern_cost[i];
            if (kern_cost[i] > cmax) cmax = kern_cost[i];
            csum += kern_cost[i];
            if (kern_wall[i] < wmin) wmin = kern_wall[i];
            if (kern_wall[i] > wmax) wmax = kern_wall[i];
            wsum += kern_wall[i];
        }
        printf("--- S200 decoder cost per frame (PC 0x8339 deltas, %u frames) ---\n",
               (unsigned)kern_frames);
        printf("  kernel instructions: min=%u avg=%u max=%u\n",
               (unsigned)cmin, (unsigned)(csum / kern_frames), (unsigned)cmax);
        printf("  wall instructions  : min=%u avg=%u max=%u   (real-time budget 984320)\n",
               (unsigned)wmin, (unsigned)(wsum / kern_frames), (unsigned)wmax);
        printf("  frame: kernel / wall\n");
        for (i = 0; i < kern_frames && i < 24; i++)
            printf("    %3u: %8u / %8u\n", (unsigned)i, (unsigned)kern_cost[i],
                   (unsigned)kern_wall[i]);
    }
    if (fiq_on) {
        printf("--- FIQ stage counters ---\n");
        printf("  entry 0xC742=%u   alt 0xC7D8=%u   DAC write 0xC755=%u\n",
               (unsigned)cnt_fiq, (unsigned)cnt_alt, (unsigned)cnt_dac);
        printf("  ring append 0xC78F=%u   decode kick 0xC035=%u   C546=%u\n",
               (unsigned)cnt_ring, (unsigned)cnt_kick, (unsigned)cnt_c546);
        if (cnt_ring)
            printf("  DAC writes per ring append = %.2f (expect 4.00)\n",
                   (double)cnt_dac / (double)cnt_ring);
    }
    if (ctx_on) {
        printf("--- interrupt-context counters ---\n");
        printf("  S200 kernel instructions: main=%u  IRQ=%u  FIQ=%u\n",
               (unsigned)kern_main, (unsigned)kern_irq, (unsigned)kern_fiq);
        printf("  FIQ entries: in main code=%u, preempting an IRQ handler=%u\n",
               (unsigned)fiq_in_main, (unsigned)fiq_preempt_irq);
        printf("  S200 kernel entries (0x82C6) already inside an IRQ: %u\n",
               (unsigned)irq_preempt_other);
        printf("  kernel instructions with FIQ enabled=%u / disabled=%u\n",
               (unsigned)kern_fiq_armed, (unsigned)kern_fiq_disarmed);
        printf("  FIQ entries that interrupted the kernel window: %u\n",
               (unsigned)fiq_hit_kernel);
        printf("  kernel instructions with P_INT_Ctrl FIQ_TMA set=%u / clear=%u"
               "  (int_ctrl now %04X)\n",
               (unsigned)kern_tma_armed, (unsigned)kern_tma_disarmed,
               m.int_ctrl);
        printf("  UART IRQ7 entries=%u, of which hit the kernel window=%u\n",
               (unsigned)cnt_irq7, (unsigned)cnt_irq7_kernel);
    }
    if (rsnap_on && rsnap_n) {
        char o[512];
        const char *dot = strrchr(wav, '.');
        size_t base = dot ? (size_t)(dot - wav) : strlen(wav);
        FILE *f2;
        uint32_t i;
        if (base > sizeof o - 24) base = sizeof o - 24;
        memcpy(o, wav, base); o[base] = 0; strcat(o, "_ring.txt");
        f2 = fopen(o, "w");
        if (f2) {
            /* n read wr flags ringidx slot sample */
            for (i = 0; i < rsnap_n; i++)
                fprintf(f2, "%u %04X %04X %04X %04X %04X %d\n", (unsigned)i,
                        rsnap[i][0], rsnap[i][1], rsnap[i][2], rsnap[i][3],
                        rsnap[i][4], (int16_t)rsnap[i][5]);
            fclose(f2);
            printf("wrote %s (%u appends)\n", o, (unsigned)rsnap_n);
        }
    }
    return 0;
}
