/* wd_probe.c - what does the 061 firmware actually do after each command of
 * the NC3000 boot / self-test sequence?
 *
 * dsp_selftest.c already replays the bytes; this one also looks *inside* the
 * chip: per command it reports the reply, how often the firmware petted the
 * watchdog (P_Watchdog_Clear $7012), where the PC ended up and which 256-byte
 * code pages it ran through.  That is what tells a "spinning in a state we
 * forgot to model" apart from "handler returned normally".
 *
 *   gcc -O2 -DREF_FW -I emu -I host -o out\wd_probe.exe \
 *       host\nc3000_dsp.c host\wd_probe.c emu\spce061a.c emu\unsp.c \
 *       emu\firmware_061.c
 *
 * usage: wd_probe.exe [phase ...]      (default: BB0A AA00 AA01 idle BB0A CC0F)
 *   phase: BB0A AA00 AA01 CC0F CC01 BB0B BB00 idle
 */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

extern const uint16_t firmware_061[];

#define FW_BASE 0x8200u
#define HS_LOOP 0x823Eu

static uint16_t img[32768];
static spce_t m;
static nc3000_link_t link;

/* per-phase counters */
static unsigned wd_clears;                  /* writes to $7012 */
static unsigned page_hits[256];             /* code page histogram */
static uint16_t prev_pc;
static unsigned tight_loop;                 /* extra hits on prev_pc pairs */

/* sleep detection: the firmware writes P_SystemClock ($7013) with b2..b0 = 111 */
static int slept;
static uint16_t sleep_val;
static uint16_t sleep_pc;
static uint16_t cur_pc;

static void io_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    if (addr == 0x7013u && (value & 0x0007u) == 0x0007u) {
        slept = 1;
        sleep_val = value;
        sleep_pc = cur_pc;
    }
}

/* first PCs executed after the command bytes went in (path into the handler) */
#define FIRST_MAX 160
static uint16_t first_pcs[FIRST_MAX];
static unsigned first_n;
static int first_on;

static void wr_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx; (void)value;
    if (addr == 0x7012u)
        wd_clears++;
}

static void pc_cb(void *ctx, uint16_t pc, uint16_t op)
{
    (void)ctx; (void)op;
    cur_pc = pc;
    page_hits[pc >> 8]++;
    if (first_on && first_n < FIRST_MAX)
        first_pcs[first_n++] = pc;
    if (pc == prev_pc)
        tight_loop++;
    prev_pc = pc;
}

static void phase_begin(void)
{
    memset(page_hits, 0, sizeof page_hits);
    wd_clears = 0;
    tight_loop = 0;
    first_n = 0;
    prev_pc = 0xFFFF;
}

static void phase_report(const char *tag, const uint8_t *rx, unsigned n)
{
    unsigned i, shown = 0;
    printf("%-6s 回包=%-18s 喂狗=%-5u 页数=%u",
           tag, n ? "" : "(无)", wd_clears, 0);
    /* count distinct pages */
    {
        unsigned pages = 0;
        for (i = 0; i < 256; i++) if (page_hits[i]) pages++;
        printf("\r%-6s 回包=", tag);
        for (i = 0; i < n; i++) printf(" %02X", rx[i]);
        if (!n) printf("(无)");
        printf("  喂狗=%-5u 页数=%-3u 热点=", wd_clears, pages);
        for (i = 0; i < 256 && shown < 6; i++) {
            if (page_hits[i] >= 32) {
                printf("%02X:%u ", i, page_hits[i]);
                shown++;
            }
        }
        printf(" 末PC=%04X\n", prev_pc);
    }
}

static int do_phase(const char *tag, const uint8_t *bytes, int n, unsigned steps)
{
    uint8_t rx[32];
    unsigned got = 0;
    int k;
    n3_flush_rx(&link);
    phase_begin();
    first_on = 1;
    for (k = 0; k < n; k++)
        n3_send(&link, bytes[k]);
    first_on = 0;
    for (k = 0; k < 64 && got < sizeof rx; k++) {
        n3_run_steps(&link, steps / 64 + 1);
        while (link.rx_head != link.rx_tail && got < sizeof rx)
            rx[got++] = link.rx[link.rx_tail++ % N3_RXQ];
        if (got && k > 8) break;
    }
    phase_report(tag, rx, got);
    if (getenv("WD_TRACE")) {
        unsigned j;
        printf("       首个 PC 序列(%u):", first_n);
        for (j = 0; j < first_n; j++)
            printf(" %04X", first_pcs[j]);
        printf("\n");
    }
    return 0;
}

int main(int argc, char **argv)
{
    static const char *def[] = { "BB0A", "AA00", "AA01", "idle", "BB0A", "CC0F" };
    const char **cmds = (const char **)def;
    int ncmds = 6, i;
    unsigned long idle_steps = 20000000ul;

    if (argc > 1) {
        cmds = (const char **)(argv + 1);
        ncmds = argc - 1;
    }

    memcpy(img, firmware_061, sizeof img);
    spce_init(&m, img, FW_BASE, 0x10000u);
    for (i = 0; i < 11; i++)
        m.cpu.vec_area[i] = m.cpu.rom[0xFC00 + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.cpu.ld_sets_flags = 1;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = 0xCB9Fu;
    m.cpu.wr_trace = wr_cb;
    m.cpu.wr_trace_ctx = NULL;
    m.cpu.trace = pc_cb;
    m.cpu.trace_ctx = NULL;
    m.io_trace = io_cb;
    m.io_trace_ctx = NULL;
    n3_init(&link, &m, 40);
    link.no_hold = 1;
    link.audio_off = 1;

    for (i = 0; i < 4000000 && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m);
        unsp_step(&m.cpu);
        spce_tick(&m, 1);
    }
    printf("boot -> 0x823E: %s\n", m.cpu.r[7] == HS_LOOP ? "OK" : "FAIL");

    for (i = 0; i < ncmds; i++) {
        const char *c = cmds[i];
        if (!strcmp(c, "idle")) {
            char tag[32];
            sprintf(tag, "idle%lu", idle_steps / 1000000);
            n3_flush_rx(&link);
            phase_begin();
            n3_run_steps(&link, (uint32_t)idle_steps);
            phase_report(tag, NULL, 0);
        } else if (!strcmp(c, "AA01s") || !strcmp(c, "hold")) {
            /* send AA 01 and stop the moment the firmware enters sleep mode,
             * i.e. exactly where a real chip would freeze (PC stops on the
             * instruction after the P_SystemClock write). */
            uint8_t b[2] = { 0xAA, 0x01 };
            int k;
            n3_flush_rx(&link);
            phase_begin();
            first_on = 1;
            for (k = 0; k < 2; k++) n3_send(&link, b[k]);
            for (k = 0; k < 8; k++) n3_run_steps(&link, 64);
            first_on = 0;
            slept = 0;
            for (k = 0; k < 20000 && !slept; k++)
                n3_run_steps(&link, 64);
            printf("%-6s 进 sleep: %s (P_SystemClock=%04X, PC=%04X)\n",
                   c, slept ? "是" : "否", sleep_val, sleep_pc);
            if (getenv("WD_TRACE")) {
                unsigned j;
                printf("       首个 PC 序列(%u):", first_n);
                for (j = 0; j < first_n; j++) printf(" %04X", first_pcs[j]);
                printf("\n");
            }
        } else if (!strcmp(c, "drain")) {
            /* keep running and print anything else the chip decides to send */
            uint8_t rx[32];
            unsigned got = 0;
            int k;
            n3_flush_rx(&link);
            phase_begin();
            for (k = 0; k < 200; k++) {
                n3_run_steps(&link, 20000);
                while (link.rx_head != link.rx_tail && got < sizeof rx)
                    rx[got++] = link.rx[link.rx_tail++ % N3_RXQ];
            }
            phase_report("drain", rx, got);
        } else {
            uint8_t b[2];
            unsigned v = (unsigned)strtoul(c, NULL, 16);
            b[0] = (uint8_t)(v >> 8);
            b[1] = (uint8_t)(v & 0xFF);
            do_phase(c, b, 2, 400000);
        }
    }
    return 0;
}
