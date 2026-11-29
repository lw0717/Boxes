/* main_linux_ms01.c - NC3000 MS01 music player (Linux/C99, TCC-friendly).
 *
 * Plays a real NC3000 `/midi/音乐N.mid` score through the **device firmware's
 * own SACM_MS01 engine** - i.e. the emulated SPCE061A runs 061.dat (or the
 * NAND `升级061.bin`) and this file is the *host*: it speaks the same byte
 * sequence the NC3000's 6502 firmware does.
 *
 * There is deliberately no "MS01 library image" here any more.  The earlier
 * version of this player linked `ms01_lib.c` / `ms01_image*.c`, the SPCE SDK
 * example `MS01.S37`, and played the score out of a ROM slot.  That was a
 * stop-gap: it never exercised the firmware's real codec path, and it could
 * not be fed anything but SDK-baked songs.  This version uses the firmware.
 *
 * Host sequence (read out of NC3KSYSNOR.nor bank 0, see
 * ../docs/NC3000_MS01音乐复现_20260926.md):
 *
 *   0xBB 0x0A                 link handshake, answers 0xBB 0xFA   ($FDE0)
 *   0x44 <0..15>              volume                              ($FAEE)
 *   0x55 <6/9/12/15/18>       speed                               ($FB01)
 *   0x99 0x00                 select MS01                         ($FE2A)
 *   0x33 + 15 bytes  x N      score body                          ($FC7D)
 *   0x22 + len + payload      score tail                          ($FCB6)
 *
 * Firmware-side facts that shape the host code:
 *   - The `0x99` handler runs the codec start-up and only then enables the
 *     audio FIQ; it waits until the stream is established, and the DSP's
 *     "established" test needs the pair counter [0x0729] (0x118 = 280 words =
 *     560 bytes) to count down to zero.  A score shorter than that must be
 *     padded - the real host pushes a whole RAM buffer, so we pad with 0x00
 *     (0xFF padding at the *end* would be stripped as NAND filler).
 *   - MS01 output goes to **DAC2 (0x7016)**, unsigned with 0x8000 as mid
 *     scale, at the firmware's own TimerA rate (0xFE7F -> 63833 Hz).
 *   - The engine stops writing DAC2 samples when the score ends (no loop);
 *     that silence is what ends the render here.
 *
 * build (from spce061a/):
 *   tcc -O2 -I emu -I host -o build\ms01play.exe emu\main_linux_ms01.c ^
 *       host\nc3000_dsp.c emu\spce061a.c emu\unsp.c emu\firmware_061.c ^
 *       host\firmware_061_nand.c
 *
 * usage:
 *   build\ms01play.exe 1                       ; song 1 of the extracted set
 *   build\ms01play.exe <score.bin> out.wav     ; any raw MS01 score
 *   options: -t <sec> -v <0..15> -s <0..4> -fw <nand|061> -nopad
 *            -maxm <M instr> -diag -pctrace <file>
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "spce061a.h"
#include "nc3000_dsp.h"

extern const uint16_t firmware_061[];          /* 061.dat      (rom/061.dat)   */
extern const uint16_t firmware_061_nand[];     /* 升级061.bin  (from the NAND) */

#define FW_BASE       0x8200u
#define FW_END        0x10000u
#define VECTOR_TABLE  0xFC00u

/* The firmware retires ~50M instructions per second of 63833 Hz audio
 * (measured: 487M instructions -> 9.86 s).  The whole-song default budget
 * covers ~50 s; longer scores simply stop earlier via the silence test. */
#define INSN_PER_SEC  50000000u

/* end-of-song: no new DAC2 sample for ~1.2 s of emulated time */
#define IDLE_INSN     60000000u

static spce_t m;
static nc3000_link_t link;
static int16_t *pcm;
static uint32_t pcm_n, pcm_cap;
static uint32_t last_sample_budget, budget;

/* ------------------------------------------------------------ diagnostics */
static int diag;
static uint16_t *pc_trace;
static uint32_t pc_trace_n, pc_trace_cap;
static int pc_trace_armed;
static const char *pc_trace_path;
static uint32_t vec_addr[11], vec_hits[11];
static uint32_t pc_hist[0x100];
static uint32_t wr_hits, last_0000, last_0727, last_0729;

/* -diag: watch the cells that decide whether the engine starts at all */
static void wr_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    if (!diag || wr_hits > 60) return;
    if (addr == 0x0000u && value != last_0000) {
        printf("    [wr] 0000: %04X -> %04X  (pc=%04X)\n", last_0000, value, m.cpu.r[7]);
        last_0000 = value; wr_hits++;
    } else if (addr == 0x0727u && value != last_0727) {
        printf("    [wr] 0727: %04X -> %04X  (pc=%04X)\n", last_0727, value, m.cpu.r[7]);
        last_0727 = value; wr_hits++;
    } else if (addr == 0x0729u && value != last_0729) {
        printf("    [wr] 0729: %04X -> %04X  (pc=%04X)\n", last_0729, value, m.cpu.r[7]);
        last_0729 = value; wr_hits++;
    }
}

static void tr_cb(void *ctx, uint16_t pc, uint16_t op)
{
    int i;
    (void)ctx; (void)op;
    pc_hist[pc >> 8]++;
    if (pc_trace) {
        if (pc == 0xC437u && !pc_trace_armed) { pc_trace_armed = 1; pc_trace_n = 0; }
        if (pc_trace_armed && pc_trace_n < pc_trace_cap) pc_trace[pc_trace_n++] = pc;
    }
    if (diag)
        for (i = 1; i < 11; i++)
            if (vec_addr[i] && pc == vec_addr[i]) { vec_hits[i]++; return; }
}

/* ------------------------------------------------------------- audio tap */
static void dac_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    /* io_trace fires for *every* peripheral write; MS01 audio is DAC2.
     * The on-chip DAC is unsigned with 0x8000 = mid scale. */
    if (addr != 0x7016u) return;
    if (pcm_n < pcm_cap) {
        pcm[pcm_n++] = (int16_t)((int32_t)value - 0x8000);
        last_sample_budget = budget;
    }
}

static uint32_t isqrt64(uint64_t n)
{
    uint64_t x, y;
    if (n == 0) return 0;
    x = n; y = (n + 1) / 2;
    while (y < x) { x = y; y = (x + n / x) / 2; }
    return (uint32_t)x;
}

static void write_wav(const char *path, uint32_t rate)
{
    FILE *f = fopen(path, "wb");
    uint32_t i, n = pcm_n, data = n * 2, riff = 36 + data;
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
    if (n) fwrite(pcm, 2, n, f);
    fclose(f);
    printf("wrote %s: %u samples @ %u Hz (%.2f s)\n", path, (unsigned)n,
           (unsigned)rate, rate ? (double)n / rate : 0.0);
}

/* ---------------------------------------------------------------- score */
static uint8_t score[1 << 20];

static int file_exists(const char *p)
{
    FILE *f = fopen(p, "rb");
    if (!f) return 0;
    fclose(f);
    return 1;
}

/* Accept either a path or the number of a song from the extracted /midi set
 * (out/midi_orig/NC3000原机的midi/音乐N.mid, extracted from info's rar).
 * The Chinese directory/file names are written as GBK byte escapes on purpose:
 * this source file is UTF-8, but TCC hands the bytes straight to the Windows
 * CRT, whose fopen() uses the ANSI code page (GBK here).  A path passed on the
 * command line is already in that code page, which is why argv works directly. */
#define GBK_NC3000_YUANJIDEMIDI "NC3000\xD4\xAD\xBB\xFA\xB5\xC4midi"
#define GBK_YINYUE              "\xD2\xF4\xC0\xD6"
static void resolve_score(const char *arg, char *out, size_t outsz)
{
    static const char *dirs[] = {
        "..\\out\\midi_orig\\" GBK_NC3000_YUANJIDEMIDI,
        "out\\midi_orig\\" GBK_NC3000_YUANJIDEMIDI,
        "..\\..\\out\\midi_orig\\" GBK_NC3000_YUANJIDEMIDI,
    };
    const char *rest = arg;
    while (*rest >= '0' && *rest <= '9') rest++;
    if (*arg && !*rest) {
        size_t i;
        for (i = 0; i < sizeof dirs / sizeof dirs[0]; i++) {
            snprintf(out, outsz, "%s\\" GBK_YINYUE "%s.mid", dirs[i], arg);
            if (file_exists(out)) return;
        }
        snprintf(out, outsz, "%s\\" GBK_YINYUE "%s.mid", dirs[0], arg);
        return;
    }
    snprintf(out, outsz, "%s", arg);
}

static uint32_t load_score(const char *path, int pad)
{
    FILE *f = fopen(path, "rb");
    uint32_t len;
    if (!f) { printf("cannot open score %s\n", path); return 0; }
    len = (uint32_t)fread(score, 1, sizeof score, f);
    fclose(f);
    /* the NAND pads every score with 0xFF up to one 16 KB block */
    while (len > 0 && score[len - 1] == 0xFF) len--;
    printf("score %s: %u bytes\n", path, (unsigned)len);
    if (!len) return 0;
    if (pad && len < 640u) {
        uint32_t extra = 640u - len;
        memset(score + len, 0x00, extra);
        len = 640u;
        printf("  padded to %u bytes (%u x 0x00): the DSP's stream-established "
               "counter needs 560 bytes to count down\n",
               (unsigned)len, (unsigned)extra);
    }
    return len;
}

/* ------------------------------------------------------------------ main */
static void usage(const char *argv0)
{
    printf("usage: %s <score|1..20> [out.wav] [options]\n", argv0);
    printf("  -t <sec>      render at most <sec> seconds (0 = until the song ends)\n");
    printf("  -v <0..15>    volume        (0x44)\n");
    printf("  -s <0..4>     speed index   (0x55, host table 06/09/0C/0F/12)\n");
    printf("  -fw <nand|061>  which firmware to run (default 061)\n");
    printf("  -maxm <M>     instruction budget in millions (default: by -t)\n");
    printf("  -nopad        do not pad short scores to 640 bytes\n");
    printf("  -diag         print firmware-side diagnostics\n");
    printf("  -pctrace <f>  dump the PC trace from the 0x99 handler to <f>\n");
}

int main(int argc, char **argv)
{
    char scorepath[512] = "";
    char wav[512] = "ms01.wav";
    uint32_t len, max_steps, pos = 0, sent = 0;
    int vol = 8, spd = 2, pad = 1, tail_sent = 0, i;
    int use_nand = 0;
    uint32_t maxm = 0;                    /* -maxm override, in millions */
    double seconds = 0.0;

    if (argc < 2) { usage(argv[0]); return 1; }
    resolve_score(argv[1], scorepath, sizeof scorepath);
    if (argc > 2 && argv[2][0] != '-') snprintf(wav, sizeof wav, "%s", argv[2]);
    for (i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "-t") && i + 1 < argc) seconds = atof(argv[++i]);
        else if (!strcmp(argv[i], "-v") && i + 1 < argc) vol = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-s") && i + 1 < argc) spd = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-fw") && i + 1 < argc)
            use_nand = !strcmp(argv[++i], "nand");
        else if (!strcmp(argv[i], "-nopad")) pad = 0;
        else if (!strcmp(argv[i], "-diag")) diag = 1;
        else if (!strcmp(argv[i], "-pctrace") && i + 1 < argc) pc_trace_path = argv[++i];
        else if (!strcmp(argv[i], "-maxm") && i + 1 < argc)
            maxm = (uint32_t)strtoul(argv[++i], 0, 0);
    }
    len = load_score(scorepath, pad);
    if (!len) return 1;

    /* -t is a hard time limit; without it, budget ~50 s and let the
     * end-of-song silence test stop the render. */
    max_steps = (seconds > 0.0) ? (uint32_t)(seconds * INSN_PER_SEC)
                                : 50u * INSN_PER_SEC;
    if (maxm) max_steps = maxm * 1000000u;

    pcm_cap = 1u << 22;                       /* 4 M samples ~ 66 s @63833 */
    pcm = (int16_t *)malloc(pcm_cap * sizeof(int16_t));
    if (!pcm) { printf("out of memory\n"); return 1; }
    if (pc_trace_path) {
        pc_trace_cap = 1u << 22;
        pc_trace = (uint16_t *)malloc(pc_trace_cap * sizeof(uint16_t));
    }

    spce_init(&m, use_nand ? firmware_061_nand : firmware_061, FW_BASE, FW_END);
    for (i = 0; i < 11; i++) m.cpu.vec_area[i] = (use_nand ? firmware_061_nand
                                                          : firmware_061)
                                                 [VECTOR_TABLE + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    for (i = 0; i < 11; i++) vec_addr[i] = m.cpu.vec_area[i];
    m.io_trace = dac_cb;
    m.cpu.trace = tr_cb;
    m.cpu.wr_trace = wr_cb;
    m.cpu.ld_sets_flags = 1;                  /* MAME semantics - the MS01
                                               * firmware relies on a load
                                               * setting Z (see the doc) */
    m.khz_on = 1;                             /* its 1 kHz timebase is on */
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = m.cpu.vec_area[2];           /* vec 2 = RESET */

    n3_init(&link, &m, 40);
    link.no_hold = 1;                         /* data-driven: do not gate the
                                               * audio FIQ on the ring level */
    printf("%s firmware, reset entry $%04X\n",
           use_nand ? "NAND 升级061.bin" : "061.dat", m.cpu.r[7]);

    /* boot, then offer the handshake until the firmware answers */
    {
        int linked = 0;
        for (i = 0; i < 20 && !linked; i++) {
            uint32_t k;
            for (k = 0; k < 200000u; k++) {
                spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
            }
            linked = n3_link(&link);
        }
        printf("link 0xBB0A: %s\n", linked ? "OK 0xBBFA" : "FAIL");
        if (!linked) return 1;
    }

    /* volume/speed must be sent before 0x99: the chip's stop/idle routine
     * resets [0x0001]/[0x0002] and would undo them (see 协议对照 §7). */
    n3_volume(&link, (uint8_t)vol);
    n3_speed(&link, (uint8_t)spd);
    n3_run_steps(&link, 4000);
    n3_start(&link, 0x00);                    /* 0x99 0x00 = MS01 */
    for (i = 0; i < 200 && !m.cpu.ram[0x04CE]; i++) n3_run_steps(&link, 10000);
    printf("0x99 0x00 -> [0x04CE]=%04X (%s)\n", m.cpu.ram[0x04CE],
           m.cpu.ram[0x04CE] == 3 ? "MS01" : "??");

    budget = 0;
    while (budget < max_steps && pcm_n < pcm_cap) {
        uint32_t k;
        n3_run_steps(&link, 64);
        budget += 64;
        if (pcm_n && budget - last_sample_budget > IDLE_INSN) {
            printf("[end] no new samples for %u instructions - song finished\n",
                   (unsigned)(budget - last_sample_budget));
            break;
        }
        if (n3_busy(&link)) continue;         /* host pushes only when the
                                               * chip's IOB14 ready line is low */
        if (pos < len) {
            if (len - pos >= 15) {
                n3_stream2(&link, score + pos);   /* 0x33 + 15 bytes */
                pos += 15;
                sent++;
            } else {
                n3_stream1(&link, (uint16_t)(len - pos), score + pos);
                pos = len;
                tail_sent = 1;
            }
        } else if (!tail_sent) {
            tail_sent = 1;
        } else {
            for (k = 0; k < 64; k++) n3_run_steps(&link, 64);
            budget += 4096;
        }
    }

    /* stop the way the NC3000 does, then report */
    n3_stop_ack(&link);
    n3_sleep(&link);
    {
        uint32_t j, peak = 0;
        double sum = 0.0;
        for (j = 0; j < pcm_n; j++) {
            uint32_t v = (uint32_t)(pcm[j] < 0 ? -pcm[j] : pcm[j]);
            sum += (double)pcm[j] * (double)pcm[j];
            if (v > peak) peak = v;
        }
        printf("fed %u of %u bytes in %u blocks (tail=%d); %u instructions\n",
               (unsigned)pos, (unsigned)len, (unsigned)sent, tail_sent,
               (unsigned)link.steps);
        printf("  pcm: %u samples  peak=%u  rms=%u\n", (unsigned)pcm_n,
               (unsigned)peak, (unsigned)(pcm_n ? isqrt64((uint64_t)(sum / pcm_n)) : 0));
    }
    {
        uint32_t rate = spce_dac_sample_rate(&m);
        write_wav(wav, rate ? rate : 63833u);
    }

    if (diag) {
        uint32_t j, k, best[8], bestp[8];
        printf("  firmware rate=%u Hz  int_ctrl=%04X  timerA=%04X/%04X "
               "timerB=%04X/%04X\n", (unsigned)spce_dac_sample_rate(&m),
               m.int_ctrl, m.timer_a_ctrl, m.timer_a_data,
               m.timer_b_ctrl, m.timer_b_data);
        printf("  vector entries:");
        for (j = 1; j < 11; j++)
            printf(" %04X:%u%s", (unsigned)vec_addr[j], (unsigned)vec_hits[j],
                   j == 10 ? "\n" : "");
        for (j = 0; j < 8; j++) { best[j] = 0; bestp[j] = 0; }
        for (j = 0; j < 0x100; j++) {
            uint32_t v = pc_hist[j];
            for (k = 0; k < 8; k++) if (v > best[k]) break;
            if (k < 8) {
                memmove(&best[k + 1], &best[k], (7 - k) * sizeof best[0]);
                memmove(&bestp[k + 1], &bestp[k], (7 - k) * sizeof bestp[0]);
                best[k] = v; bestp[k] = j << 8;
            }
        }
        printf("  hottest code pages:");
        for (j = 0; j < 8; j++)
            printf(" %04X:%u", (unsigned)bestp[j], (unsigned)best[j]);
        printf("\n");
    }
    if (pc_trace) {
        FILE *tf = fopen(pc_trace_path, "wb");
        if (tf) {
            fwrite(pc_trace, sizeof(uint16_t), pc_trace_n, tf);
            fclose(tf);
            printf("  PC trace: %u instructions from 0xC437 -> %s\n",
                   (unsigned)pc_trace_n, pc_trace_path);
        }
    }
    return pcm_n ? 0 : 2;
}
