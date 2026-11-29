/* nc3000_version.c - NC3000 的 "9.SPCE061检测"（DSP 版本测试）与
 * "4.Upgrade 061"（DSP 升级）用到的两条命令，跑在真实 061 固件上。
 *
 *   版本测试（菜单 bank0 0x12A9 "9.SPCE061检测"）:
 *     host -> 061   0xBB 0x0A        链路握手   (bank0 BIOS $F9E9)
 *     host -> 061   0xBB 0x0B        DATA_CHK    (bank0x10, file 0x85CA7)
 *     061 -> host   0xBB 0xFB/0xFC   正常/校验错
 *     061 -> host   [0x8200] [0x8201] [0x8204]  三个 16 位字 = ID/版本
 *
 * 用法（同一份源码编两份，用 -D 选择固件）：
 *   tcc -O2 -I emu -o build\ver_ref.exe  -DREF_FW  host\nc3000_dsp.c host\nc3000_version.c emu\spce061a.c emu\unsp.c emu\firmware_061.c
 *   tcc -O2 -I emu -o build\ver_nand.exe           host\nc3000_dsp.c host\nc3000_version.c emu\spce061a.c emu\unsp.c host\firmware_061_nand.c
 */
#include <stdio.h>
#include <string.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

#ifdef REF_FW
extern const uint16_t firmware_061[];
#define FW_NAME "061.dat (上一线程用的那份)"
#else
extern const uint16_t firmware_061_nand[];
#define FW_NAME "升级061.bin (从 NC3000 NAND sysdir 取出)"
#endif

#define FW_BASE 0x8200u
#define HS_LOOP 0x823Eu

static spce_t m;
static nc3000_link_t link;

int main(void)
{
    int i, k;
    uint8_t reply[8];
    int n = 0;

#ifdef REF_FW
    spce_init(&m, firmware_061, FW_BASE, 0x10000u);
    for (i = 0; i < 11; i++) m.cpu.vec_area[i] = firmware_061[0xFC00 + i - FW_BASE];
#else
    spce_init(&m, firmware_061_nand, FW_BASE, 0x10000u);
    for (i = 0; i < 11; i++) m.cpu.vec_area[i] = firmware_061_nand[0xFC00 + i - FW_BASE];
#endif
    m.cpu.vec_loaded = 1;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = 0xCB9Fu;
    n3_init(&link, &m, 40);

    /* 启动到等待握手的位置（真实的 0x823E 循环） */
    for (i = 0; i < 4000000 && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    printf("固件: %s\n", FW_NAME);
    printf("  启动到 0x823E: %s（%u 条指令）\n",
           m.cpu.r[7] == HS_LOOP ? "OK" : "FAIL", (unsigned)link.steps);

    /* 链路握手 0xBB 0x0A -> 0xBB 0xFA */
    printf("  链路握手 0xBB0A -> %s\n", n3_link(&link) ? "0xBBFA OK" : "FAIL");

    /* 版本查询 0xBB 0x0B（菜单 “9.SPCE061检测”） */
    n3_flush_rx(&link);
    n3_ready(&link);
    n3_send(&link, 0xBB);
    n3_send(&link, 0x0B);
    for (k = 0; k < 32 && n < 6; k++) {
        uint8_t b;
        n3_run_steps(&link, 2048);
        while (link.rx_head != link.rx_tail && n < 8)
            reply[n++] = link.rx[link.rx_tail++ % N3_RXQ];
    }
    printf("  0xBB0B 版本查询应答: ");
    if (n == 0) printf("(无应答)\n");
    for (k = 0; k < n; k++) printf("%02X ", reply[k]);
    printf("\n");
    if (n >= 2)
        printf("    结果标志 = %s\n", reply[0] == 0xBB && reply[1] == 0xFB ? "0xBBFB 正常" :
               reply[0] == 0xBB && reply[1] == 0xFC ? "0xBBFC 校验错" : "未知");
    if (n >= 4) {
        unsigned v0 = (unsigned)reply[2] | ((unsigned)reply[3] << 8);
        printf("    ID word0 = 0x%04X\n", v0);
        if (v0 > 0) {
            printf("    ID 文本   = \"%c%c%c%c\" (低字节在前)\n",
                   reply[2] >= 0x20 && reply[2] < 0x7F ? reply[2] : '.',
                   reply[3] >= 0x20 && reply[3] < 0x7F ? reply[3] : '.',
                   n >= 6 && reply[4] >= 0x20 && reply[4] < 0x7F ? reply[4] : '.',
                   n >= 6 && reply[5] >= 0x20 && reply[5] < 0x7F ? reply[5] : '.');
        }
    }
    if (n >= 8) {
        unsigned v1 = (unsigned)reply[4] | ((unsigned)reply[5] << 8);
        unsigned v2 = (unsigned)reply[6] | ((unsigned)reply[7] << 8);
        printf("    另外两个字 = 0x%04X 0x%04X\n", v1, v2);
    }

    /* 固件自身保存的 ID 区 = 映像字 0x8200..0x8204（数组开头 5 个字） */
    {
#ifdef REF_FW
        const uint16_t *fw = firmware_061;
#else
        const uint16_t *fw = firmware_061_nand;
#endif
        printf("  固件内 ID: 0x8200=%04X 0x8201=%04X 0x8202=%04X 0x8203=%04X 0x8204=%04X"
               "  (两两%s)\n",
               fw[0], fw[1], fw[2], fw[3], fw[4],
               (fw[0] == fw[2] && fw[1] == fw[3]) ? "相同=校验通过" : "不同=校验会报错");
    }
    return 0;
}
