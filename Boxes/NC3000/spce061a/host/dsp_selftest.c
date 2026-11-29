/* dsp_selftest.c - replay the NC3000 factory self-test's DSP sequence
 * ("9.SPCE061检测", bank0 $92FA -> INT $1004 -> bank16 $7335) straight at the
 * 061 firmware, with no 6502 in the loop.
 *
 *   gcc -O2 -I emu -I host -o out\dsp_selftest_nand.exe \
 *       host\nc3000_dsp.c host\dsp_selftest.c emu\spce061a.c emu\unsp.c \
 *       host\firmware_061_nand.c
 *   gcc -O2 -DREF_FW ... (same, but emu\firmware_061.c)   -> 061.dat
 *
 * The sequence the BIOS runs (see docs\NC3000_DSP检测与升级.md §1.1):
 *   BB 0A  -> expect BB FA        link handshake
 *   CC 0F  -> expect CC FF        SRAM test start
 *   CC 01  -> (SRAM read)
 *   BB 0B  -> expect BB FB + 4 B  data check (Check_Sum)
 *   BB 00  -> 2 B                 version word
 */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

#ifdef REF_FW
extern const uint16_t firmware_061[];
#define FW_NAME "061.dat (version 283D)"
static const uint16_t *src = firmware_061;
#else
extern const uint16_t firmware_061_nand[];
#define FW_NAME "升级061.bin (version 284F)"
static const uint16_t *src = firmware_061_nand;
#endif

#define FW_BASE 0x8200u
#define HS_LOOP 0x823Eu
#define FW_WORDS 32256u

/* spce_init() writes the image back into the array it is handed, so keep a
 * writable copy (the firmware_*.c arrays are const .rodata -> segfault). */
static uint16_t img[32768];
static uint16_t fw_base = FW_BASE;

static spce_t m;
static nc3000_link_t link;

/* trace flash reads while a command is being handled: tells us which words the
 * firmware actually looks at (the two images have completely different code
 * layouts, so the 061.dat disassembly cannot be used for the NAND build). */
static int g_trace_on = 0;
static unsigned g_rd_min = 0xFFFF, g_rd_max = 0, g_rd_count = 0;

static void rd_cb(void *ctx, uint16_t addr, uint16_t val)
{
    (void)ctx; (void)val;
    if (!g_trace_on || addr < 0x8000)
        return;
    if (addr < g_rd_min) g_rd_min = addr;
    if (addr > g_rd_max) g_rd_max = addr;
    g_rd_count++;
}

static void dump_header(const char *tag)
{
    /* the flash lives in cpu.rom (RAM is only 0x0000-0x07FF), so read it the
     * way the CPU does: rom[addr - rom_base] */
    const uint16_t *r = m.cpu.rom + (0x8200u - m.cpu.rom_base);
    printf("  %s: [8200]=%04X [8201]=%04X [8202]=%04X [8203]=%04X [8204]=%04X %s\n",
           tag, r[0], r[1], r[2], r[3], r[4],
           (r[0] == r[2] && r[1] == r[3]) ? "=> 校验和对得上(BB FB)"
                                          : "=> 校验和对不上(BB FC)");
}

/* send two bytes, then let the chip run and collect whatever comes back */
static void cmd2(uint8_t a, uint8_t b, int rounds)
{
    uint8_t rx[32];
    unsigned n = 0;
    int k;

    n3_flush_rx(&link);
    n3_ready(&link);
    g_rd_min = 0xFFFF; g_rd_max = 0; g_rd_count = 0;
    g_trace_on = 1;
    n3_send(&link, a);
    n3_send(&link, b);

    for (k = 0; k < rounds; k++) {
        n3_run_steps(&link, 20000);
        n3_ready(&link);
        while (link.rx_head != link.rx_tail && n < sizeof rx)
            rx[n++] = link.rx[link.rx_tail++ % N3_RXQ];
        if (n >= 6) {                 /* enough for the 6-byte replies */
            n3_run_steps(&link, 20000);
            n3_ready(&link);
            while (link.rx_head != link.rx_tail && n < sizeof rx)
                rx[n++] = link.rx[link.rx_tail++ % N3_RXQ];
            break;
        }
    }
    g_trace_on = 0;

    printf("  发送 %02X %02X -> 收到 %u 字节:", a, b, n);
    for (k = 0; k < (int)n; k++)
        printf(" %02X", rx[k]);
    printf("   [flash 读: %u 次, 范围 %04X..%04X]\n", g_rd_count, g_rd_min, g_rd_max);
}

int main(int argc, char **argv)
{
    int i, mode = argc > 1 ? atoi(argv[1]) : 0;

    memcpy(img, src, sizeof img);
#ifdef PATCH_CKSUM
    img[0x8200 - FW_BASE] = img[0x8202 - FW_BASE];
    img[0x8201 - FW_BASE] = img[0x8203 - FW_BASE];
#endif
#ifndef REF_FW
    if (mode == 2) {
        /*
         * 真机做过 DSP 升级的样子：0x8000-0x81FF 的引导扇区是出厂就有的、
         * 升级不会重写（升级只写 0x8200-0xFBFF），0x8200 以上换成 NAND 里的
         * 升级061.bin。061.dat 正好是从 0x8000 起的全片 dump。
         *
         * 284F 那版固件在 BB 0B 里是**算校验和**（从 0x8000 开始扫），
         * 所以引导扇区缺失的话算出来必然和 [0x8202]/[0x8203] 不符。
         */
        FILE *f = fopen("spce061a\\rom\\061.dat", "rb");
        if (!f) { printf("打不开 spce061a\\rom\\061.dat\n"); return 1; }
        {
            uint8_t buf[65536];
            unsigned n = (unsigned)fread(buf, 1, sizeof buf, f);
            fclose(f);
            if (n < sizeof buf) { printf("061.dat 只有 %u 字节\n", n); return 1; }
            for (i = 0; i < 32768; i++)
                img[i] = (uint16_t)(buf[2 * i] | (buf[2 * i + 1] << 8));
        }
        /* 覆盖 0x8200-0xFFFF（含 284F 自己的向量表）为 NAND 映像，
         * 只保留 061.dat 的 0x8000-0x81FF 引导扇区 */
        for (i = 0; i < 32256; i++)
            img[0x200 + i] = firmware_061_nand[i];
        fw_base = 0x8000;
        printf("[mode2] 基底=061.dat 全片(0x8000 起)，0x8200-0xFBFF 换成升级061.bin\n");
    }
#endif
    spce_init(&m, img, fw_base, 0x10000u);
    for (i = 0; i < 11; i++)
        m.cpu.vec_area[i] = m.cpu.rom[0xFC00 + i - fw_base];
    m.cpu.vec_loaded = 1;
    m.cpu.ld_sets_flags = 1;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = 0xCB9Fu;
    m.cpu.rd_trace = rd_cb;
    m.cpu.rd_trace_ctx = NULL;
    n3_init(&link, &m, 40);

    for (i = 0; i < 4000000 && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m);
        unsp_step(&m.cpu);
        spce_tick(&m, 1);
    }

    printf("固件: %s\n", FW_NAME);
    printf("  boot -> 0x823E: %s (%u steps)\n",
           m.cpu.r[7] == HS_LOOP ? "OK" : "FAIL", (unsigned)link.steps);
    dump_header("boot 后");
    printf("  链路握手 BB 0A -> BB FA: %s\n",
           n3_link(&link) ? "OK" : "FAIL");

    if (mode == 3) {
        /*
         * 复现"真机自测菜单那条路"：主控在开机时会对 061 做
         *   BB 0A 握手 → AA 00（停止+应答）→ AA 01（休眠）
         * 自测开始时再 BB 0A 唤醒，然后才发 CC 0F。
         * 实测这条路里 CC 0F 的回答和"直接发"不一样——所以单独做一档。
         */
        {
        int which = argc > 2 ? atoi(argv[2]) : 0;   /* 0=AA00+AA01 1=只AA00 2=只AA01 3=都不发 */
        printf("-- mode3/%d: %s → CC 0F\n", which,
               which == 1 ? "只发 AA 00(停止)" : which == 2 ? "只发 AA 01(休眠)"
               : which == 3 ? "都不发（只等待）" : "AA 00 + AA 01");
        printf("     [0000]=%04X [0001]=%04X [0791]=%04X\n",
               m.cpu.ram[0x0000], m.cpu.ram[0x0001], m.cpu.ram[0x0791]);
        if (which == 0 || which == 1)
            printf("     AA 00(停止+应答): %s\n", n3_stop_ack(&link) ? "OK" : "FAIL");
        printf("     [0000]=%04X [0001]=%04X [0791]=%04X\n",
               m.cpu.ram[0x0000], m.cpu.ram[0x0001], m.cpu.ram[0x0791]);
        if (which == 0 || which == 2)
            printf("     AA 01(休眠)     : %s\n", n3_sleep(&link) ? "OK" : "FAIL");
        /* 真机在这一步之后过了好几秒才来自检，这里也跑够时间 */
        n3_run_steps(&link, 20000000);
        printf("     [0000]=%04X [0001]=%04X [0791]=%04X\n",
               m.cpu.ram[0x0000], m.cpu.ram[0x0001], m.cpu.ram[0x0791]);
        printf("     重新握手        : %s\n", n3_link(&link) ? "OK" : "FAIL");
        printf("     [0000]=%04X [0001]=%04X [0791]=%04X\n",
               m.cpu.ram[0x0000], m.cpu.ram[0x0001], m.cpu.ram[0x0791]);
        cmd2(0xCC, 0x0F, 8);
        }
        return 0;
    }

    if (mode == 4) {
        /*
         * 空闲多久会让 CC 0F 的回答从 CC FF 变成 CC 0F？
         * 顺便把空闲前后的 061 内部 RAM(0x0000-0x07FF) 全量 diff 出来。
         */
        uint16_t before[0x800];
        unsigned long idle = argc > 2 ? strtoul(argv[2], NULL, 0) : 20000000ul;
        int k;
        memcpy(before, m.cpu.ram, sizeof before);
        printf("-- mode4: 空闲 %lu 条指令 → CC 0F\n", idle);
        n3_run_steps(&link, (uint32_t)idle);
        printf("     RAM 变化: ");
        k = 0;
        for (i = 0; i < 0x800; i++) {
            if (before[i] != m.cpu.ram[i]) {
                printf("[%04X]%04X->%04X ", i, before[i], m.cpu.ram[i]);
                if (++k >= 24) { printf("..."); break; }
            }
        }
        if (!k) printf("(无)");
        printf("\n");
        printf("     重新握手: %s\n", n3_link(&link) ? "OK" : "FAIL");
        cmd2(0xCC, 0x0F, 8);
        cmd2(0xCC, 0x01, 8);
        cmd2(0xBB, 0x0B, 12);
        cmd2(0xBB, 0x00, 8);
        return 0;
    }

    if (mode == 1) {
        printf("-- 完整自测顺序（SRAM 测试 -> 数据校验）\n");
        cmd2(0xCC, 0x0F, 8);      /* SRAM test  - BIOS expects CC FF */
        cmd2(0xCC, 0x01, 8);      /* SRAM read  - BIOS expects CC F1 */
    } else {
        printf("-- 直接查询（跳过 SRAM 测试）\n");
    }
    dump_header("查询前");
    cmd2(0xBB, 0x0B, 12);     /* data check   - BIOS expects BB FB + 4B */
    cmd2(0xBB, 0x00, 8);      /* version word - BIOS expects 2B */
    return 0;
}
