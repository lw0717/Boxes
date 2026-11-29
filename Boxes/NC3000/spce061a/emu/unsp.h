/* unsp.h - u'nSP (SPCE061A) CPU core, portable C99.
 *
 * Semantics follow MAME's unsp CPU core (unsp_other.cpp / unsp_fxxx.cpp /
 * unsp_jumps.cpp, GPL-2.0+, Segher Boessenkool / Ryan Holtz / David Haywood);
 * the MULS inner-product instruction, which MAME does not implement, follows
 * the SPCE061A programming guide section 3.3.6.  Verified against the real
 * firmware's A1600 decoder (produces correct 8 kHz PCM).
 */
#ifndef UNSP_H
#define UNSP_H

#include <stdint.h>
#include <string.h>

#define UNSP_MASK 0xFFFFu

/* Maximum interrupt nesting the core tracks (FIQ over IRQ is 2 levels; the
 * extra room absorbs firmware that does not unwind before the next entry). */
#define UNSP_INT_MAX 8

/* SR flag bits */
#define UNSP_N 0x0200u
#define UNSP_Z 0x0100u
#define UNSP_S 0x0080u
#define UNSP_C 0x0040u

struct unsp_io {
    void *ctx;
    uint16_t (*read)(void *ctx, uint16_t addr);
    void (*write)(void *ctx, uint16_t addr, uint16_t value);
};

typedef struct {
    uint16_t r[8];          /* 0=sp 1=r1 2=r2 3=r3 4=r4 5=bp 6=sr 7=pc */
    uint32_t sb;            /* 4-bit shift buffer */
    uint32_t cicount;       /* cycle counter (increments as we run) */
    uint8_t  fir_mov;
    uint8_t  enable_fiq, enable_irq;
    uint8_t  in_fiq, in_irq;

    /* Interrupt-in-service bookkeeping.  Two things the plain in_fiq/in_irq
     * flags got wrong:
     *  - the u'nSP blocks further interrupts from the moment one is taken
     *    until RETI, so a plain RETF *inside* a handler (an ordinary
     *    subroutine return; 061.dat's UART handler is entered through a
     *    `call` and returns with RETF before it reaches its own POP/RETI)
     *    must not re-open the door.  It leaked two stack words per received
     *    byte until the stack walked into the stream rings.
     *  - FIQ has priority over IRQ and can preempt an IRQ handler, so the
     *    TimerA audio FIQ must not be dropped just because UART data is
     *    being parsed.
     * int_sp[] remembers the stack pointer of every entry so a handler that
     * really does end in RETF still releases its own level. */
    uint8_t  int_depth;                 /* nesting depth (0..UNSP_INT_MAX) */
    uint8_t  fiq_depth, irq_depth;
    uint8_t  int_active;                /* 1 once unsp_interrupt() was used */
    uint8_t  int_is_fiq[UNSP_INT_MAX];
    uint16_t int_sp[UNSP_INT_MAX];
    /* The SB shift buffer is part of the FR register (MAME: fr bits 10..7), and
     * the interrupt hardware pushes FR on entry, so code that is mid-way
     * through a multi-step shift survives an interrupt.  Without this the
     * audio FIQ's MULS (which clears SB) destroys the S200 kernel's shift
     * state: the LPC filter diverges and every frame rails.  Measured on
     * lrc_800.s20 (188 frames): 12898 railed DAC samples / RMS 13066 without
     * the save; 1 railed sample / RMS 1650 (reference 1677) with it. */
    uint32_t int_sb[UNSP_INT_MAX];

    /* Interrupt vector table.  On SPCE061A it lives at 0xFFF5..0xFFFF, which is
     * NOT present in the 061.dat dump; the emulator rebuilds it from the copy
     * the firmware keeps at 0xFC00.  Order: [BREAK, FIQ, RESET, IRQ0..IRQ7]. */
    uint16_t vec_area[11];
    uint8_t  vec_loaded;
    /* Does a plain load (`r_a = r_b` / `r_a = [addr]`, op0 = 9) update the
     * N/Z flags?  MAME's core does, and this model followed it - but the
     * NC3000's MS01 stream flag (0xCDAB: `bp = [0x0729]` then `jne` to skip
     * `r4 |= 0x02`) only works if a load leaves the flags alone.  1 = MAME
     * behaviour (default, keeps the validated A1600/S600 output identical),
     * 0 = loads preserve the flags. */
    uint8_t  ld_sets_flags;

    uint16_t ram[0x800];    /* 0x0000-0x07FF */
    uint16_t shadow_ffff;   /* 0xFFFF acts as a scratch/bank register in SACM code */

    const uint16_t *rom;    /* ROM words, indexed by (addr - rom_base) */
    uint16_t rom_base;
    uint32_t rom_end;       /* exclusive; 32-bit so 0x10000 does not wrap */

    /* Optional writable window inside the ROM address range.  The A1600 player
     * uses it to keep the 40 KB kernel in flash while the compressed stream
     * lives in a small RAM buffer instead of one 128 KB image array. */
    uint16_t *win;          /* RAM words */
    uint16_t win_base, win_end;

    const struct unsp_io *io;   /* 0x7000-0x7FFF (optional) */

    /* interrupt request lines (set by the peripheral model) */
    uint8_t fiq_pending, irq_pending;

    /* hook: called after every completed instruction (debug/trace) */
    void (*trace)(void *ctx, uint16_t pc, uint16_t op);
    void *trace_ctx;

    /* hook: called on every data write (used to tap the SACM audio ring) */
    void (*wr_trace)(void *ctx, uint16_t addr, uint16_t value);
    void *wr_trace_ctx;
    /* hook: called on every data read (used to find where a codec reads its
     * input from - e.g. the NC3000's SACM_MS01 score pointer) */
    void (*rd_trace)(void *ctx, uint16_t addr, uint16_t value);
    void *rd_trace_ctx;
} unsp_t;

void unsp_reset(unsp_t *cpu);

/* diagnostics: how often a MULS inner product overflowed a 32-bit accumulator */
extern uint32_t unsp_muls_ovf;
uint16_t unsp_read(unsp_t *cpu, uint16_t addr);
void unsp_write(unsp_t *cpu, uint16_t addr, uint16_t value);

/* Execute one instruction; returns the number of cycles it took. */
uint32_t unsp_step(unsp_t *cpu);

/* 控制转移语义块：解释器（unsp_step/execute）与 dynarec（emu/unsp_jit.c）共用
 * 同一份实现，保证两边逐字节一致。返回值 = 该指令占的周期数。 */
uint32_t unsp_op_retf(unsp_t *cpu);
uint32_t unsp_op_reti(unsp_t *cpu);
uint32_t unsp_op_call_imm(unsp_t *cpu, uint16_t op);   /* F040: call imm16 */
uint32_t unsp_op_goto_imm(unsp_t *cpu, uint16_t op);   /* FE80: goto imm16 */
uint32_t unsp_op_goto_mr(unsp_t *cpu);                /* FEC0: goto mr (r3) */

/* dynarec 准备用：指令直方图（NC3_JIT_HIST=1 打开，见改造计划 §35） */
extern int      unsp_hist_enabled;
extern uint32_t unsp_hist[16][8];
extern uint32_t unsp_hist_op[65536];    /* 精确到 16 位 opcode 的计数 */

/* Run until *stop_pc is reached or budget cycles are consumed.
 * Returns the number of cycles executed. */
uint32_t unsp_run_until(unsp_t *cpu, uint16_t stop_pc, uint32_t budget);

/* Trigger the emulated interrupt controller (called by the peripherals). */
void unsp_request_fiq(unsp_t *cpu);
void unsp_request_irq(unsp_t *cpu);

/* Raise interrupt *index* (1=FIQ, 2=RESET, 3..10 = IRQ0..IRQ7) */
void unsp_interrupt(unsp_t *cpu, int index);

#endif /* UNSP_H */
