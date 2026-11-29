/* spce061a.h - peripheral model (timers, interrupts, UART, I/O, DAC/ADC). */
#ifndef SPCE061A_H
#define SPCE061A_H

#include "unsp.h"

#define SPCE_AUDIO_RING 4096        /* stereo-agnostic mono sample ring */

typedef struct {
    unsp_t cpu;
    struct unsp_io io;              /* wired to this struct */

    /* --- I/O ports ------------------------------------------------------ */
    uint16_t port_a_dir, port_a_attrib, port_a_data, port_a_buffer;
    uint16_t port_b_dir, port_b_attrib, port_b_data, port_b_buffer, port_feedback;
    /* External levels seen on pins configured as inputs.  Reading P_IOx_Data
     * returns (latch & dir) | (ext & ~dir), like the real pads. */
    uint16_t port_a_ext, port_b_ext;

    /* --- interrupts ----------------------------------------------------- */
    uint16_t int_ctrl;              /* 0x7010 */
    uint16_t int_mask;              /* 0x702D */
    uint16_t int_flags;             /* pending, cleared via 0x7011 */

    /* --- timers --------------------------------------------------------- */
    uint16_t timer_a_data, timer_a_ctrl, timer_a_count;
    uint16_t timer_b_data, timer_b_ctrl, timer_b_count;
    uint32_t timer_frac;            /* fractional TimerA tick accumulator */
    uint32_t timer_frac_b;          /* fractional TimerB tick accumulator */
    /* 1 kHz timebase (P_INT_Ctrl bit4 = IRQ4_1KHZ).  Real silicon derives it
     * from Fosc; the model never generated it because no host had needed it
     * until the NC3000's SACM_MS01 tempo counter showed up.  Off by default so
     * the validated A1600/S600 regression results stay reproducible. */
    uint32_t khz_frac;
    uint8_t  khz_on;
    uint32_t cpu_div;               /* Fosc / CPU clock, from P_SystemClock */

    /* --- clock / watchdog ----------------------------------------------- */
    uint16_t system_clock;
    uint32_t watchdog_reload;

    /* --- ADC / DAC ------------------------------------------------------ */
    uint16_t dac1, dac2, dac_ctrl, adc_ctrl, adc_mux, adc_value;

    /* --- UART ----------------------------------------------------------- */
    uint16_t uart_cmd1, uart_cmd2, uart_baud_lo, uart_baud_hi;
    uint8_t  uart_rx_fifo[64];
    uint16_t uart_rx_head, uart_rx_tail;
    uint32_t uart_rx_drops;         /* bytes lost because the host overran the
                                     * 64-byte receive FIFO (diagnostic: a
                                     * dropped byte desyncs the packet parser) */

    /* --- audio output ring ---------------------------------------------- */
    int16_t  audio[SPCE_AUDIO_RING];
    volatile uint32_t audio_head, audio_tail;   /* head = producer */
    volatile uint32_t audio_overruns;

    /* --- host hooks ----------------------------------------------------- */
    void (*uart_tx)(void *ctx, uint8_t byte);   /* debug console output */
    void *uart_tx_ctx;
    /* Called whenever the firmware changes P_UART_BaudScalar*; lets the host
     * re-tune the physical UART that is bridged to the emulated chip. */
    void (*uart_baud)(void *ctx, uint32_t baud);
    void *uart_baud_ctx;
    /* Optional trace of every peripheral register write; handy when bringing
     * up a new firmware on the emulator (which timers/ports it reprograms). */
    void (*io_trace)(void *ctx, uint16_t addr, uint16_t value);
    void *io_trace_ctx;

    uint32_t fosc;                  /* crystal, from P_SystemClock */
    uint32_t uart_baud_now;
} spce_t;

/* Baud = (Fosc/4)/Scale for 32.768/40.96/49.152 MHz, (Fosc/2)/Scale otherwise,
 * with Scale = P_UART_BaudScalarLow | (P_UART_BaudScalarHigh[4:0] << 8). */
uint32_t spce_uart_baud(const spce_t *m);

/* rom_end is 32-bit on purpose: a full 64 KB image ends at 0x10000, which
 * wraps to 0 if it were 16-bit (that bug silently disabled every fetch). */
void spce_init(spce_t *m, const uint16_t *rom, uint16_t rom_base, uint32_t rom_end);

/* Advance peripheral time (call after each executed instruction). */
void spce_tick(spce_t *m, uint32_t cycles);

/* Audio-clock pacing: raise the TimerA FIQ once (one output sample period).
 * Use this instead of spce_tick() when the host cannot emulate the chip's full
 * clock rate: the audio path then runs in real time no matter how fast the
 * interpreter is, because the sample clock - not the emulated clock - drives
 * the timer. */
void spce_timer_fire_audio(spce_t *m);

/* Sample rate the firmware is currently running at (from its TimerA reload
 * value), 0 if TimerA is stopped.  Hosts use this to fire the audio tick the
 * right number of times per output sample, so a 16 kHz firmware is not played
 * back at half speed just because the I2S was configured for 8 kHz. */
uint32_t spce_dac_sample_rate(const spce_t *m);

/* UART byte injection (host -> emulated chip). */
void spce_uart_rx(spce_t *m, uint8_t byte);

/* Level-driven interrupt check (UART _IRQ7).  Call once per emulated
 * instruction from the host's inner loop. */
void spce_poll_irq(spce_t *m);

/* Drive the external level of input pins (host -> chip).  Bits whose direction
 * is "output" are ignored; use these for buttons, handshake/flow-control lines
 * and other board signals the firmware polls. */
void spce_set_io_a(spce_t *m, uint16_t levels);
void spce_set_io_b(spce_t *m, uint16_t levels);

/* ---- DSP link handshake (NC3000 <-> SPCE061A) -------------------------
 * The products this emulator targets drive the link with two plain port B
 * bits, so name them here instead of repeating the bit numbers at every call
 * site:
 *
 *   bit14 (output): "my receive ring wants more data".  061.dat clears it once
 *                   it swallowed a packet (0xCCE9) and raises it when it
 *                   re-arms the ring (0xCD02).  A host must only push a packet
 *                   while this is *low* - the NC3000 polls its IO 0x0E bit4
 *                   for exactly this (BIOS $FABE, $FC5F).
 *   bit2  (input) : "host can take data".  061.dat polls it before every byte
 *                   it sends (0xCFE0), so a host that is slower than the link
 *                   can pace the chip by raising it.
 */
#define SPCE_DSP_BUSY_BIT      0x4000u
#define SPCE_HOST_READY_BIT    0x0004u

/* 1 while the 061 says "busy" (ring full / just re-armed). */
static inline int spce_dsp_busy(const spce_t *m)
{
    return (m->port_b_data & m->port_b_dir & SPCE_DSP_BUSY_BIT) ? 1 : 0;
}

/* Drive the chip's "host can take data" input (1 = hold the chip back). */
static inline void spce_set_host_ready(spce_t *m, int ready)
{
    m->port_b_ext = (uint16_t)((m->port_b_ext & ~SPCE_HOST_READY_BIT) |
                               (ready ? SPCE_HOST_READY_BIT : 0));
    m->port_b_buffer = (uint16_t)((m->port_b_data & m->port_b_dir) |
                                  (m->port_b_ext & ~m->port_b_dir));
}

/* Audio ring helpers used by the host (I2S / sound card). */
static inline uint32_t spce_audio_avail(const spce_t *m)
{
    return m->audio_head - m->audio_tail;
}
static inline void spce_audio_get(spce_t *m, int16_t *out)
{
    if (m->audio_tail != m->audio_head) {
        *out = m->audio[m->audio_tail & (SPCE_AUDIO_RING - 1)];
        m->audio_tail++;
    } else {
        *out = 0;
    }
}

#endif /* SPCE061A_H */
