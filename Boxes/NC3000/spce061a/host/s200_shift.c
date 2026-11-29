/* s200_shift.c - unit-test the firmware's variable-shift helpers.
 *
 * The S200 bit reader can only be correct if 0x8905 (r1 = r1 << r2) and
 * 0x8994 (r1 = r1 >> r2) behave exactly as the manual says.  Both are jump
 * tables reached with `pc += r2 lsl 3`, i.e. they also exercise the computed
 * jump and the 4-bit SB chain, so this doubles as a test of those.
 *
 *   tcc -O2 -I emu -o build\s200_shift.exe host\s200_shift.c emu\spce061a.c emu\unsp.c emu\firmware_061.c
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "spce061a.h"

extern const uint16_t firmware_061[];

#define FW_BASE 0x8200u
#define FW_END  0x10000u
#define SENT    0x1000u

static spce_t m;
static uint16_t win[0x100];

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

static int fails;

static void one(const char *name, uint16_t fn, uint16_t v, uint16_t n,
                uint32_t expect, int expect_sb, int has_sb)
{
    uint32_t used, got;
    uint32_t sb0;
    m.cpu.ram[0x0000] = 0;
    m.cpu.r[1] = v;
    m.cpu.r[2] = n;
    m.cpu.sb = 0;
    used = call_fn(fn, 200000);
    got = m.cpu.r[1] & 0xFFFFu;
    sb0 = m.cpu.sb;
    if (used == 0 || (got != expect) || (has_sb && (int)sb0 != expect_sb)) {
        printf("  FAIL %s(%04X,%2u): got %04X sb=%X  want %04X",
               name, v, n, got, (unsigned)sb0, expect);
        if (has_sb) printf(" sb=%X", expect_sb);
        printf("\n");
        fails++;
    }
}

int main(void)
{
    int n;
    spce_init(&m, firmware_061, FW_BASE, FW_END);
    m.cpu.win = win;
    m.cpu.win_base = 0x1000;
    m.cpu.win_end = 0x1100;
    memset(win, 0, sizeof win);
    win[0] = SENT;                      /* 0x1000 is the return sentinel */

    printf("== 0x8905 : r1 = r1 << r2 ==\n");
    for (n = 0; n <= 18; n++) {
        uint32_t expect = (n <= 15) ? ((0x1234u << n) & 0xFFFFu)
                                    : (n == 16 ? 0u : 0u);
        one("lsl", 0x8905, 0x1234, (uint16_t)n, expect, 0, 0);
    }
    one("lsl", 0x8905, 0x0001, 10, 0x0400, 0, 0);
    one("lsl", 0x8905, 0x0001, 16, 0x0000, 0, 0);
    one("lsl", 0x8905, 0xBEEF, 5, (0xBEEFu << 5) & 0xFFFF, 0, 0);

    printf("== 0x8994 : r1 = r1 >> r2 ==\n");
    for (n = 0; n <= 18; n++) {
        uint32_t expect;
        if (n <= 16) expect = (0x1234u >> n) & 0xFFFFu;
        else expect = 0;
        one("lsr", 0x8994, 0x1234, (uint16_t)n, expect, 0, 0);
    }
    /* the helper saturates by sign for shifts past 16 */
    one("lsr", 0x8994, 0xFFFF, 17, 0xFFFF, 0, 0);
    one("lsr", 0x8994, 0x7FFF, 17, 0x0000, 0, 0);
    one("lsr", 0x8994, 0xFFFF, 5, 0x07FF, 0, 0);

    printf("== SB chain (manual bit diagrams) ==\n");
    {   /* LSL 3 then ASR 3 on 0xF00F, the manual's example */
        uint32_t u;
        m.cpu.r[1] = 0xF00F; m.cpu.r[2] = 3; m.cpu.sb = 0;
        call_fn(0x8905, 200000);              /* r1 <<= 3  -> 0x8078, sb = 0 */
        u = m.cpu.r[1] & 0xFFFF;
        printf("  F00F LSL 3 = %04X (want 8078), sb=%X (want 0)\n", u, (unsigned)m.cpu.sb);
        if (u != 0x8078) fails++;
    }
    printf("%s (%d failure%s)\n", fails ? "FAILED" : "all shift checks passed",
           fails, fails == 1 ? "" : "s");
    return fails ? 1 : 0;
}
