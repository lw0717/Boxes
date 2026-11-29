/* s200_kern.c - drive the firmware's S200 kernel directly (no UART link).
 *
 * Path discovered in 061.dat:
 *   0x8254  r1 = [0x04C0]  -> falls into 0x8256 (4-word stream header parse)
 *   0xC8C6  codec-init dispatcher   -> [0x04CE]==2  => call 0x826F
 *   0x82C6  codec-decode dispatcher -> [0x04CE]==2  => call 0x82C6(body 0x8339)
 *
 *   tcc -O2 -I emu -o build\s200_kern.exe host\s200_kern.c \
 *       emu\spce061a.c emu\unsp.c emu\firmware_061.c
 *   build\s200_kern.exe <file> <out.wav> [stream_off] [calls]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "spce061a.h"

extern const uint16_t firmware_061[];

#define FW_BASE   0x8200u
#define FW_END    0x10000u

#define WIN_BASE  0x1000u
#define WIN_WORDS 0x5800u            /* 0x1000..0x67FF (below I/O) */
#define SENT      0x1000u            /* sentinel / "return address" */
#define STRM      (WIN_BASE + 0x20u) /* stream lands here */

static spce_t m;
static uint16_t win[WIN_WORDS];

static uint16_t *ram = NULL;   /* shortcut: m.cpu.ram */

static int16_t pcm[1 << 21];
static uint32_t pcm_n;

static void dac_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx; (void)addr; (void)value;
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

/* pull more of the file into the window when the read pointer nears the end */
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

int main(int argc, char **argv)
{
    static uint8_t buf[1 << 22];
    const char *in = argc > 1 ? argv[1] : "../out/vnt_s1_from4.bin";
    const char *wav = argc > 2 ? argv[2] : "build/s200_kern.wav";
    uint32_t off = argc > 3 ? (uint32_t)strtoul(argv[3], 0, 0) : 0;
    uint32_t want = argc > 4 ? (uint32_t)strtoul(argv[4], 0, 0) : 4000;
    uint32_t n, i, k, calls;
    FILE *f;
    uint16_t before[0x800];
    uint32_t header0, header1;

    f = fopen(in, "rb");
    if (!f) { printf("cannot open %s\n", in); return 1; }
    n = (uint32_t)fread(buf, 1, sizeof buf, f);
    fclose(f);
    if (off > n) off = 0;
    file = buf + off; file_bytes = (n - off) & ~1u; file_pos = 0;
    printf("file %s: %u bytes, using %u bytes from offset %u\n",
           in, n, file_bytes, off);

    spce_init(&m, firmware_061, FW_BASE, FW_END);
    m.io_trace = dac_cb;
    m.cpu.win = win;
    m.cpu.win_base = WIN_BASE;
    m.cpu.win_end = (uint16_t)(WIN_BASE + WIN_WORDS);
    ram = m.cpu.ram;
    memset(win, 0, sizeof win);
    win[0] = SENT;
    window_pull();

    printf("stream words: ");
    for (i = 0; i < 8; i++) printf("%04x ", win[(STRM - WIN_BASE) + i]);
    printf("\n");

    /* replicate the firmware's own audio init (0xC41E..0xC434) so the kernel
     * sees the same RAM it would on the real chip */
    ram[0x0000] = 0x0000;
    ram[0x0001] = 0x8000;      /* volume */
    ram[0x0002] = 0x000C;      /* rate class word used by the config table */
    ram[0x0003] = 0x0002;
    ram[0x0004] = 0x0002;
    ram[0x0005] = 0x0002;
    ram[0x0000] |= 0x1000;
    ram[0x04CE] = 2;
    ram[0x04C0] = STRM;
    header0 = call_fn(0x8254, 20000);
    printf("0x8254 (header parse): %u insns; 04C3=%04X 04C4=%04X 04D2=%04X "
           "04E3=%04X 04C0=%04X\n", (unsigned)header0, ram[0x04C3], ram[0x04C4],
           ram[0x04D2], ram[0x04E3], ram[0x04C0]);

    header1 = call_fn(0xC8C6, 400000);
    printf("0xC8C6 (codec init):   %u insns; 04C5=%04X 04C6=%04X 04C7=%04X "
           "04CD=%04X 0504=%04X 0505=%04X\n", (unsigned)header1, ram[0x04C5],
           ram[0x04C6], ram[0x04C7], ram[0x04CD], ram[0x0504], ram[0x0505]);

    memcpy(before, ram, sizeof before);
    for (calls = 0; calls < want; calls++) {
        uint32_t used;
        uint16_t in0 = ram[0x04C0];
        m.cpu.r[1] = 2;
        used = call_fn(0x82C6, 2000000);
        if (!used) { printf("call %u: no progress (pc=%04X)\n",
                            (unsigned)calls, m.cpu.r[7]); break; }
        if (calls < 3) {
            uint32_t a, lo = 0x800, hi = 0;
            printf("call %u: %u insns, 04C0 %04X->%04X, changes in RAM: ",
                   (unsigned)calls, (unsigned)used, in0, ram[0x04C0]);
            for (a = 0x0200; a < 0x0700; a++)
                if (ram[a] != before[a]) { if (!lo || a < lo) lo = a; if (a > hi) hi = a; }
            printf(hi ? "%04X..%04X\n" : "none\n", lo, hi);
            for (a = lo; a <= hi && a < lo + 24; a++)
                printf("%04X:%04X ", a, ram[a]);
            if (hi) printf("\n");
            memcpy(before, ram, sizeof before);
        }
        {   /* the synthesised frame is written to RAM 0x0541 (see 0x8772) */
            uint32_t m2, flen = ram[0x04D4];
            if (flen == 0 || flen > 512) flen = 320;
            for (m2 = 0; m2 < flen && pcm_n < (uint32_t)(sizeof pcm / sizeof pcm[0]); m2++)
                pcm[pcm_n++] = (int16_t)ram[0x0541 + m2];
        }
        /* refill the window when the pointer approaches its end */
        if (ram[0x04C0] >= STRM + (WIN_WORDS - 0x20) - 64)
            printf("  (window near end: 04C0=%04X)\n", ram[0x04C0]);
        (void)k;
    }
    printf("decode calls done: %u\n", (unsigned)calls);
    printf("pcm_n=%u\n", (unsigned)pcm_n);
    write_wav(wav, 8000);
    {
        uint32_t a, b;
        printf("--- final RAM 0x0000..0x0300 (only nonzero rows) ---\n");
        for (a = 0x0000; a < 0x0800; a += 8) {
            int nz = 0;
            for (b = 0; b < 8; b++) if (ram[a + b]) nz = 1;
            if (!nz) continue;
            printf("%04X:", a);
            for (b = 0; b < 8; b++) printf(" %04X", ram[a + b]);
            printf("\n");
        }
    }
    (void)write_wav;
    return 0;
}
