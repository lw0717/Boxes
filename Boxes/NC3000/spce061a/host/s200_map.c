/* s200_map.c - where does the S200 decoder actually put its output?
 *
 * Drives the firmware's S200 kernel the same way s200_kern.c does, but
 * classifies every data write by region and remembers which PC made it, so we
 * can tell whether the decoded frame really lands in the buffer the playback
 * FIQ reads ([0x04C1], initialised to 0x019F by 0xC4B6) or somewhere else.
 *
 *   tcc -O2 -I emu -o build\s200_map.exe host\s200_map.c emu\spce061a.c emu\unsp.c emu\firmware_061.c
 *   build\s200_map.exe <file> [stream_off] [calls]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "spce061a.h"

extern const uint16_t firmware_061[];

#define FW_BASE   0x8200u
#define FW_END    0x10000u
#define WIN_BASE  0x1000u
#define WIN_WORDS 0x5800u
#define SENT      0x1000u
#define STRM      (WIN_BASE + 0x20u)

#define REGIONS 8
static const struct { const char *name; uint16_t lo, hi; } regions[REGIONS] = {
    { "019F-023E (FIQ read buf)", 0x019F, 0x023F },
    { "0537-05E1 (kernel out)",   0x0537, 0x05E1 },
    { "04C0-0560 (state)      ",  0x04C0, 0x0560 },
    { "06D0-06F0 (coeff)      ",  0x06D0, 0x06F0 },
    { "0500-0536 (scratch)    ",  0x0500, 0x0536 },
    { "0760-0790 (audio ring) ",  0x0760, 0x0790 },
    { "0000-0200 (lo ram)     ",  0x0000, 0x0200 },
    { "other                   ",  0xFFFF, 0xFFFF },
};
static uint32_t region_writes[REGIONS];
static struct { uint16_t pc, addr; uint32_t n; } pchits[64];
static uint32_t pchits_n;
static struct { uint16_t pc, addr; uint32_t n; } lohits[32];
static uint32_t lohits_n;
static int trace_regions;
static int snap_on;
static uint16_t snap[16 * 8];
static uint32_t snap_n;

/* per-subframe stage dump: which of the two 0x87F6 passes / 0x85C1 calls
 * collapses the buffer? */
static uint32_t cur_call;
static int stage_log;
/* frame-level probes: excitation right after 0x8704 returns (PC=0x839B) and
 * the final buffer after the 4-subframe IIR loop (PC=0x8477) */
static int probe_on;
static uint16_t probe_exc[170], probe_out[170];
static uint32_t probe_n;
static int probe_slot;

static spce_t m;
static uint16_t win[WIN_WORDS];
static uint16_t *ram;
static int16_t pcm[1 << 21];      /* from 0x0537, i.e. the transfer source */
static uint32_t pcm_n;
static int16_t pcm541[1 << 21];   /* from 0x0541, what was measured before  */
static uint32_t pcm541_n;

static void stage_dump(const char *tag)
{
    int k, mx = -32768, mn = 32767;
    double s = 0;
    for (k = 0; k < 160; k++) {
        int v = (int16_t)ram[0x0541 + k];
        s += (double)v * v;
        if (v > mx) mx = v;
        if (v < mn) mn = v;
    }
    printf("      %-22s rms=%7.1f [%6d..%6d] :", tag, sqrt(s / 160), mn, mx);
    for (k = 0; k < 8; k++) printf(" %d", (int16_t)ram[0x0541 + k]);
    printf("\n");
}

/* PC-triggered snapshot: 0x8339 is the first instruction after the frame's
 * parameters have been read and the codebook vector built, i.e. the only point
 * where 0x0537..0x0539 still hold the raw bit-stream fields. */
static void tr_cb(void *ctx, uint16_t pc, uint16_t op)
{
    (void)ctx; (void)op;
    if (!snap_on) return;
    if (pc == 0x8339 && snap_n < 16) {
        snap[snap_n * 8 + 0] = ram[0x0537];
        snap[snap_n * 8 + 1] = ram[0x0538];
        snap[snap_n * 8 + 2] = ram[0x0539];
        snap[snap_n * 8 + 3] = ram[0x0505];
        snap[snap_n * 8 + 4] = ram[0x0504];
        snap[snap_n * 8 + 5] = ram[0x04E4];
        snap[snap_n * 8 + 6] = ram[0x04C0];
        snap[snap_n * 8 + 7] = ram[0x04E3];
        snap_n++;
        snap_on = 0;                    /* only the first hit of this call */
    }
    if (probe_on && probe_slot < 2) {
        /* inside the 0x8704 excitation loop: at 0x876A the 2-tap product's high
         * word is still in r4 and [0x06DD] (noise) is about to be loaded */
        if (stage_log && cur_call < 4 && pc == 0x8772 && ram[0x06DC] < 11) {
            int idx = ram[0x06DC];
            printf("      [loop %2d] stored=%-7d (r4) noise=%-7d D4=%-6d D5=%-6d D8=%-7d D9=%-7d LCG=%-6d buf[%d]=%d\n",
                   idx, (int16_t)m.cpu.r[4], (int16_t)ram[0x06DD],
                   (int16_t)ram[0x06D4], (int16_t)ram[0x06D5],
                   (int16_t)ram[0x06D8], (int16_t)ram[0x06D9],
                   (int16_t)ram[0x04FF], idx, (int16_t)ram[0x0541 + idx]);
        }
        if (stage_log && cur_call < 4 && ram[0x06D1] == 0) {
            if (pc == 0x83E4) {
                int k;
                printf("      [83E4] coefptr=%04X srcptr=%04X  state(0537..0540):",
                       ram[0x04CF], ram[0x04D0]);
                for (k = 0; k < 10; k++) printf(" %d", (int16_t)ram[0x0537 + k]);
                printf("\n      [83E4] 0520..0529 (copy source):");
                for (k = 0; k < 10; k++) printf(" %d", (int16_t)ram[0x0520 + k]);
                printf("\n");
            }
            else if (pc == 0x83F0)      stage_dump("after 87F6 #1 (06DF)");
            else if (pc == 0x8404) stage_dump("after 85C1 A666  ");
            else if (pc == 0x8417) stage_dump("after 85C1 C000  ");
            else if (pc == 0x842F) stage_dump("after 87F6 #2 (06D4)");
            else if (pc == 0x8463) stage_dump("after 8603       ");
        }
        if (pc == 0x83D8) {             /* just returned from call 0x84C3 */
            int k;
            printf("    [83D8] 06DF..06E9:");
            for (k = 0; k < 11; k++) printf(" %04X", ram[0x06DF + k]);
            printf("\n    [83D8] 06D4..06DD:");
            for (k = 0; k < 10; k++) printf(" %04X", ram[0x06D4 + k]);
            printf("\n    [83D8] 06EA..06F3:");
            for (k = 0; k < 10; k++) printf(" %04X", ram[0x06EA + k]);
            printf("\n    [83D8] 070B..070F:");
            for (k = 0; k < 5; k++) printf(" %04X", ram[0x070B + k]);
            printf("\n");
            printf("    [83D8] 06DE=%04X (11th coef for 06D4 pass) 06D9=%04X 06DD=%04X 06EE=%04X\n",
                   ram[0x06DE], ram[0x06D9], ram[0x06DD], ram[0x06EE]);
            printf("    [83D8] state 0537..0540:");
            for (k = 0; k < 10; k++) printf(" %d", (int16_t)ram[0x0537 + k]);
            printf("\n    [83D8] buf 0541..0550:");
            for (k = 0; k < 16; k++) printf(" %d", (int16_t)ram[0x0541 + k]);
            printf("\n");
        }
        if (pc == 0x839B) {             /* just returned from the 0x8704 synthesis */
            int k;
            for (k = 0; k < 170; k++) probe_exc[k] = ram[0x0541 + k];
            if (probe_slot == 0) {
                printf("    [839B] 04F2 gain=%04X 04F3=%04X 04F4=%04X 04D6=%04X 04D7=%04X 04D8=%04X\n",
                       ram[0x04F2], ram[0x04F3], ram[0x04F4], ram[0x04D6], ram[0x04D7], ram[0x04D8]);
                printf("    [839B] pulse: 0500=%04X 0501=%04X 0502=%04X 06DA=%04X 06DB=%04X 06DD=%04X 04FF=%04X\n",
                       ram[0x0500], ram[0x0501], ram[0x0502], ram[0x06DA], ram[0x06DB], ram[0x06DD], ram[0x04FF]);
                printf("    [839B] param block 04E5..04F1:");
                for (k = 0; k < 13; k++) printf(" %04X", ram[0x04E5 + k]);
                printf("\n    [839B] coef 06D4..06DD:");
                for (k = 0; k < 10; k++) printf(" %04X", ram[0x06D4 + k]);
                printf("\n    [839B] 0505..0517:");
                for (k = 0; k < 19; k++) printf(" %04X", ram[0x0505 + k]);
                printf("\n");
                {
                    double s1 = 0, s2 = 0; int m1 = 0, m2 = 0; uint16_t a;
                    for (a = 0x0541; a < 0x0541 + 80; a++) { int v = (int16_t)ram[a]; s1 += (double)v*v; if (v>m1) m1=v; if (-v>m1) m1=-v; }
                    for (a = 0x0541 + 80; a <= 0x05E0; a++) { int v = (int16_t)ram[a]; s2 += (double)v*v; if (v>m2) m2=v; if (-v>m2) m2=-v; }
                    printf("    [839B] exc halves: 1st rms=%.1f(max %d)  2nd rms=%.1f(max %d)"
                           "   0503=%04X 0504=%04X 0507=%04X 04F4=%04X 06DA=%04X 06DB=%04X\n",
                           sqrt(s1/80), m1, sqrt(s2/80), m2,
                           ram[0x0503], ram[0x0504], ram[0x0507], ram[0x04F4],
                           ram[0x06DA], ram[0x06DB]);
                }
            }
            probe_slot++;
        } else if (pc == 0x8477 && probe_slot == 1) {   /* IIR loop finished */
            int k;
            for (k = 0; k < 170; k++) probe_out[k] = ram[0x0541 + k];
            probe_slot = 2;
        }
    }
}
static int16_t pcm[1 << 21];      /* from 0x0537, i.e. the transfer source */
static uint32_t pcm_n;
static int16_t pcm541[1 << 21];   /* from 0x0541, what was measured before  */
static uint32_t pcm541_n;

static void dac_cb(void *ctx, uint16_t addr, uint16_t value) { (void)ctx; (void)addr; (void)value; }

static void wr_cb(void *ctx, uint16_t addr, uint16_t value)
{
    int i;
    (void)ctx; (void)value;
    if (!trace_regions) return;
    if (addr < 0x019F) {
        uint32_t k;
        for (k = 0; k < lohits_n; k++)
            if (lohits[k].pc == m.cpu.r[7] && lohits[k].addr == addr) { lohits[k].n++; break; }
        if (k == lohits_n && lohits_n < 32) {
            lohits[lohits_n].pc = m.cpu.r[7];
            lohits[lohits_n].addr = addr;
            lohits[lohits_n].n = 1;
            lohits_n++;
        }
    }
    for (i = 0; i < REGIONS; i++) {
        if (i == REGIONS - 1) break;
        if (addr >= regions[i].lo && addr <= regions[i].hi) {
            uint32_t k;
            region_writes[i]++;
            for (k = 0; k < pchits_n; k++)
                if (pchits[k].pc == m.cpu.r[7] && pchits[k].addr == addr)
                    { pchits[k].n++; return; }
            if (pchits_n < 64) {
                pchits[pchits_n].pc = m.cpu.r[7];
                pchits[pchits_n].addr = addr;
                pchits[pchits_n].n = 1;
                pchits_n++;
            }
            return;
        }
    }
    region_writes[REGIONS - 1]++;
}

static uint32_t call_fn(uint16_t addr, uint32_t budget)
{
    unsp_t *c = &m.cpu;
    c->r[0] = 0x07FF;
    c->r[7] = addr;
    c->ram[0x07FF] = SENT;
    c->ram[0x07FE] = c->r[6];
    c->r[0] = 0x07FD;
    return unsp_run_until(c, SENT, budget);
}

static const uint8_t *file; static uint32_t file_bytes, file_pos;
static void window_pull(void)
{
    uint32_t space = WIN_WORDS - (STRM - WIN_BASE);
    uint32_t words = (file_bytes - file_pos) / 2;
    if (words > space) words = space;
    if (!words) return;
    memcpy(win + (STRM - WIN_BASE), file + file_pos, words * 2);
    file_pos += words * 2;
}

static void dump(const char *tag, uint16_t from, uint16_t to)
{
    uint16_t a;
    printf("%s (%04X..%04X):\n  ", tag, from, to);
    for (a = from; a <= to; a++) {
        printf("%04X ", ram[a]);
        if (((a - from) & 15) == 15) printf("\n  ");
    }
    printf("\n");
}

int main(int argc, char **argv)
{
    static uint8_t buf[1 << 22];
    const char *in = argc > 1 ? argv[1] : "../out/s200test.bin";
    uint32_t off = argc > 2 ? (uint32_t)strtoul(argv[2], 0, 0) : 0;
    uint32_t want = argc > 3 ? (uint32_t)strtoul(argv[3], 0, 0) : 3;
    int xform = argc > 4 ? atoi(argv[4]) : 0;
    uint32_t force_mult = argc > 5 ? (uint32_t)strtoul(argv[5], 0, 0) : 0;
    uint32_t force_gaintab = argc > 6 ? (uint32_t)strtoul(argv[6], 0, 0) : 0;
    uint32_t n, i, calls;
    FILE *f;

    f = fopen(in, "rb");
    if (!f) { printf("cannot open %s\n", in); return 1; }
    n = (uint32_t)fread(buf, 1, sizeof buf, f);
    fclose(f);
    if (off > n) off = 0;
    file = buf + off; file_bytes = (n - off) & ~1u; file_pos = 0;
    {   /* stream transforms, to test the word/bit packing convention */
        static const uint8_t revb[16] = { 0,8,4,12,2,10,6,14,1,9,5,13,3,11,7,15 };
        uint32_t k;
        /* the 6-byte container header keeps its order; only the audio payload
         * (from byte 6, which is the first bit-stream word) is transformed */
        if (xform == 1) {                       /* swap bytes inside each word */
            for (k = 6; k + 1 < file_bytes; k += 2) {
                uint8_t t = buf[off + k]; buf[off + k] = buf[off + k + 1]; buf[off + k + 1] = t;
            }
        } else if (xform == 2) {                /* reverse bits in every byte */
            for (k = 6; k < file_bytes; k++) {
                uint8_t v = buf[off + k];
                buf[off + k] = (uint8_t)((revb[v & 15] << 4) | revb[v >> 4]);
            }
        } else if (xform == 3) {                /* swap bytes + reverse bits */
            for (k = 6; k + 1 < file_bytes; k += 2) {
                uint8_t t = buf[off + k]; buf[off + k] = buf[off + k + 1]; buf[off + k + 1] = t;
            }
            for (k = 6; k < file_bytes; k++) {
                uint8_t v = buf[off + k];
                buf[off + k] = (uint8_t)((revb[v & 15] << 4) | revb[v >> 4]);
            }
        }
    }
    printf("stream transform: %d\n", xform);

    spce_init(&m, firmware_061, FW_BASE, FW_END);
    m.io_trace = dac_cb;
    m.cpu.win = win;
    m.cpu.win_base = WIN_BASE;
    m.cpu.win_end = (uint16_t)(WIN_BASE + WIN_WORDS);
    m.cpu.wr_trace = wr_cb;
    m.cpu.trace = tr_cb;
    ram = m.cpu.ram;
    memset(win, 0, sizeof win);
    win[0] = SENT;
    window_pull();

    /* firmware's own audio init (0xC41E..0xC434) */
    ram[0x0000] = 0x0000;
    ram[0x0001] = 0x8000;
    ram[0x0002] = 0x000C;
    ram[0x0003] = 0x0002;
    ram[0x0004] = 0x0002;
    ram[0x0005] = 0x0002;
    ram[0x0000] = 0x1000;
    ram[0x04CE] = 2;
    ram[0x04C0] = STRM;

    call_fn(0x8254, 20000);
    printf("after header: 04C3=%04X 04C4=%04X 04D2=%04X 04D4=%04X 04CD=%04X 04E3=%04X\n",
           ram[0x04C3], ram[0x04C4], ram[0x04D2], ram[0x04D4], ram[0x04CD], ram[0x04E3]);
    call_fn(0xC8C6, 400000);
    printf("after init:   04D4=%04X 04D5=%04X 04D6=%04X 04D7=%04X 04D8=%04X 04CD=%04X\n",
           ram[0x04D4], ram[0x04D5], ram[0x04D6], ram[0x04D7], ram[0x04D8], ram[0x04CD]);

    /* mimic the firmware's playback start (0xC4AC..0xC4BC): clear the ping-pong
     * buffer, point the FIQ read pointer at the first half and the decoder's
     * write pointer (used by the transfer at 0x8496) at the second half. */
    {
        uint16_t a;
        for (a = 0x019F; a <= 0x019F + 2 * 160; a++) ram[a] = 0;
        ram[0x04C1] = 0x019F;
        ram[0x04C2] = 0x019F + 160;
    }

    trace_regions = 1;
    snap_on = 1;
    stage_log = 1;
    for (calls = 0; calls < want; calls++) {
        uint32_t used;
        cur_call = calls;
        if (force_mult) {
            ram[0x04F3] = (uint16_t)force_mult;   /* [0x06D4]/[0x06D6] multiplier */
            ram[0x04F4] = (uint16_t)force_gaintab; /* gain-ladder index */
        }
        for (i = 0; i < REGIONS; i++) region_writes[i] = 0;
        pchits_n = 0; lohits_n = 0;
        if (calls >= 3) trace_regions = 0;
        snap_on = 1;
        probe_on = 1;
        probe_slot = 0;
        m.cpu.r[1] = 2;
        used = call_fn(0x82C6, 20000000);
        if (calls >= 3) trace_regions = 0;
        snap_on = 0;
        probe_on = 0;
        if (calls < 8) {           /* where does the silence floor come from? */
            uint32_t k; double s1 = 0, s2 = 0, s3 = 0;
            int m1 = 0, m2 = 0, m3 = 0, v;
            for (k = 0; k < 160; k++) {
                v = (int16_t)ram[0x0541 + k]; s1 += (double)v * v; if (v > m1) m1 = v; if (-v > m1) m1 = -v;
                v = (int16_t)ram[0x023F + k]; s2 += (double)v * v; if (v > m2) m2 = v; if (-v > m2) m2 = -v;
            }
            for (k = 0; k < 10; k++) {
                v = (int16_t)ram[0x0537 + k]; s3 += (double)v * v; if (v > m3) m3 = v; if (-v > m3) m3 = -v;
            }
            printf("    [rms] kernel 0541=%.1f(max %d)  played 023F=%.1f(max %d)  state 0537=%.1f(max %d)\n",
                   sqrt(s1 / 160), m1, sqrt(s2 / 160), m2, sqrt(s3 / 10), m3);
        }
        if (calls >= 18 && calls < 22) {
            uint32_t k; double sa = 0, sb = 0; int mx = 0, mn = 0, mv = 0;
            for (k = 0; k < 160; k++) { int v = (int16_t)probe_exc[k]; sa += (double)v*v; if (v>mx) mx=v; if (v<mn) mn=v; }
            for (k = 0; k < 160; k++) { int v = (int16_t)probe_out[k]; sb += (double)v*v; if (v>mv) mv=v; }
            printf("  probe call %u: excitation rms=%.1f [%d..%d]   after-IIR rms=%.1f max=%d\n",
                   (unsigned)calls, sqrt(sa/160), mn, mx, sqrt(sb/160), mv);
            printf("    exc[0..15]  :");
            for (k = 0; k < 16; k++) printf(" %d", (int16_t)probe_exc[k]);
            printf("\n    out[0..15]  :");
            for (k = 0; k < 16; k++) printf(" %d", (int16_t)probe_out[k]);
            printf("\n");
        }
        printf("--- call %u: %u cyc | 04E5=%04X 04E6=%04X 04E7=%04X 0505=%04X 0506=%04X 0507=%04X 04F3=%04X ---\n",
               (unsigned)calls, (unsigned)used, ram[0x04E5], ram[0x04E6], ram[0x04E7],
               ram[0x0505], ram[0x0506], ram[0x0507], ram[0x04F3]);
        if (calls < 3) {
            for (i = 0; i < REGIONS; i++)
                if (region_writes[i])
                    printf("    %s : %u\n", regions[i].name, (unsigned)region_writes[i]);
            {
                uint32_t k;
                printf("    first writers:");
                for (k = 0; k < pchits_n && k < 12; k++)
                    printf(" pc%04X->%04X(x%u)", pchits[k].pc, pchits[k].addr, (unsigned)pchits[k].n);
                printf("\n");
                printf("    lo-ram writers (addr<019F):");
                for (k = 0; k < lohits_n && k < 12; k++)
                    printf(" pc%04X->%04X(x%u)", lohits[k].pc, lohits[k].addr, (unsigned)lohits[k].n);
                printf("\n");
            }
        }
        if (!used) break;
        {   /* capture the transfer destination (0x021F, what the FIQ plays) */
            uint16_t a;
            for (a = 0x023F; a <= 0x023F + 159 && pcm_n < (uint32_t)(sizeof pcm / sizeof pcm[0]); a++)
                pcm[pcm_n++] = (int16_t)ram[a];
            for (a = 0x0537; a <= 0x0537 + 159 && pcm541_n < (uint32_t)(sizeof pcm541 / sizeof pcm541[0]); a++)
                pcm541[pcm541_n++] = (int16_t)ram[a];
        }
    }
    trace_regions = 0;
    snap_on = 0;
    {
        uint32_t k;
        printf("--- raw bit-stream fields snapshotted at PC=8339 (%u samples) ---\n", (unsigned)snap_n);
        for (k = 0; k < snap_n; k++)
            printf("   call %u: 0537=%04X 0538=%04X 0539=%04X 0505=%04X"
                   "  0504=%04X 04E4=%04X 04C0=%04X 04E3=%04X\n",
                   (unsigned)k, snap[k*8], snap[k*8+1], snap[k*8+2], snap[k*8+3],
                   snap[k*8+4], snap[k*8+5], snap[k*8+6], snap[k*8+7]);
    }

    {   /* correlation against the official S200.exe decode, over small lags */
        static int16_t ref[1 << 20];
        uint32_t rn = 0;
        FILE *rf = fopen("../out/s200test_ref.pcm", "rb");
        if (rf) { rn = (uint32_t)fread(ref, 2, sizeof ref / 2, rf); fclose(rf); }
        printf("ref samples: %u ; emu 0537 samples: %u ; emu 0541 samples: %u\n",
               (unsigned)rn, (unsigned)pcm_n, (unsigned)pcm541_n);
        if (rn) {
            int16_t *cands[2] = { pcm, pcm541 };
            const char *names[2] = { "021F (played PCM)", "0537 (kernel raw)" };
            int ci;
            for (ci = 0; ci < 2; ci++) {
                int16_t *s = cands[ci];
                uint32_t sn = ci == 0 ? pcm_n : pcm541_n;
                double best = -2; int bestlag = 0;
                int lag;
                for (lag = -40; lag <= 40; lag++) {
                    uint32_t i, n2 = 0;
                    double sa = 0, sb = 0, sab = 0;
                    double na, nb;
                    for (i = 0; i < 8000 && i < sn; i++) {
                        int32_t a = s[i];
                        int32_t b = (int32_t)(i + lag);
                        if (b < 0 || b >= (int32_t)rn) continue;
                        a = (int16_t)a; b = (int16_t)ref[b];
                        sa += (double)a * a; sb += (double)b * b; sab += (double)a * b;
                        n2++;
                    }
                    na = sa; nb = sb;
                    if (na > 0 && nb > 0) {
                        double c = sab / (sqrt(na) * sqrt(nb));
                        if (c > best) { best = c; bestlag = lag; }
                    }
                    (void)n2;
                }
                printf("  %s : best corr %.4f at lag %d\n", names[ci], best, bestlag);
            }
        }
        {   /* write the two candidate streams as raw PCM for offline listening */
            FILE *o = fopen("../out/s200_emu_021F.pcm", "wb");
            if (o) { fwrite(pcm, 2, pcm_n, o); fclose(o); }
            o = fopen("../out/s200_emu_0537.pcm", "wb");
            if (o) { fwrite(pcm541, 2, pcm541_n, o); fclose(o); }
        }
    }

    {
        uint16_t a; uint32_t nz = 0; int minv = 32767, maxv = -32768;
        for (a = 0x019F; a <= 0x023E; a++) { if (ram[a]) nz++; if ((int16_t)ram[a] < minv) minv = (int16_t)ram[a]; if ((int16_t)ram[a] > maxv) maxv = (int16_t)ram[a]; }
        printf("buf 019F..023E: nonzero=%u min=%d max=%d\n", (unsigned)nz, minv, maxv);
        nz = 0; minv = 32767; maxv = -32768;
        for (a = 0x0541; a <= 0x05E0; a++) { if (ram[a]) nz++; if ((int16_t)ram[a] < minv) minv = (int16_t)ram[a]; if ((int16_t)ram[a] > maxv) maxv = (int16_t)ram[a]; }
        printf("buf 0541..05E0: nonzero=%u min=%d max=%d\n", (unsigned)nz, minv, maxv);
    }
    dump("019F", 0x019F, 0x019F + 31);
    dump("0541", 0x0541, 0x0541 + 31);

    {   /* copy 160 samples from 0x0541 (kernel output) to pcm */
        uint16_t a;
        for (a = 0x0541; a <= 0x05E0 && pcm541_n < (uint32_t)(sizeof pcm541 / sizeof pcm541[0]); a++)
            pcm541[pcm541_n++] = (int16_t)ram[a];
        printf("dumped %u samples from 0541\n", (unsigned)pcm541_n);
    }
    (void)pcm;
    return 0;
}
