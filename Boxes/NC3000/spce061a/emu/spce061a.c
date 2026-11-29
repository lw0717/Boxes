/* spce061a.c - peripheral model for the SPCE061A firmware emulator.
 *
 * Register/bit meanings follow "SPCE040A/060A/061A Programming Guide v1.2"
 * (Sunplus).  Only the peripherals this firmware actually touches are modelled;
 * everything else reads back as 0 and ignores writes.
 */
#include "spce061a.h"

/* P_INT_Ctrl (0x7010) bit positions, SPCE040A/060A/061A Programming Guide v1.2
 * page 91 (they also match the vendor's spce.inc C_* defines):
 *
 *   b0  IRQ6_TMB2   b1  IRQ6_TMB1   b2  IRQ5_2Hz   b3  IRQ5_4Hz
 *   b4  IRQ4_1KHz   b5  IRQ4_2KHz   b6  IRQ4_4KHz  b7  IRQ3_KEY
 *   b8  IRQ3_EXT1   b9  IRQ3_EXT2   b10 IRQ2_TMB   b11 FIQ_TMB
 *   b12 IRQ1_TMA    b13 FIQ_TMA     b14 IRQ0_PWM   b15 FIQ_PWM
 */
#define INT_FIQ_PWM   0x8000u
#define INT_IRQ0_PWM  0x4000u
#define INT_FIQ_TMA   0x2000u
#define INT_IRQ1_TMA  0x1000u
#define INT_FIQ_TMB   0x0800u
#define INT_IRQ2_TMB  0x0400u
#define INT_IRQ3_EXT2 0x0200u
#define INT_IRQ3_EXT1 0x0100u
#define INT_IRQ3_KEY  0x0080u
#define INT_IRQ4_1KHZ 0x0010u

#define IRQ_ENABLE_MASK (INT_IRQ0_PWM | INT_IRQ1_TMA | INT_IRQ2_TMB | \
                         INT_IRQ3_EXT1 | INT_IRQ3_EXT2 | INT_IRQ3_KEY | \
                         INT_IRQ4_1KHZ | 0x00E0u | 0x000Fu)

static void audio_push(spce_t *m, uint16_t value)
{
    uint32_t next = m->audio_head + 1;
    if (next - m->audio_tail > SPCE_AUDIO_RING) {
        m->audio_overruns++;
        m->audio_tail++;                     /* drop oldest */
    }
    /* The on-chip DAC is unsigned with 0x8000 = mid scale; I2S wants signed PCM
     * centred on zero, so remove the offset (same convention as the host-side
     * A1600/MS01 players). */
    m->audio[m->audio_head & (SPCE_AUDIO_RING - 1)] =
        (int16_t)((int32_t)value - 0x8000);
    m->audio_head = next;
}

/* The sample rate the firmware itself is running at, derived from the TimerA
 * reload value: Fosc/2 / (0x10000 - P_TimerA_Data).  0 when TimerA is off. */
uint32_t spce_dac_sample_rate(const spce_t *m)
{
    uint32_t period, clk;
    if (!m->timer_a_ctrl || (m->timer_a_ctrl & 7u) == 6u)
        return 0;                            /* source A = constant 0 -> off */
    period = 0x10000u - m->timer_a_data;
    if (!period)
        return 0;
    clk = m->fosc ? m->fosc / 2u : 24576000u;   /* CKA = Fosc/2 */
    return clk / period;
}

uint32_t spce_uart_baud(const spce_t *m)
{
    uint32_t scale = (uint32_t)m->uart_baud_lo |
                     (((uint32_t)m->uart_baud_hi & 0x1Fu) << 8);
    uint32_t fosc = m->fosc ? m->fosc : 24576000u;
    if (!scale)
        return 0;
    if (fosc >= 30000000u)                 /* 32.768/40.96/49.152 MHz */
        return (fosc / 4) / scale;
    return (fosc / 2) / scale;             /* 24.576/20.48 MHz */
}

static void notify_baud(spce_t *m)
{
    uint32_t baud = spce_uart_baud(m);
    m->uart_baud_now = baud;
    if (baud && m->uart_baud)
        m->uart_baud(m->uart_baud_ctx, baud);
}

static uint16_t io_read(void *ctx, uint16_t addr)
{
    spce_t *m = (spce_t *)ctx;
    switch (addr) {
    /* Reading P_IOx_Data returns the *pin* level, not the output latch:
     * output pins show what the firmware drives, input pins show the external
     * level (see port_wait()).  061.dat polled IOB2 as an input, so returning
     * the latch here made its flow-control loop spin forever. */
    case 0x7000: return (uint16_t)((m->port_a_data & m->port_a_dir) |
                                   (m->port_a_ext & ~m->port_a_dir));
    case 0x7001: return m->port_a_buffer;
    case 0x7002: return m->port_a_dir;
    case 0x7003: return m->port_a_attrib;
    case 0x7004: return (uint16_t)((m->port_a_data & m->port_a_dir) |
                                   (m->port_a_ext & ~m->port_a_dir));
    case 0x7005: return (uint16_t)((m->port_b_data & m->port_b_dir) |
                                   (m->port_b_ext & ~m->port_b_dir));
    case 0x7006: return m->port_b_buffer;
    case 0x7007: return m->port_b_dir;
    case 0x7008: return m->port_b_attrib;
    case 0x7009: return m->port_feedback;
    case 0x700A: return m->timer_a_count;
    case 0x700C: return m->timer_b_count;
    case 0x7010: return m->int_ctrl;
    case 0x7014: return m->adc_value;
    case 0x7015:                             /* P_ADC_Ctrl: b15 = RDY.  The A/D
                                              * model is instantaneous, so the
                                              * conversion is always "done" -
                                              * returning 0 here would make a
                                              * firmware that polls RDY spin. */
        return (uint16_t)(m->adc_ctrl | 0x8000u);
    case 0x7022:                             /* P_UART_Command2 read:
                                              * b7 = RxRDY, b6 = TxRDY.  The
                                              * transmitter here is never busy,
                                              * so TxRDY is always set. */
        return (uint16_t)(0x0040u |
               ((m->uart_rx_head != m->uart_rx_tail) ? 0x0080u : 0));
    case 0x7023: {                           /* P_UART_Data */
        if (m->uart_rx_head != m->uart_rx_tail) {
            uint8_t b = m->uart_rx_fifo[m->uart_rx_tail & 63];
            m->uart_rx_tail++;
            return b;
        }
        return 0;
    }
    case 0x702B: return m->adc_mux;
    case 0x702C: return m->adc_value;
    case 0x702D: return m->int_mask;
    default: return 0;
    }
}

static void io_write(void *ctx, uint16_t addr, uint16_t value)
{
    spce_t *m = (spce_t *)ctx;
    if (m->io_trace)
        m->io_trace(m->io_trace_ctx, addr, value);
    switch (addr) {
    case 0x7000: m->port_a_data = value; m->port_a_buffer = value; break;
    case 0x7001: m->port_a_buffer = value; m->port_a_data = value; break;
    case 0x7002: m->port_a_dir = value; break;
    case 0x7003: m->port_a_attrib = value; break;
    case 0x7005: m->port_b_data = value; m->port_b_buffer = value; break;
    case 0x7006: m->port_b_buffer = value; m->port_b_data = value; break;
    case 0x7007: m->port_b_dir = value; break;
    case 0x7008: m->port_b_attrib = value; break;
    case 0x7009: m->port_feedback = value; break;
    case 0x700A: m->timer_a_data = value; m->timer_a_count = value; break;
    case 0x700B: m->timer_a_ctrl = value; break;
    case 0x700C: m->timer_b_data = value; m->timer_b_count = value; break;
    case 0x700D: m->timer_b_ctrl = value; break;
    case 0x700E: case 0x700F: break;         /* timebase setup / clear */
    case 0x7010:
        /* P_INT_Ctrl / P_INT_Mask only select *which* interrupt sources are
         * armed; the global INT ON/OFF (handled by the CPU core) is what gates
         * them, and the UART IRQ is not represented here at all - the manual
         * says it is enabled purely by P_UART_Command1 b7/b6 plus INT ON.
         * (Writing cpu.enable_irq from this register used to kill the UART IRQ
         * as soon as the firmware armed the TimerA FIQ.) */
        m->int_ctrl = value;
        break;
    case 0x7011: {                            /* P_INT_Clear: write 1 to clear */
        uint16_t cleared = (uint16_t)(m->int_flags & ~value);
        m->int_flags = cleared;
        if (!cleared) {
            m->cpu.fiq_pending = 0;
            m->cpu.irq_pending = 0;
        }
        break;
    }
    case 0x7012: m->watchdog_reload = m->cpu.cicount; break;
    case 0x7013:
        m->system_clock = value;
        switch ((value >> 4) & 7) {           /* CPU clock divider field */
        case 0: m->cpu_div = 1; break;
        case 1: m->cpu_div = 2; break;
        case 2: m->cpu_div = 4; break;
        case 3: m->cpu_div = 8; break;
        case 4: m->cpu_div = 16; break;
        case 5: m->cpu_div = 32; break;
        case 6: m->cpu_div = 64; break;
        default: m->cpu_div = 128; break;
        }
        break;
    case 0x7014: m->adc_value = value; break;
    case 0x7015: m->adc_ctrl = value; break;
    /*
     * P_DAC1/P_DAC2。
     *
     * ⚠️ 0x0000 是固件的"DAC 关/静音"值，不是"最负的样本"：实测整首歌里它只出现在
     * 061 刚启动时（3 个）和停止播放的那一刻（1 个），播放过程里从不出现。
     * 而下面 audio_push() 是把无符号 DAC 值减 0x8000 变成有符号 PCM 的，
     * 0x0000 会变成 **-32768（满量程）** ⇒ 停止时"啪"一声（用户 2026-09-27 反馈
     * "退出游戏后有简短噪音"，实测就是这个尖峰）。真机不会响，所以这里按静音处理。
     */
    case 0x7016: m->dac2 = value; audio_push(m, value ? value : 0x8000); break;   /* P_DAC2 */
    case 0x7017: m->dac1 = value; audio_push(m, value ? value : 0x8000); break;   /* P_DAC1 */
    case 0x7021: m->uart_cmd1 = value; break;
    case 0x7022: m->uart_cmd2 = value; break;
    case 0x7023:                              /* P_UART_Data: transmit */
        if (m->uart_tx)
            m->uart_tx(m->uart_tx_ctx, (uint8_t)value);
        /* The UART IRQ is not enabled through P_INT_Ctrl: P_UART_Command1 b7
         * (RxIntEn) / b6 (TxIntEn) enable it, and INT ON/OFF gates it.  Vector
         * 0xFFFF (_IRQ7), lowest priority.  The transmitter is instantaneous
         * here, so writing a byte raises TxRDY at once. */
        if ((m->uart_cmd1 & 0x0040u) && m->cpu.enable_irq)
            unsp_interrupt(&m->cpu, 3 + 7);
        break;
    case 0x7024:
        m->uart_baud_lo = value;
        notify_baud(m);
        break;
    case 0x7025:
        m->uart_baud_hi = value;
        notify_baud(m);
        break;
    case 0x702A: m->dac_ctrl = value; break;
    case 0x702B: m->adc_mux = value; break;
    case 0x702D: m->int_mask = value; break;
    default: break;
    }
}

void spce_init(spce_t *m, const uint16_t *rom, uint16_t rom_base, uint32_t rom_end)
{
    memset(m, 0, sizeof(*m));
    m->io.ctx = m;
    m->io.read = io_read;
    m->io.write = io_write;
    m->cpu.rom = rom;
    m->cpu.rom_base = rom_base;
    m->cpu.rom_end = rom_end;
    m->cpu.io = &m->io;
    unsp_reset(&m->cpu);
    m->cpu.io = &m->io;
    m->cpu_div = 1;
    m->fosc = 49152000u;            /* SPCE061A voice products run 49.152 MHz;
                                     * override with spce_t.fosc when different */
    m->watchdog_reload = 0;
    m->cpu.ld_sets_flags = 1;       /* MAME behaviour; see unsp.h */
}

void spce_uart_rx(spce_t *m, uint8_t byte)
{
    uint16_t next = (uint16_t)(m->uart_rx_head + 1);
    if (next - m->uart_rx_tail > 63) {
        m->uart_rx_drops++;
        return;                               /* FIFO full */
    }
    m->uart_rx_fifo[m->uart_rx_head & 63] = byte;
    m->uart_rx_head = next;
    /* RxRDY -> UART IRQ (_IRQ7) when P_UART_Command1 b7 (RxIntEn) is set. */
    if ((m->uart_cmd1 & 0x0080u) && m->cpu.enable_irq)
        unsp_interrupt(&m->cpu, 3 + 7);
}

/* The UART interrupt is level-driven: as long as RxRDY is set and RxIntEn is
 * on, _IRQ7 keeps being requested until the handler reads P_UART_Data.  That is
 * why a byte already sitting in the FIFO is still delivered when the firmware
 * only enables the interrupt later (which is exactly what 061.dat does: it
 * injects nothing, runs its UART init, then waits for 0x0ABB).  Call this from
 * the host's instruction loop. */
void spce_poll_irq(spce_t *m)
{
    if (m->uart_rx_head != m->uart_rx_tail &&
        (m->uart_cmd1 & 0x0080u) && m->cpu.enable_irq)
        unsp_interrupt(&m->cpu, 3 + 7);        /* _IRQ7 */
}

void spce_set_io_a(spce_t *m, uint16_t levels)
{
    m->port_a_ext = levels;
}

void spce_set_io_b(spce_t *m, uint16_t levels)
{
    m->port_b_ext = levels;
    m->port_b_buffer = (uint16_t)((m->port_b_data & m->port_b_dir) |
                                  (levels & ~m->port_b_dir));
}

/* Clock-source selectors, Programming Guide v1.2 section 6.  TimerA ANDs
 * source A (P_TimerA_Ctrl b2..b0) with source B (b5..b3); TimerB has a single
 * source C (P_TimerB_Ctrl b2..b0).  0 means "constant 0" (timer stopped), 1
 * means "constant 1" (pass the other input through).  Frequencies are fractions
 * of Fosc expressed as numerator/denominator so nothing is lost to rounding. */
struct clock_sel {
    uint16_t div;                  /* Fosc/div, 0 = not a divided clock */
    uint32_t hz;                   /* fixed frequency, 0 = use div */
};

static const struct clock_sel src_a[8] = {
    {2, 0}, {4, 0}, {0, 2048000u}, {0, 1024000u},
    {0, 4u}, {0, 2u}, {0, 0}, {0, 0}      /* 111 = EXT1: not modelled */
};
static const struct clock_sel src_b[8] = {
    {0, 2048u}, {0, 1024u}, {0, 256u}, {0, 0},
    {0, 4u}, {0, 2u}, {0, 0}, {0, 0}
};
static const struct clock_sel src_c[8] = {
    {2, 0}, {256, 0}, {0, 32768u}, {0, 8192u},
    {0, 4096u}, {0, 1u}, {0, 0}, {0, 0}
};

/* The two TimerA selectors encode "constant" differently (Programming Guide
 * section 6.2): source A 101 = 1, 110 = 0 (timer off); source B 110 = 1* so it
 * passes source A through.  Source C (TimerB) is like source A: 110 = 0.
 * The unSP FIR/Voice firmware programs P_TimerA_Ctrl = 0x0030, i.e. source A =
 * Fosc/2 with source B = constant 1. */
static uint32_t src_step(const struct clock_sel *s, uint32_t fosc, uint32_t cpu_div)
{
    uint32_t num;
    if (!fosc || !cpu_div || !s->hz && !s->div)
        return 0;
    if (s->div)
        num = (fosc / s->div);
    else
        num = s->hz;
    if (!num)
        return 0;
    /* (num / fosc) * cpu_div, scaled by 1<<16 */
    return (uint32_t)((((uint64_t)num << 20) * cpu_div) / fosc >> 4);
}

/* src_step() 只依赖 (源选择, fosc, cpu_div)，而这三者极少变（TimerA 在放音的
 * 整段时间里都是同一个配置）。不缓存的话 spce_tick() 每条指令都要做 1~2 次
 * **64 位除法**（实测这是 061 每步开销的大头：TimerA 一直开着）。这里按
 * (fosc, div) 缓存整张表，配置一变就整表重算 —— 仍然是纯函数，语义不变。
 * 缓存是全局的，但 src_step() 与具体实例无关，所以多实例共用同一张表也是对的。 */
static uint32_t s_step_a[8], s_step_b[8], s_step_c[8];
static uint32_t s_step_fosc, s_step_div;
static int      s_step_valid;

static void step_cache_sync(uint32_t fosc, uint32_t div)
{
    int i;
    if (s_step_valid && s_step_fosc == fosc && s_step_div == div) return;
    s_step_fosc = fosc;
    s_step_div = div;
    s_step_valid = 1;
    for (i = 0; i < 8; i++) {
        s_step_a[i] = src_step(&src_a[i], fosc, div);
        s_step_b[i] = src_step(&src_b[i], fosc, div);
        s_step_c[i] = src_step(&src_c[i], fosc, div);
    }
}

void spce_tick(spce_t *m, uint32_t cycles)
{
    uint32_t div = m->cpu_div ? m->cpu_div : 1;
    uint32_t step, ticks;

    step_cache_sync(m->fosc, div);

    /* Timer A: source A AND source B.  Source A = 110 (constant 0) stops it;
     * source B = 110 is "constant 1" and simply passes source A through.  If
     * source B is a real clock we conservatively use the slower of the two.
     * The 16-bit counter counts up from the preload value and overflows to
     * 0x10000 (guide section 6.1). */
    if ((m->timer_a_ctrl & 7u) != 6u) {
        step = s_step_a[m->timer_a_ctrl & 7u];
        if (((m->timer_a_ctrl >> 3) & 7u) != 6u) {
            uint32_t b = s_step_b[(m->timer_a_ctrl >> 3) & 7u];
            if (b && b < step)
                step = b;
        }
        m->timer_frac += cycles * step;
        ticks = m->timer_frac >> 16;
        m->timer_frac &= 0xFFFFu;
        if (ticks) {
            uint32_t count = m->timer_a_count;
            /* the counter counts up and overflows past 0xFFFF, so the ticks
             * remaining are 0x10000 - count (NOT data - count) */
            uint32_t period = 0x10000u - (count & 0xFFFFu);
            if (ticks >= period) {
                ticks -= period;
                m->timer_a_count = (uint16_t)(m->timer_a_data + ticks);
                m->int_flags |= INT_FIQ_TMA | INT_IRQ1_TMA;
                if (m->int_ctrl & INT_FIQ_TMA)
                    unsp_interrupt(&m->cpu, 1);            /* FIQ  */
                else if (m->int_ctrl & INT_IRQ1_TMA)
                    unsp_interrupt(&m->cpu, 3 + 1);        /* IRQ1 */
            } else {
                /* The counter counts UP from the preload value and overflows
                 * past 0xFFFF (see the period computation above), so the
                 * non-overflow case has to *add* the elapsed ticks.  Subtracting
                 * them made TimerA count down: the preload never came back, the
                 * remaining "period" grew without bound and the audio FIQ fired
                 * only a handful of times per million instructions. */
                m->timer_a_count = (uint16_t)(count + ticks);
            }
        }
    }

    /* Timer B: single source C. */
    if ((m->timer_b_ctrl & 7u) != 6u) {
        step = s_step_c[m->timer_b_ctrl & 7u];
        m->timer_frac_b += cycles * step;
        ticks = m->timer_frac_b >> 16;
        m->timer_frac_b &= 0xFFFFu;
        if (ticks) {
            uint32_t count = m->timer_b_count;
            uint32_t period = 0x10000u - (count & 0xFFFFu);
            if (ticks >= period) {
                ticks -= period;
                m->timer_b_count = (uint16_t)(m->timer_b_data + ticks);
                m->int_flags |= INT_IRQ2_TMB | INT_FIQ_TMB;
                if (m->int_ctrl & INT_IRQ2_TMB)
                    unsp_interrupt(&m->cpu, 3 + 2);        /* IRQ2 */
            } else {
                m->timer_b_count = (uint16_t)(count + ticks);
            }
        }
    }

    /* 1 kHz timebase: Fosc/1024 (the SPCE061A's RTC-style tick).  Only the
     * hosts that need it turn it on; see the field comment in spce061a.h. */
    if (m->khz_on) {
        m->khz_frac += cycles;
        if (m->khz_frac >= 48000u) {
            m->khz_frac -= 48000u;
            m->int_flags |= INT_IRQ4_1KHZ;
            if (m->int_ctrl & INT_IRQ4_1KHZ)
                unsp_interrupt(&m->cpu, 3 + 4);        /* IRQ4 */
        }
    }
}

void spce_timer_fire_audio(spce_t *m)
{
    /* Re-arm TimerA with the period the firmware programmed and raise its FIQ.
     * Called once per output sample by the host, this decouples the audio rate
     * from the interpreter's speed (see the header comment). */
    m->timer_a_count = m->timer_a_data;
    m->int_flags |= INT_FIQ_TMA;
    unsp_interrupt(&m->cpu, 1);
}
