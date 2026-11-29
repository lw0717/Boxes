/* main_stm32.c - SPCE061A (061.dat) firmware emulator for STM32F411, Cube HAL.
 *
 * Two UARTs, on purpose:
 *
 *   USART1  = 调试口：本程序自己的日志 + 命令台
 *   USART2  = 与"061"相连的串口：固件的 P_UART_Data 输出走这里，
 *             上位机发来的字节直接进模拟的接收 FIFO
 *             波特率跟随固件写的 P_UART_BaudScalarLow/High (0x7024/0x7025)
 *
 * Audio goes out through I2S2 (DMA, circular).  The audio clock - not the
 * emulated clock - drives the firmware's TimerA, so the sample rate is exact
 * even though the interpreter is far slower than a real 49 MHz u'nSP.  The
 * number of audio ticks per output sample follows the firmware's own TimerA
 * reload value (spce_dac_sample_rate()), so a 16 kHz firmware is not played at
 * half speed just because the I2S runs at 8 kHz.
 *
 * 开机流程（全部在 work/fw_smoke.c 里用真实外设模型验证过）：
 *
 *   0x823E..0x8245  固件自旋等 UART 环形缓冲里出现 16 位字 0x0ABB
 *                   （字节序 0xBB 先、0x0A 后；这是 DATA_LINK_CMD）
 *   → 固件回 0xBB 0xFA（LINK_ACK_CMD）
 *   0x8222          固件再等一个字：0x0FCC(=DEBUG_CMD 反序) → 回 0xCCFF 并继续等；
 *                   其它任何字 → 进入主循环 0x8232
 *   0x8232          主循环：从环形缓冲取字，按低 4 位查 0xCB72 的命令表
 *                   （0x99,0x00 = START_MS01_CMD，0xAA,xx = 停止/睡眠/暂停/恢复…）
 *
 * 命令常量取自上位机的 V6100_061.h（"Communicate with 061 system command"）。
 *
 * CubeMX setup
 * ------------
 *   I2S2  : master TX, Philips, 16 bit, 8 kHz, DMA1 Stream4 circular,
 *           half + full transfer interrupts
 *   USART1: 115200 8N1, TX + RX（RX 用于命令台）
 *   USART2: 8N1, RX interrupt enabled（波特率运行期由固件决定）
 *   Clock : 96-100 MHz
 */
#include <string.h>
#include <stdio.h>

#include "main.h"
#include "unsp.h"
#include "spce061a.h"

extern const uint16_t firmware_061[];
extern const uint32_t firmware_061_count;

#define FW_BASE       0x8200u
#define FW_END        0x10000u
#define RESET_ENTRY   0xCB9Fu          /* real reset vector inside the image    */
#define VECTOR_TABLE  0xFC00u          /* the firmware keeps its vectors here   */
#define MAIN_LOOP     0x8232u
#define HS_LOOP_LO    0x823Eu
#define HS_LOOP_HI    0x8245u

extern I2S_HandleTypeDef  hi2s2;
extern UART_HandleTypeDef huart1;      /* debug console  */
extern UART_HandleTypeDef huart2;      /* emulated chip  */

#define OUT_RATE          8000u        /* must match the I2S2 configuration */
#define I2S_BUF_SAMPLES   128          /* 16 ms at 8 kHz */
#define CHIP_TX_RING      256          /* firmware -> host, never blocks */

/* ---- 命令表（来自上位机 V6100_061.h，"send" 后面的字节顺序） -------------- */
#define CMD_LINK      0xBB, 0x0A       /* DATA_LINK_CMD  0xbb0a -> 回 0xBB 0xFA */
#define CMD_CHK       0xBB, 0x0B       /* DATA_CHK_CMD   0xbb0b -> 回 0xBB 0xFB */
#define CMD_START_MS01 0x99, 0x00      /* START_MS01_CMD 0x99 0x00 */
#define CMD_START_S200 0x99, 0x10
#define CMD_START_S480 0x99, 0x20
#define CMD_START_A1600 0x99, 0x40
#define CMD_STOP      0xAA, 0x00       /* STOP_CMD   0xaa00 */
#define CMD_SLEEP     0xAA, 0x01
#define CMD_END       0xAA, 0x02
#define CMD_END_ACK   0xAA, 0x03
#define CMD_PAUSE     0xAA, 0x04       /* PAUSE_CMD  0xaa04 */
#define CMD_RESUME    0xAA, 0x05       /* RESUME_CMD 0xaa05 */
#define CMD_DEBUG     0xCC, 0x0F       /* DEBUG_CMD  0xcc0f -> 回 0xCC 0xFF */
#define CMD_TEST      0xCC, 0x05
#define CMD_UPDATE    0xCC, 0x0A
#define CMD_UPDEND    0xCC, 0x0B

static int16_t  i2s_buf[I2S_BUF_SAMPLES];
static volatile uint8_t i2s_half_done, i2s_full_done;

static volatile uint8_t  chip_tx[CHIP_TX_RING];
static volatile uint16_t chip_tx_head, chip_tx_tail;
static volatile uint8_t  chip_rx_byte;
static volatile uint8_t  dbg_rx_byte;

static spce_t   machine;
static uint8_t  auto_boot = 1;         /* answer the handshake by ourselves */
static uint8_t  boot_state;            /* see auto_boot_step() */
static uint32_t instr_budget_per_sample = 4000;
static uint32_t rate_acc;              /* fractional audio-tick accumulator */
static uint32_t rate_now;              /* firmware sample rate we last saw  */
static uint32_t stat_samples, stat_frames, stat_overruns, stat_fiq;
static uint32_t stat_instr;            /* emulated instructions executed    */
static uint32_t bench_ips;             /* measured emulated instructions/s  */
static uint16_t last_pc;

static void dbg(const char *s)
{
    HAL_UART_Transmit(&huart1, (uint8_t *)s, (uint16_t)strlen(s), 50);
}

static void dbg_num(const char *label, uint32_t v)
{
    char buf[48];
    snprintf(buf, sizeof buf, "%s%lu\r\n", label, (unsigned long)v);
    dbg(buf);
}

/* Rough throughput measurement: run the interpreter flat out for ~200 ms.  The
 * audio path needs ~1.4 M emulated instructions per second of audio (A1600
 * decode 1.07 M + FIQ ~0.2 M), so aim for >= 3 M here. */
static uint32_t benchmark(void)
{
    uint32_t t0 = HAL_GetTick(), n = 0;
    while (HAL_GetTick() - t0 < 200) {
        unsp_step(&machine.cpu);
        n++;
    }
    return n * 1000u / (HAL_GetTick() - t0);
}

/* --------------------------------------------------------- emulated chip UART */
static void chip_tx_byte(uint8_t b)
{
    uint16_t next = (uint16_t)((chip_tx_head + 1) & (CHIP_TX_RING - 1));
    if (next == chip_tx_tail)
        return;                        /* ring full: drop, never stall audio */
    chip_tx[chip_tx_head] = b;
    chip_tx_head = next;
}

static void uart_tx_hook(void *ctx, uint8_t byte)
{
    (void)ctx;
    chip_tx_byte(byte);                /* the firmware's protocol output */
}

/* Drain the ring into USART2 (call from the main loop, non blocking). */
static void chip_uart_pump(void)
{
    while (chip_tx_tail != chip_tx_head) {
        if (huart2.gState != HAL_UART_STATE_READY)
            break;
        uint8_t b = (uint8_t)chip_tx[chip_tx_tail];
        if (HAL_UART_Transmit_IT(&huart2, &b, 1) != HAL_OK)
            break;
        chip_tx_tail = (uint16_t)((chip_tx_tail + 1) & (CHIP_TX_RING - 1));
    }
}

/* The firmware changes P_UART_BaudScalar*; re-tune USART2 to match. */
static void uart_baud_hook(void *ctx, uint32_t baud)
{
    (void)ctx;
    if (baud < 300 || baud > 3000000)
        return;
    huart2.Init.BaudRate = baud;
    HAL_UART_Init(&huart2);
    HAL_UART_Receive_IT(&huart2, (uint8_t *)&chip_rx_byte, 1);
}

/* ---- 给"061"发一条命令（按 V6100_061.h 的字节顺序） ---------------------- */
static void send_cmd2(uint8_t a, uint8_t b)
{
    spce_uart_rx(&machine, a);
    spce_uart_rx(&machine, b);
}

static void send_link(void)   { send_cmd2(CMD_LINK); dbg("TX link 0xBB 0x0A\r\n"); }
static void send_start_ms01(void) { send_cmd2(CMD_START_MS01); dbg("TX START_MS01 0x99 0x00\r\n"); }
static void send_stop(void)   { send_cmd2(CMD_STOP);   dbg("TX STOP 0xAA 0x00\r\n"); }
static void send_pause(void)  { send_cmd2(CMD_PAUSE);  dbg("TX PAUSE 0xAA 0x04\r\n"); }
static void send_resume(void) { send_cmd2(CMD_RESUME); dbg("TX RESUME 0xAA 0x05\r\n"); }
static void send_check(void)  { send_cmd2(CMD_CHK);    dbg("TX CHECK 0xBB 0x0B\r\n"); }
static void send_debug(void)  { send_cmd2(CMD_DEBUG);  dbg("TX DEBUG 0xCC 0x0F\r\n"); }
static void send_test(void)   { send_cmd2(CMD_TEST);   dbg("TX TEST 0xCC 0x05\r\n"); }

/* --------------------------------------------------------- 自动开机（裸板） */
/* 0 = 等固件进握手自旋；1 = 已发链路命令，等 0xBB 0xFA；2 = 已发 START_MS01，
 * 等主循环；3 = 主循环里再发一次 START_MS01 让命令分发器处理；4 = 完成 */
static void auto_boot_step(void)
{
    uint16_t pc = machine.cpu.r[7];
    if (!auto_boot)
        return;
    switch (boot_state) {
    case 0:
        if (pc >= HS_LOOP_LO && pc <= HS_LOOP_HI) {
            send_link();
            boot_state = 1;
        }
        break;
    case 1:
        if (pc >= 0x8222u && pc <= 0x8231u) {
            send_start_ms01();               /* 任意非 0x0FCC 的字都会进主循环 */
            boot_state = 2;
        }
        break;
    case 2:
        if (pc == MAIN_LOOP) {
            boot_state = 3;
            send_start_ms01();               /* 交给命令分发器真正执行 */
        }
        break;
    case 3:
        if (machine.uart_rx_head == machine.uart_rx_tail) {   /* 命令已取走 */
            dbg("boot complete, firmware in main loop\r\n");
            boot_state = 4;
        }
        break;
    default:
        break;
    }
}

void HAL_UART_RxCpltCallback(UART_HandleTypeDef *huart)
{
    if (huart == &huart2) {
        spce_uart_rx(&machine, chip_rx_byte);      /* host -> emulated chip */
        HAL_UART_Receive_IT(&huart2, (uint8_t *)&chip_rx_byte, 1);
        return;
    }
    if (huart == &huart1) {
        switch (dbg_rx_byte) {
        case 'h': dbg("h=help i=link r=reset s=stats b=baud m=bench\r\n"
                      "p=START_MS01 o=STOP a=PAUSE u=RESUME c=CHECK "
                      "d=DEBUG t=TEST B=bench+stats\r\n"); break;
        case 'i': send_link(); break;
        case 'p': send_start_ms01(); break;
        case 'o': send_stop(); break;
        case 'a': send_pause(); break;
        case 'u': send_resume(); break;
        case 'c': send_check(); break;
        case 'd': send_debug(); break;
        case 't': send_test(); break;
        case 'A': auto_boot ^= 1;
                  dbg(auto_boot ? "auto boot on\r\n" : "auto boot off\r\n");
                  break;
        case 'r': machine.cpu.r[0] = 0x07FF;
                  machine.cpu.r[7] = RESET_ENTRY;
                  boot_state = 0;
                  dbg("emulated reset\r\n"); break;
        case 's': dbg_num("samples=", stat_samples);
                  dbg_num("frames=", stat_frames);
                  dbg_num("audio ring overruns=", stat_overruns);
                  dbg_num("audio FIQ fired=", stat_fiq);
                  dbg_num("firmware sample rate=", rate_now);
                  dbg_num("firmware PC=", last_pc);
                  dbg_num("boot state=", boot_state);
                  dbg_num("chip uart baud=", machine.uart_baud_now);
                  dbg_num("chip rx pending=",
                          machine.uart_rx_head - machine.uart_rx_tail);
                  dbg_num("emulated instr total=", stat_instr);
                  dbg_num("emulated instr/s=", bench_ips);
                  break;
        case 'b': dbg_num("emulated UART baud=", spce_uart_baud(&machine));
                  dbg_num("firmware sample rate=", spce_dac_sample_rate(&machine));
                  break;
        case 'm': bench_ips = benchmark();
                  dbg_num("emulated instr/s=", bench_ips);
                  break;
        default: break;
        }
        HAL_UART_Receive_IT(&huart1, (uint8_t *)&dbg_rx_byte, 1);
    }
}

/* ------------------------------------------------------------------ emulator */
static void load_vector_area(void)
{
    int i;
    for (i = 0; i < 11; i++)
        machine.cpu.vec_area[i] = firmware_061[VECTOR_TABLE + i - FW_BASE];
    machine.cpu.vec_loaded = 1;
}

void emulator_init(void)
{
    spce_init(&machine, firmware_061, FW_BASE, FW_END);
    machine.uart_tx = uart_tx_hook;
    machine.uart_baud = uart_baud_hook;
    load_vector_area();

    machine.cpu.r[0] = 0x07FF;
    machine.cpu.r[7] = RESET_ENTRY;
    /* IOB2 is polled as an input by the firmware's UART flow control
     * (0xCFE0: wait while IOB2 is high); leave the external level low. */
    spce_set_io_b(&machine, 0x0000);

    dbg("\r\nSPCE061A emulator (STM32F411)\r\n");
    dbg("  USART1 = debug console, USART2 = emulated chip UART\r\n");
    dbg("  firmware 061.dat loaded, entry 0xCB9F, auto boot ON\r\n");
    dbg_num("  firmware words = ", firmware_061_count);
}

/* Produce one I2S block.  The audio clock - not the emulated clock - drives the
 * firmware's TimerA, so the sample rate is exact even though the interpreter
 * runs slower than a real 49 MHz u'nSP.  The firmware's own TimerA reload value
 * decides how many ticks make one output sample (8 kHz firmware -> 1:1). */
static void emulator_produce(int16_t *out, uint32_t nsamples)
{
    uint32_t i;
    for (i = 0; i < nsamples; i++) {
        uint32_t fw_rate = spce_dac_sample_rate(&machine);
        uint32_t budget = 0;

        if (fw_rate && fw_rate != rate_now) {
            char buf[64];
            rate_now = fw_rate;
            snprintf(buf, sizeof buf, "  firmware sample rate = %lu Hz\r\n",
                     (unsigned long)fw_rate);
            dbg(buf);
        }
        /* fire the audio tick(s) that fall inside this output sample period */
        rate_acc += fw_rate ? fw_rate : OUT_RATE;
        while (rate_acc >= OUT_RATE) {
            rate_acc -= OUT_RATE;
            spce_timer_fire_audio(&machine);
            stat_fiq++;
        }
        while (spce_audio_avail(&machine) == 0 &&
               budget < instr_budget_per_sample) {
            unsp_step(&machine.cpu);
            spce_poll_irq(&machine);          /* UART _IRQ7 is level-driven */
            chip_uart_pump();
            auto_boot_step();
            budget++;
            stat_instr++;
        }
        last_pc = machine.cpu.r[7];
        spce_audio_get(&machine, &out[i]);
        stat_samples++;
    }
    stat_frames++;
}

/* ------------------------------------------------------------------- ISRs */
void HAL_I2S_TxHalfCpltCallback(I2S_HandleTypeDef *hi2s)
{
    (void)hi2s;
    i2s_half_done = 1;
}

void HAL_I2S_TxCpltCallback(I2S_HandleTypeDef *hi2s)
{
    (void)hi2s;
    i2s_full_done = 1;
}

/* --------------------------------------------------------------------- main */
int main(void)
{
    HAL_Init();
    SystemClock_Config();
    MX_GPIO_Init();
    MX_DMA_Init();
    MX_I2S2_Init();
    MX_USART1_UART_Init();             /* debug console */
    MX_USART2_UART_Init();             /* emulated chip */

    HAL_UART_Receive_IT(&huart1, (uint8_t *)&dbg_rx_byte, 1);
    HAL_UART_Receive_IT(&huart2, (uint8_t *)&chip_rx_byte, 1);

    emulator_init();

    emulator_produce(i2s_buf, I2S_BUF_SAMPLES);
    HAL_I2S_Transmit_DMA(&hi2s2, (uint16_t *)i2s_buf, I2S_BUF_SAMPLES);

    for (;;) {
        if (i2s_half_done) {
            i2s_half_done = 0;
            emulator_produce(i2s_buf, I2S_BUF_SAMPLES / 2);
        }
        if (i2s_full_done) {
            i2s_full_done = 0;
            emulator_produce(i2s_buf + I2S_BUF_SAMPLES / 2,
                             I2S_BUF_SAMPLES / 2);
        }
        chip_uart_pump();
        stat_overruns = machine.audio_overruns;
    }
}
