/* word_probe.c - feed one TTS record (0x11 0x03 a b c) to the real 061
 * firmware and dump every parser / synthesizer cell, so the role of each
 * payload byte becomes visible.
 * usage: word_probe <a> <b> <c> [count]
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

static int wait_ram(nc3000_link_t *l, uint16_t addr, uint16_t want, uint32_t budget)
{
    uint32_t i;
    for (i = 0; i < budget; i += 1024) {
        if (l->m->cpu.ram[addr] == want) return 1;
        n3_run_steps(l, 1024);
    }
    return l->m->cpu.ram[addr] == want;
}

static void dump(const char *tag)
{
    static const uint16_t cells[] = {
        0x0000, 0x04C0, 0x04C3, 0x04C5, 0x04C6, 0x04C7, 0x04C8, 0x04CE,
        0x0713, 0x0714, 0x0715, 0x0716, 0x0717, 0x0718, 0x0719, 0x071A,
        0x0727, 0x0728, 0x0729, 0x072A, 0x075A, 0x075B, 0x0763, 0x0764, 0x037D,
    };
    unsigned i;
    printf("%-18s", tag);
    for (i = 0; i < sizeof cells / sizeof cells[0]; i++)
        printf(" %04X=%04X", cells[i], m.cpu.ram[cells[i]]);
    printf("  pc=%04X\n", m.cpu.r[7]);
}

int main(int argc, char **argv)
{
    uint8_t a = argc > 1 ? (uint8_t)strtol(argv[1], 0, 0) : 0x01;
    uint8_t b = argc > 2 ? (uint8_t)strtol(argv[2], 0, 0) : 0x00;
    uint8_t c = argc > 3 ? (uint8_t)strtol(argv[3], 0, 0) : 0x00;
    int count = argc > 4 ? atoi(argv[4]) : 1;
    uint32_t i;
    int k;

    spce_init(&m, firmware_061, FW_BASE, FW_END);
    for (i = 0; i < 11; i++) m.cpu.vec_area[i] = firmware_061[VECTOR_TABLE + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = RESET_ENTRY;
    n3_init(&link, &m, 40);
    for (i = 0; i < 4000000u && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    n3_link(&link);
    n3_volume(&link, 8); n3_speed(&link, 3); n3_run_steps(&link, 4000);
    n3_stop_ack(&link); wait_ram(&link, 0x0000, 0x0000, 4000000u);
    n3_sleep(&link); n3_run_steps(&link, 200000);
    n3_sleep(&link); n3_run_steps(&link, 100000); n3_link(&link);
    n3_start(&link, 0x21);
    printf("start 0x21 %s\n", wait_ram(&link, 0x04CE, 4, 8000000u) ? "ok" : "fail");
    dump("baseline");

    n3_tts_header(&link, (uint8_t)count);
    n3_run_steps(&link, 20000);
    dump("after 0x11 0x01 N");

    printf("sending record 0x11 0x03 %02X %02X %02X\n", a, b, c);
    n3_tts_record(&link, a, b, c);
    for (k = 0; k < 5; k++) {
        n3_run_steps(&link, 200000);
        dump("after record");
    }
    return 0;
}
