/* word_diag.c - why does the word (0x99 0x21) path stay silent?
 * Sends the NC3000's record stream and then watches the firmware's own state:
 *   [0x04CE] decoder index     4 = word
 *   [0x0713] chunk counter     set to 0x14 by the init (0x9EA3)
 *   [0x04C0] input pointer / [0x04C7] samples per chunk / [0x04C5-6] ring pos
 *   whether the decoder 0xD225 and the TimerA FIQ (0xC8xx) are ever executed
 * usage: word_diag <records.bin> [mode]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

extern const uint16_t firmware_061[];

#define FW_BASE 0x8200u
#define FW_END 0x10000u
#define RESET_ENTRY 0xCB9Fu
#define VECTOR_TABLE 0xFC00u
#define HS_LOOP 0x823Eu

static spce_t m;
static nc3000_link_t link;
static uint32_t pcm_n, hit_d225, hit_9ea3, hit_fiq, hit_ab0e;
static int16_t pcm[1 << 22];

/* exact entry counters: which of the key functions actually execute */
static const uint16_t watch_pc[] = {
    0xC109,   /* TimerA FIQ -> decode service            */
    0xC41E,   /* "stop/idle": clears 0000/04CE, starts timer */
    0xC438,   /* stream start routine (calls 0xD319/0xD305)  */
    0xC47D,   /* bit7 path: 0xD1BF + 0xC8C6                  */
    0xC489,   /* call 0xD1BF (word ring setup)               */
    0xC8C6,   /* decoder-init dispatcher                     */
    0xC8A9,   /* P_INT_CTRL write (audio FIQ enable)         */
    0xC8F8,   /* decode service (sets bit7 for index 4)      */
    0xD1BF,   /* word ring setup                             */
    0xD225,   /* word per-chunk decode                       */
    0x9EA3,   /* index-1/4 generic decoder init              */
    0xB5D6,   /* A1600 init (control)                        */
};
static uint32_t watch_hits[sizeof watch_pc / sizeof watch_pc[0]];

static void dac_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    if (addr == 0x7016u && pcm_n < (uint32_t)(sizeof pcm / sizeof pcm[0]))
        pcm[pcm_n++] = (int16_t)((int32_t)value - 0x8000);
}

static int wait_ram(nc3000_link_t *l, uint16_t addr, uint16_t want, uint32_t budget)
{
    uint32_t i;
    for (i = 0; i < budget; i += 1024) {
        if (l->m->cpu.ram[addr] == want) return 1;
        n3_run_steps(l, 1024);
    }
    return l->m->cpu.ram[addr] == want;
}
static void n3_idle2(nc3000_link_t *l)
{
    n3_stop_ack(l);
    wait_ram(l, 0x0000, 0x0000, 4000000u);
    n3_sleep(l);
    n3_run_steps(l, 200000);
}
static int n3_wake2(nc3000_link_t *l)
{
    n3_sleep(l); n3_run_steps(l, 100000); return n3_link(l);
}

static void step(uint32_t n)
{
    uint32_t i;
    for (i = 0; i < n; i++) {
        uint16_t pc = m.cpu.r[7];
        unsigned w;
        for (w = 0; w < sizeof watch_pc / sizeof watch_pc[0]; w++)
            if (pc == watch_pc[w]) watch_hits[w]++;
        if (pc >= 0xD225 && pc < 0xD400) hit_d225++;
        else if (pc >= 0x9EA3 && pc < 0x9F00) hit_9ea3++;
        else if (pc >= 0xC800 && pc < 0xC900) hit_fiq++;
        else if (pc >= 0xAB0E && pc < 0xAC00) hit_ab0e++;
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    link.steps += n;
}

static void watch_dump(void)
{
    unsigned w;
    printf("entry hits:");
    for (w = 0; w < sizeof watch_pc / sizeof watch_pc[0]; w++)
        printf(" %04X=%u", watch_pc[w], (unsigned)watch_hits[w]);
    printf("\n");
}

static void state(const char *tag)
{
    printf("%-14s pc=%04X 04CE=%04X 0713=%04X 04C0=%04X 04C7=%04X "
           "ring=%04X:%04X 0000=%04X pcm=%u | d225=%u 9ea3=%u fiq=%u ab0e=%u\n",
           tag, m.cpu.r[7], m.cpu.ram[0x04CE], m.cpu.ram[0x0713], m.cpu.ram[0x04C0],
           m.cpu.ram[0x04C7], m.cpu.ram[0x04C5], m.cpu.ram[0x04C6],
           m.cpu.ram[0x0000], (unsigned)pcm_n,
           (unsigned)hit_d225, (unsigned)hit_9ea3, (unsigned)hit_fiq, (unsigned)hit_ab0e);
}

int main(int argc, char **argv)
{
    static uint8_t rec[1 << 20];
    const char *in = argc > 1 ? argv[1] : "build/w_v0.bin";
    FILE *f;
    uint32_t len, i;
    int count, r, k;

    f = fopen(in, "rb");
    if (!f) { printf("cannot open %s\n", in); return 1; }
    len = (uint32_t)fread(rec, 1, sizeof rec, f);
    fclose(f);
    count = rec[0] | (rec[1] << 8);
    printf("records=%d\n", count);

    spce_init(&m, firmware_061, FW_BASE, FW_END);
    for (i = 0; i < 11; i++) m.cpu.vec_area[i] = firmware_061[VECTOR_TABLE + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.io_trace = dac_cb;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = RESET_ENTRY;
    n3_init(&link, &m, 40);

    for (i = 0; i < 4000000u && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    printf("boot %s\n", m.cpu.r[7] == HS_LOOP ? "OK" : "FAIL");
    printf("link %d\n", n3_link(&link));
    n3_volume(&link, 8); n3_speed(&link, 3); n3_run_steps(&link, 4000);
    n3_idle2(&link); n3_wake2(&link);
    n3_start(&link, 0x21);
    printf("start 0x21 -> %s\n", wait_ram(&link, 0x04CE, 4, 8000000u) ? "ok" : "fail");
    state("after start");
    n3_tts_header(&link, (uint8_t)count);
    for (r = 0; r < count; r++) {
        const uint8_t *p = rec + 2 + r * 3;
        for (k = 0; k < 400 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        if (!n3_tts_record(&link, p[0], p[1], p[2])) { printf("rec %d rejected\n", r); break; }
        n3_run_steps(&link, 128);
    }
    state("after records");
    if (argc > 2) {                       /* optional: stream a payload file */
        static uint8_t strm[1 << 20];
        FILE *s = fopen(argv[2], "rb");
        uint32_t slen = s ? (uint32_t)fread(strm, 1, sizeof strm, s) : 0, pos;
        if (s) fclose(s);
        printf("stream %s: %u bytes\n", argv[2], slen);
        for (pos = 2; pos < slen; ) {
            uint32_t k2;
            if (slen - pos < 15) {
                for (k2 = 0; k2 < 400 && n3_busy(&link); k2++) n3_run_steps(&link, 64);
                n3_stream1(&link, (uint16_t)(slen - pos), strm + pos);
                pos = slen;
                break;
            }
            for (k2 = 0; k2 < 400 && n3_busy(&link); k2++) n3_run_steps(&link, 64);
            n3_stream2(&link, strm + pos);
            pos += 15;
            n3_run_steps(&link, 64);
        }
        n3_end(&link);
        state("after stream");
    }
    for (k = 0; k < 12; k++) { step(1000000); state("run"); }
    watch_dump();
    return 0;
}
