/* dsp_probe.c - trace what each 061 firmware does with the NC3000's
 * "SPCE061检测" version query (0xBB 0x0B, then 0xBB 0x00).
 *
 *   tcc -O2 -I emu -o build\probe_ref.exe  -DREF_FW  host\nc3000_dsp.c host\dsp_probe.c emu\spce061a.c emu\unsp.c emu\firmware_061.c
 *   tcc -O2 -I emu -o build\probe_nand.exe           host\nc3000_dsp.c host\dsp_probe.c emu\spce061a.c emu\unsp.c host\firmware_061_nand.c
 */
#include <stdio.h>
#include <string.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

#ifdef REF_FW
extern const uint16_t firmware_061[];
#define FW_NAME "061.dat (旧)"
static const uint16_t *fw = firmware_061;
static uint16_t fw_copy[32256];
#else
extern const uint16_t firmware_061_nand[];
#define FW_NAME "升级061.bin (NAND)"
static const uint16_t *fw = firmware_061_nand;
static uint16_t fw_copy[32256];
#endif

#define FW_BASE 0x8200u
#define HS_LOOP 0x823Eu

static spce_t m;
static nc3000_link_t link;

static unsigned rx_drain(uint8_t *out, unsigned cap, unsigned n)
{
    while (link.rx_head != link.rx_tail && n < cap)
        out[n++] = link.rx[link.rx_tail++ % N3_RXQ];
    return n;
}

int main(void)
{
    int i, k;
    uint8_t rx[64];
    unsigned n = 0;
    uint16_t pc_hist[16];

#ifdef PATCH_CKSUM
    /* Put the "expected" pair (0x8202/0x8203) into 0x8200/0x8201, i.e. what a
     * DSP that already flashed the file would have: the two copies match. */
    for (i = 0; i < 32256; i++) fw_copy[i] = fw[i];
    fw_copy[0] = fw_copy[2];
    fw_copy[1] = fw_copy[3];
    spce_init(&m, fw_copy, FW_BASE, 0x10000u);
    printf("[patched: 0x8200/0x8201 <- 0x8202/0x8203 = %04X %04X]\n", fw_copy[0], fw_copy[1]);
#elif defined(PATCH_BAD)
    /* Deliberately break the duplicated pair so the ERROR path runs. */
    for (i = 0; i < 32256; i++) fw_copy[i] = fw[i];
    fw_copy[0] = 0x1234;
    fw_copy[1] = 0x5678;
    spce_init(&m, fw_copy, FW_BASE, 0x10000u);
    printf("[patched: 0x8200/0x8201 <- 1234 5678 (bad)]\n");
#else
    spce_init(&m, fw, FW_BASE, 0x10000u);
#endif
    for (i = 0; i < 11; i++) m.cpu.vec_area[i] = m.cpu.rom[0xFC00 + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = 0xCB9Fu;
    n3_init(&link, &m, 40);

    for (i = 0; i < 4000000 && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    printf("固件 %s\n", FW_NAME);
    printf("  boot -> 0x823E: %s (%u steps)\n", m.cpu.r[7] == HS_LOOP ? "OK" : "FAIL",
           (unsigned)link.steps);
    printf("  link 0xBB0A: %s\n", n3_link(&link) ? "OK 0xBBFA" : "FAIL");

    n3_flush_rx(&link);
    n3_ready(&link);
    n3_send(&link, 0xBB);
    n3_send(&link, 0x0B);

    for (k = 0; k < 24; k++) {
        unsigned s;
        n3_run_steps(&link, 20000);
        s = n3_ready(&link);          /* keep the 061's handshake serviced */
        (void)s;
        n = rx_drain(rx, sizeof rx, n);
        pc_hist[k & 15] = m.cpu.r[7];
        printf("  +%6u  pc=%04X  rx=%u  0x8200=%04X 0x8204=%04X\n",
               (unsigned)((k + 1) * 20000), m.cpu.r[7], n,
               m.cpu.ram[0x8200], m.cpu.ram[0x8204]);
        if (n >= 6) break;
    }
    printf("  [BB0B] 收到 %u 字节:", n);
    for (k = 0; k < (int)n; k++) printf(" %02X", rx[k]);
    printf("\n");

    /* the NC3000 host then sends 0xBB 0x00 for the version word */
    if (n >= 2 && rx[0] == 0xBB) {
        unsigned m2 = 0;
        n3_ready(&link);
        n3_send(&link, 0xBB);
        n3_send(&link, 0x00);
        for (k = 0; k < 20 && m2 < 2; k++) {
            n3_run_steps(&link, 20000);
            n3_ready(&link);
            m2 = rx_drain(rx, sizeof rx, m2);
        }
        printf("  [BB00] 版本字: ");
        if (m2 == 0) printf("(无应答)\n");
        for (k = 0; k < (int)m2; k++) printf("%02X ", rx[k]);
        if (m2 >= 2) printf(" -> 0x%04X", (unsigned)rx[0] | ((unsigned)rx[1] << 8));
        printf("\n");
    }
    return 0;
}
