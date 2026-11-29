/* unsp.c - u'nSP CPU core implementation (port of the validated model). */
#include "unsp.h"

uint32_t unsp_muls_ovf = 0;

#define R_SP 0
#define R_BP 5
#define R_SR 6
#define R_PC 7

void unsp_reset(unsp_t *cpu)
{
    memset(cpu->r, 0, sizeof(cpu->r));
    memset(cpu->ram, 0, sizeof(cpu->ram));
    cpu->sb = 0;
    cpu->cicount = 0;
    cpu->fir_mov = 0;
    cpu->enable_fiq = cpu->enable_irq = 0;
    cpu->in_fiq = cpu->in_irq = 0;
    cpu->int_depth = cpu->fiq_depth = cpu->irq_depth = 0;
    cpu->int_active = 0;
    memset(cpu->int_is_fiq, 0, sizeof cpu->int_is_fiq);
    memset(cpu->int_sp, 0, sizeof cpu->int_sp);
    cpu->fiq_pending = cpu->irq_pending = 0;
    cpu->shadow_ffff = 0;
    /* rom/win are host-owned: leave them alone (reset only clears CPU state) */
}

uint16_t unsp_read(unsp_t *cpu, uint16_t addr)
{
    if (cpu->rd_trace) {
        uint16_t v = cpu->ram[addr & 0x7FFu];      /* cheap approximation for
                                                    * the trace only */
        cpu->rd_trace(cpu->rd_trace_ctx, addr, v);
    }
    if (addr < 0x800u)
        return cpu->ram[addr];
    if (cpu->win && addr >= cpu->win_base && addr < cpu->win_end)
        return cpu->win[addr - cpu->win_base];
    if (addr >= 0x7000u && addr <= 0x7FFFu) {
        if (cpu->io && cpu->io->read)
            return cpu->io->read(cpu->io->ctx, addr);
        return 0;
    }
    if (addr == 0xFFFFu)
        return cpu->shadow_ffff;
    if (cpu->rom && addr >= cpu->rom_base && addr < cpu->rom_end)
        return cpu->rom[addr - cpu->rom_base];
    return 0;
}

void unsp_write(unsp_t *cpu, uint16_t addr, uint16_t value)
{
    if (cpu->wr_trace)
        cpu->wr_trace(cpu->wr_trace_ctx, addr, value);
    if (addr < 0x800u) {
        cpu->ram[addr] = value;
        return;
    }
    if (cpu->win && addr >= cpu->win_base && addr < cpu->win_end) {
        cpu->win[addr - cpu->win_base] = value;
        return;
    }
    if (addr >= 0x7000u && addr <= 0x7FFFu) {
        if (cpu->io && cpu->io->write)
            cpu->io->write(cpu->io->ctx, addr, value);
        return;
    }
    if (addr == 0xFFFFu) {
        cpu->shadow_ffff = value;      /* SACM kernels keep their bank here */
        return;
    }
    /* ROM writes are ignored (no flash programming) */
}

/* ---- 热路径访存快路（2026-10-11，dynarec 之前的第一刀）----
 * 内部 RAM（< 0x800）是绝大多数访存；原来的 unsp_read/unsp_write 是跨文件函数
 * （每个操作数一次调用 + 4~6 个分支）。这里给本文件内的热路径加一层 inline：
 * 命中内部 RAM 就直接取/存，其余情况（win 窗口 / I/O / ROM / 0xFFFF / 开着跟踪）
 * 原样落回 unsp_read/unsp_write —— 语义、跟踪、断点行为都保持不变。
 * Linux 主机工具仍走原来的非内联函数。 */
static inline uint16_t rd_fast(unsp_t *cpu, uint16_t addr)
{
    if (!cpu->rd_trace && addr < 0x800u)
        return cpu->ram[addr];
    return unsp_read(cpu, addr);
}
static inline void wr_fast(unsp_t *cpu, uint16_t addr, uint16_t value)
{
    if (!cpu->wr_trace && addr < 0x800u) {
        cpu->ram[addr] = value;
        return;
    }
    unsp_write(cpu, addr, value);
}
/* 本文件内后续所有 unsp_read/unsp_write 都走快路（函数定义在上面，不受影响）*/
#define unsp_read(cpu, addr)     rd_fast((cpu), (addr))
#define unsp_write(cpu, addr, v) wr_fast((cpu), (addr), (v))

static void push(unsp_t *cpu, uint16_t value, int reg)
{
    unsp_write(cpu, cpu->r[reg], value);
    cpu->r[reg] = (uint16_t)(cpu->r[reg] - 1);
}

static uint16_t pop(unsp_t *cpu, int reg)
{
    cpu->r[reg] = (uint16_t)(cpu->r[reg] + 1);
    return unsp_read(cpu, cpu->r[reg]);
}

static void update_nzsc(unsp_t *cpu, uint32_t value, uint16_t r0, uint16_t r1)
{
    uint16_t sr = (uint16_t)(cpu->r[R_SR] & ~(UNSP_N | UNSP_Z | UNSP_S | UNSP_C));
    if (((value >> 16) & 1u) != (((r0 ^ r1) >> 15) & 1u))
        sr |= UNSP_S;
    if (value & 0x8000u)
        sr |= UNSP_N;
    if ((uint16_t)value == 0)
        sr |= UNSP_Z;
    if (value & 0x10000u)
        sr |= UNSP_C;
    cpu->r[R_SR] = sr;
}

static void update_nz(unsp_t *cpu, uint32_t value)
{
    uint16_t sr = (uint16_t)(cpu->r[R_SR] & ~(UNSP_N | UNSP_Z));
    if (value & 0x8000u)
        sr |= UNSP_N;
    if ((uint16_t)value == 0)
        sr |= UNSP_Z;
    cpu->r[R_SR] = sr;
}

static int jump_condition(unsp_t *cpu, int op0)
{
    uint16_t sr = cpu->r[R_SR];
    switch (op0) {
    case 0:  return !(sr & UNSP_C);                       /* jb   */
    case 1:  return (sr & UNSP_C) != 0;                   /* jae  */
    case 2:  return !(sr & UNSP_S);                       /* jge  */
    case 3:  return (sr & UNSP_S) != 0;                   /* jl   */
    case 4:  return !(sr & UNSP_Z);                       /* jne  */
    case 5:  return (sr & UNSP_Z) != 0;                   /* je   */
    case 6:  return !(sr & UNSP_N);                       /* jpl  */
    case 7:  return (sr & UNSP_N) != 0;                   /* jmi  */
    case 8:  return (sr & (UNSP_Z | UNSP_C)) != UNSP_C;   /* jbe  */
    case 9:  return (sr & (UNSP_Z | UNSP_C)) == UNSP_C;   /* ja   */
    case 10: return (sr & (UNSP_Z | UNSP_S)) != 0;        /* jle  */
    case 11: return !(sr & (UNSP_Z | UNSP_S));            /* jg   */
    case 12: return ((sr & UNSP_N) != 0) == ((sr & UNSP_S) != 0); /* jvc */
    case 13: return ((sr & UNSP_N) != 0) != ((sr & UNSP_S) != 0); /* jvs */
    case 14: return 1;                                    /* jmp  */
    default: return 0;
    }
}

/* MR = Rd * Rs  (ss: both signed, else Rd unsigned * Rs signed) */
static uint32_t do_mul(unsp_t *cpu, uint16_t op, int ss)
{
    int opa = (op >> 9) & 7;
    int opb = op & 7;
    int32_t a = cpu->r[opa];
    int32_t b = cpu->r[opb];
    int32_t res;
    if (ss) {
        if (a & 0x8000) a -= 0x10000;
        b = (cpu->r[opb] & 0x8000) ? (int32_t)cpu->r[opb] - 0x10000 : (int32_t)cpu->r[opb];
        res = a * b;
    } else {
        b = (cpu->r[opb] & 0x8000) ? (int32_t)cpu->r[opb] - 0x10000 : (int32_t)cpu->r[opb];
        res = (int32_t)(uint32_t)cpu->r[opa] * b;
    }
    cpu->r[4] = (uint16_t)((uint32_t)res >> 16);
    cpu->r[3] = (uint16_t)res;
    return 12;
}

/* MULS: MR = [Rd]*[Rs]{,us|ss}{,n} - n-term inner product, pointers advance.
 *
 * The qualifier selects the signedness of the *first* operand (Rd), the same
 * convention the MUL forms above use:
 *     us -> Rd unsigned, Rs signed
 *     ss -> both signed
 * The NC3000 firmware uses both: in the NAND build 312 instructions are `us`
 * (opcode groups 2/3) and 493 are `ss` (groups 6/7).  This function used to
 * treat every MULS as signed*signed, i.e. all the `us` sites were computed
 * with a sign-extended Rd.
 */
static uint32_t do_muls(unsp_t *cpu, uint16_t op, int ss)
{
    int rd = (op >> 9) & 7;
    int rs = op & 7;
    int n = (op >> 3) & 0xF;
    /* MAME accumulates the inner product in 64 bits.  With n terms of
     * (int16 x int16) the sum can reach +-1.7e10, so a 32-bit accumulator
     * silently wraps for n >= 3 - which is exactly what the S200 kernel uses
     * (n = 4/10/11/15).  A1600 only ever uses n = 2, where 2 * 32768 * 32767
     * just fits, so the bug stayed hidden behind the A1600 reference. */
    int64_t total = 0;
    uint16_t a = cpu->r[rd], b = cpu->r[rs];
    int i;
    if (n == 0) n = 16;
    for (i = 0; i < n; i++) {
        uint16_t xr = unsp_read(cpu, (uint16_t)(a + i));
        int32_t x = ss ? (int32_t)(int16_t)xr : (int32_t)xr;
        int32_t y = (int32_t)(int16_t)unsp_read(cpu, (uint16_t)(b + i));
        total += x * y;
    }
    if ((int64_t)(int32_t)total != total)
        unsp_muls_ovf++;
    cpu->r[4] = (uint16_t)(((uint32_t)total) >> 16);
    cpu->r[3] = (uint16_t)((uint32_t)total);
    cpu->r[rd] = (uint16_t)(a + n);
    cpu->r[rs] = (uint16_t)(b + n);
    /* MAME's execute_muls_ss() clears the 4-bit shift buffer; the SACM kernels'
     * LPC synthesis depends on it (a stale sb bit is enough to push a filter
     * pole outside the unit circle and make the S200 decoder diverge). */
    cpu->sb = 0;
    if (cpu->fir_mov) {
        /* MAME's execute_muls_ss(): mem[i] = mem[i-1], i.e. the window shifts
         * *up*; the old code shifted down (mem[i] = mem[i+1]). */
        for (i = n - 1; i > 0; i--)
            unsp_write(cpu, (uint16_t)(a + i), unsp_read(cpu, (uint16_t)(a + i - 1)));
    }
    return (uint32_t)(10 * n + 8);
}

/* ---- 控制转移语义块（解释器与 dynarec 共用同一份实现）-------------------
 * 下面五个函数原来是 execute() 里的几个分支。emu/unsp_jit.c 的 x86-64 发射器
 * 要把“调用/返回”这一整条语义（含中断记账、FR.SB 恢复）搬进发射出来的代码，
 * 而 JIT 与解释器必须逐字节一致 —— 所以把这段挪出来当唯一实现，
 * execute() 改成调用它们。语义一字未改（见改造计划 §35/§36）。 */
uint32_t unsp_op_retf(unsp_t *cpu)
{
    cpu->r[R_SR] = pop(cpu, R_SP);
    cpu->r[R_PC] = pop(cpu, R_SP);
    /* An ISR may end with a plain RETF instead of RETI, but a RETF that
     * only returns from a subroutine *inside* the ISR must not release the
     * interrupt lock (see the comment in unsp.h; that leak let the
     * level-triggered UART interrupt re-enter the handler and eat two
     * stack words per received byte).  A level is released only once the
     * stack is back at (or above) the value it had when that interrupt
     * was taken. */
    if (!cpu->int_active) {
        /* Host-managed vectors: hosts that fire the peripheral interrupts
         * themselves (e.g. emu\main_linux.c / main_stm32.c) keep the
         * historical "a RETF ends the handler" behaviour so their output
         * stays byte-identical.  Note the MS01 player no longer does this -
         * it runs the real 061 firmware, which takes its own interrupts. */
        cpu->in_fiq = cpu->in_irq = 0;
        return 5;
    }
    while (cpu->int_depth &&
           cpu->r[R_SP] >= cpu->int_sp[cpu->int_depth - 1]) {
        cpu->sb = cpu->int_sb[cpu->int_depth - 1];   /* FR.SB back */
        cpu->int_depth--;
        if (cpu->int_is_fiq[cpu->int_depth])
            cpu->fiq_depth--;
        else if (cpu->irq_depth)
            cpu->irq_depth--;
    }
    cpu->in_fiq = cpu->fiq_depth ? 1 : 0;
    cpu->in_irq = cpu->irq_depth ? 1 : 0;
    return 5;
}

uint32_t unsp_op_reti(unsp_t *cpu)
{
    cpu->r[R_SR] = pop(cpu, R_SP);
    cpu->r[R_PC] = pop(cpu, R_SP);
    if (!cpu->int_active) {
        cpu->in_fiq = cpu->in_irq = 0;
        return 8;
    }
    if (cpu->int_depth) {
        cpu->sb = cpu->int_sb[cpu->int_depth - 1];   /* FR.SB back */
        cpu->int_depth--;
        if (cpu->int_is_fiq[cpu->int_depth]) {
            if (cpu->fiq_depth) cpu->fiq_depth--;
        } else if (cpu->irq_depth) {
            cpu->irq_depth--;
        }
    } else {
        cpu->fiq_depth = cpu->irq_depth = 0;
    }
    cpu->in_fiq = cpu->fiq_depth ? 1 : 0;
    cpu->in_irq = cpu->irq_depth ? 1 : 0;
    return 8;
}

uint32_t unsp_op_call_imm(unsp_t *cpu, uint16_t op)
{
    uint16_t target = unsp_read(cpu, cpu->r[R_PC]);
    uint16_t sr;
    cpu->r[R_PC] = (uint16_t)(cpu->r[R_PC] + 1);
    push(cpu, cpu->r[R_PC], R_SP);
    push(cpu, cpu->r[R_SR], R_SP);
    cpu->r[R_PC] = target;
    sr = (uint16_t)(cpu->r[R_SR] & 0xFFC0u);
    cpu->r[R_SR] = (uint16_t)(sr | (op & 0x3F));
    return 9;
}

uint32_t unsp_op_goto_imm(unsp_t *cpu, uint16_t op)
{
    uint16_t target = unsp_read(cpu, cpu->r[R_PC]);
    uint16_t sr;
    cpu->r[R_PC] = (uint16_t)(cpu->r[R_PC] + 1);
    cpu->r[R_PC] = target;
    sr = (uint16_t)(cpu->r[R_SR] & 0xFFC0u);
    cpu->r[R_SR] = (uint16_t)(sr | (op & 0x3F));
    return 5;
}

uint32_t unsp_op_goto_mr(unsp_t *cpu)
{
    uint16_t target = cpu->r[3];
    uint16_t sr;
    cpu->r[R_PC] = target;
    sr = (uint16_t)(cpu->r[R_SR] & 0xFFC0u);
    cpu->r[R_SR] = (uint16_t)(sr | (cpu->r[4] & 0x3F));
    return 5;
}

static uint32_t execute(unsp_t *cpu, uint16_t op)
{
    int op0 = (op >> 12) & 15;
    int opa = (op >> 9) & 7;
    int op1 = (op >> 6) & 7;
    int opn = (op >> 3) & 7;
    int opb = op & 7;
    uint32_t r0, r1 = 0, r2 = 0;

    if (op == 0x9A90)                     /* retf: pop sr, pc */
        return unsp_op_retf(cpu);
    if (op == 0x9A98)                     /* reti */
        return unsp_op_reti(cpu);

    if (op0 == 0xF) {
        int grp = (op >> 6) & 7;
        if (grp == 1 && (op & 0xF3C0u) == 0xF040u)           /* call imm16 */
            return unsp_op_call_imm(cpu, op);
        if (grp == 2 && (op & 0xFFC0u) == 0xFE80u)           /* goto imm16 */
            return unsp_op_goto_imm(cpu, op);
        if (grp == 3 && (op & 0xFFC0u) == 0xFEC0u)            /* goto mr */
            return unsp_op_goto_mr(cpu);
        switch (grp) {
        case 0: return do_mul(cpu, op, 0);                    /* MUL us */
        case 2: case 3: return do_muls(cpu, op, 0);          /* MULS us */
        case 6: case 7: return do_muls(cpu, op, 1);          /* MULS ss */
        case 4: return do_mul(cpu, op, 1);                    /* MUL ss */
        case 5: {
            int low = op & 0x7F;
            if (low == 0x40) { cpu->r[R_SR] &= (uint16_t)~(UNSP_N | UNSP_Z); return 3; }
            if (low == 0x44) { cpu->fir_mov = 1; return 3; }
            if (low == 0x45) { cpu->fir_mov = 0; return 3; }
            if (low == 0x48) { cpu->enable_irq = 0; return 3; }
            if (low == 0x49) { cpu->enable_irq = 1; return 3; }
            if (low == 0x4C) { cpu->enable_fiq = 0; return 3; }
            if (low == 0x4E) { cpu->enable_fiq = 1; return 3; }
            return 3;                                         /* nop / break */
        }
        default: return 3;
        }
    }

    if (op0 < 15 && opa == 7 && op1 < 2) {                    /* relative jumps */
        int imm = op & 0x3F;
        uint16_t pc;
        if (!jump_condition(cpu, op0))
            return 2;
        pc = (op1 == 0) ? (uint16_t)(cpu->r[R_PC] + imm)
                        : (uint16_t)(cpu->r[R_PC] - imm);
        cpu->r[R_PC] = pc;
        return 4;
    }

    {
        int lower = (op1 << 4) | op0;
        if (lower == 0x2D) {                                  /* push Rx,Ry */
            int cnt = opn, reg = opa;
            while (cnt--) {
                push(cpu, cpu->r[reg], opb);
                reg--;
            }
            return (uint32_t)(4 + 2 * opn);
        }
        if (lower == 0x29) {                                  /* pop Rx,Ry */
            int cnt = opn, reg = opa;
            while (cnt--) {
                reg++;
                cpu->r[reg] = pop(cpu, opb);
            }
            return (uint32_t)(4 + 2 * opn);
        }
    }

    r0 = cpu->r[opa];
    switch (op1) {
    case 0x00:                                                /* [bp+imm6] */
        r2 = (uint16_t)(cpu->r[R_BP] + (op & 0x3F));
        if (op0 != 0x0D) r1 = unsp_read(cpu, (uint16_t)r2);
        break;
    case 0x01:                                                /* imm6 */
        r1 = (uint32_t)(op & 0x3F);
        break;
    case 0x03: {                                              /* indirect */
        int lsb = opn & 3;
        uint16_t base;
        if (opn & 4) {                                        /* ds: prefixed */
            uint16_t ds = (uint16_t)((cpu->r[R_SR] >> 10) & 0x3F);
            base = (uint16_t)(cpu->r[opb]);
            r2 = ((uint32_t)ds << 16) | base;
        } else {
            base = cpu->r[opb];
            r2 = base;
        }
        if (lsb == 1) {
            if (op0 != 0x0D) r1 = unsp_read(cpu, (uint16_t)r2);
            cpu->r[opb] = (uint16_t)(base - 1);
        } else if (lsb == 2) {
            if (op0 != 0x0D) r1 = unsp_read(cpu, (uint16_t)r2);
            cpu->r[opb] = (uint16_t)(base + 1);
        } else if (lsb == 3) {
            cpu->r[opb] = (uint16_t)(base + 1);
            r2 = (opn & 4) ? (((uint32_t)((cpu->r[R_SR] >> 10) & 0x3F) << 16) |
                              cpu->r[opb]) : cpu->r[opb];
            if (op0 != 0x0D) r1 = unsp_read(cpu, (uint16_t)r2);
        } else {
            if (op0 != 0x0D) r1 = unsp_read(cpu, (uint16_t)r2);
        }
        break;
    }
    case 0x04:
        if (opn == 0x00) {                                    /* register */
            r1 = cpu->r[opb];
        } else if (opn == 0x01) {                             /* imm16 */
            r0 = cpu->r[opb];
            r1 = unsp_read(cpu, cpu->r[R_PC]);
            cpu->r[R_PC] = (uint16_t)(cpu->r[R_PC] + 1);
        } else if (opn == 0x02) {                             /* [imm16] */
            r0 = cpu->r[opb];
            r2 = unsp_read(cpu, cpu->r[R_PC]);
            cpu->r[R_PC] = (uint16_t)(cpu->r[R_PC] + 1);
            if (op0 != 0x0D) r1 = unsp_read(cpu, (uint16_t)r2);
        } else if (opn == 0x03) {                             /* [imm16] = r */
            r1 = r0;
            r0 = cpu->r[opb];
            r2 = unsp_read(cpu, cpu->r[R_PC]);
            cpu->r[R_PC] = (uint16_t)(cpu->r[R_PC] + 1);
            if (op0 == 0x0D) {
                unsp_write(cpu, (uint16_t)r2, (uint16_t)r0);
                return 7;
            }
        } else {                                              /* asr family */
            uint32_t shift = (cpu->r[opb] << 4) | cpu->sb;
            if (shift & 0x80000u) shift |= 0xF00000u;
            shift >>= (opn - 3);
            cpu->sb = shift & 0x0F;
            r1 = (shift >> 4) & UNSP_MASK;
        }
        break;
    case 0x05:                                                /* lsl / lsr */
        if (opn & 4) {
            uint32_t shift = ((cpu->r[opb] << 4) | cpu->sb) >> (opn - 3);
            cpu->sb = shift & 0x0F;
            r1 = (shift >> 4) & UNSP_MASK;
        } else {
            uint32_t shift = ((cpu->sb << 16) | cpu->r[opb]) << (opn + 1);
            cpu->sb = (shift >> 16) & 0x0F;
            r1 = shift & UNSP_MASK;
        }
        break;
    case 0x06: {                                              /* rol / ror */
        uint32_t shift = (((cpu->sb << 16) | cpu->r[opb]) << 4) | cpu->sb;
        if (opn & 4) {
            shift >>= (opn - 3);
            cpu->sb = shift & 0x0F;
        } else {
            shift <<= (opn + 1);
            cpu->sb = (shift >> 20) & 0x0F;
        }
        r1 = (shift >> 4) & UNSP_MASK;
        break;
    }
    case 0x07:                                                /* direct 6-bit */
        r2 = (uint32_t)(op & 0x3F);
        r1 = unsp_read(cpu, (uint16_t)r2);
        break;
    default:
        break;
    }

    if (op0 == 0x0D) {                                        /* store */
        unsp_write(cpu, (uint16_t)r2, (uint16_t)r0);
        return 5;
    }

    {
        int flags = (opa != 7);
        uint32_t res = 0;
        int write = 1;
        switch (op0) {
        case 0x00:
            res = r0 + r1;
            if (flags) update_nzsc(cpu, res, (uint16_t)r0, (uint16_t)r1);
            break;
        case 0x01: {
            uint32_t c = (cpu->r[R_SR] & UNSP_C) ? 1u : 0u;
            res = r0 + r1 + c;
            if (flags) update_nzsc(cpu, res, (uint16_t)r0, (uint16_t)r1);
            break;
        }
        case 0x02:
            res = r0 + (uint16_t)~r1 + 1u;
            if (flags) update_nzsc(cpu, res, (uint16_t)r0, (uint16_t)~r1);
            break;
        case 0x03: {
            uint32_t c = (cpu->r[R_SR] & UNSP_C) ? 1u : 0u;
            res = r0 + (uint16_t)~r1 + c;
            if (flags) update_nzsc(cpu, res, (uint16_t)r0, (uint16_t)~r1);
            break;
        }
        case 0x04:
            res = r0 + (uint16_t)~r1 + 1u;
            if (flags) update_nzsc(cpu, res, (uint16_t)r0, (uint16_t)~r1);
            write = 0;
            break;
        case 0x06:
            res = (uint32_t)(-(int32_t)r1);
            if (flags) update_nz(cpu, res);
            break;
        case 0x08:
            res = r0 ^ r1;
            if (flags) update_nz(cpu, res);
            break;
        case 0x09:
            res = r1;
            if (flags && cpu->ld_sets_flags) update_nz(cpu, res);
            break;
        case 0x0A:
            res = r0 | r1;
            if (flags) update_nz(cpu, res);
            break;
        case 0x0B:
            res = r0 & r1;
            if (flags) update_nz(cpu, res);
            break;
        case 0x0C:
            res = r0 & r1;
            if (flags) update_nz(cpu, res);
            write = 0;
            break;
        default:
            write = 0;
            break;
        }
        if (write) {
            if (op1 == 0x04 && opn == 0x03)
                unsp_write(cpu, (uint16_t)r2, (uint16_t)res);
            else
                cpu->r[opa] = (uint16_t)res;
        }
    }
    return 3;
}

/* ---------------- dynarec 准备：指令直方图 ----------------
 * NC3_JIT_HIST=1 时统计 (op0,op1) 分布，用来决定 x86-64 发射器先覆盖哪些 opcode
 * （JIT 只发射热子集，其余 opcode 结束基本块并回落到解释器，见改造计划 §35）。
 * 关掉时只是一次全局变量读取，可忽略。 */
int unsp_hist_enabled = 0;
uint32_t unsp_hist[16][8];
uint32_t unsp_hist_op[65536];      /* 精确到 16 位 opcode 的计数（挑 JIT 热子集用） */

uint32_t unsp_step(unsp_t *cpu)
{
    uint16_t lpc = cpu->r[R_PC];
    uint16_t op = unsp_read(cpu, lpc);
    uint32_t cycles;

    if (unsp_hist_enabled) {
        unsp_hist[(op >> 12) & 15][(op >> 6) & 7]++;
        unsp_hist_op[op]++;
    }
    cpu->r[R_PC] = (uint16_t)(lpc + 1);
    cycles = execute(cpu, op);
    cpu->cicount += cycles;
    if (cpu->trace)
        cpu->trace(cpu->trace_ctx, lpc, op);
    return cycles;
}

uint32_t unsp_run_until(unsp_t *cpu, uint16_t stop_pc, uint32_t budget)
{
    uint32_t start = cpu->cicount;
    while (cpu->r[R_PC] != stop_pc) {
        if (cpu->cicount - start > budget)
            break;
        unsp_step(cpu);
    }
    return cpu->cicount - start;
}

static void take_interrupt(unsp_t *cpu, int index)
{
    /* index & 15, NOT & 10: this was written with decimal 10 (0b1010), which
     * zeroed bit 0 and made every odd vector alias its even neighbour - the
     * TimerA FIQ (index 1) ran the UART IRQ7 handler, IRQ0 (index 3) ran the
     * BREAK handler, and so on. */
    uint16_t vector = cpu->vec_area[index & 15];
    int is_fiq = (index == 1);

    /* A FIQ may preempt an IRQ handler; nothing may nest inside a FIQ.  An IRQ
     * is blocked while any handler (FIQ or IRQ) is in service. */
    if (is_fiq) {
        if (!cpu->enable_fiq || cpu->fiq_depth)
            return;
        cpu->fiq_depth++;
    } else {
        if (!cpu->enable_irq || cpu->irq_depth || cpu->fiq_depth)
            return;
        cpu->irq_depth++;
    }
    if (cpu->int_depth < UNSP_INT_MAX) {
        cpu->int_is_fiq[cpu->int_depth] = (uint8_t)is_fiq;
        cpu->int_sp[cpu->int_depth] = cpu->r[R_SP];
        cpu->int_sb[cpu->int_depth] = cpu->sb;   /* FR.SB, saved by hardware */
        cpu->int_depth++;
    }
    cpu->int_active = 1;
    cpu->in_fiq = cpu->fiq_depth ? 1 : 0;
    cpu->in_irq = cpu->irq_depth ? 1 : 0;
    push(cpu, cpu->r[R_PC], R_SP);
    push(cpu, cpu->r[R_SR], R_SP);
    cpu->r[R_PC] = vector;
    /* NB: FIR_MOV is *not* touched here.  It is a plain CPU flag that only the
     * FIR_MOV ON/OFF instructions change, and it makes every `MR = [Rx]*[Ry]`
     * inner product shift its input buffer afterwards.  061.dat clears it once
     * at startup (0xC41F: fir_mov off) and its A1600 kernel contains four such
     * MULS instructions (0xBA9A/0xBAB0/0xBAF3/0xBB1D) that must run with the
     * flag *clear* - setting it on every interrupt entry silently shifted the
     * decoder's filter history and produced a completely different waveform
     * (frame 0 came out FFFF 0000 0007 FFFD ... instead of FFFF 0004 FFF3
     * FFF1 ...). */
}

void unsp_request_fiq(unsp_t *cpu)
{
    cpu->fiq_pending = 1;
    take_interrupt(cpu, 1);
}

void unsp_request_irq(unsp_t *cpu)
{
    cpu->irq_pending = 1;
    take_interrupt(cpu, 3);          /* generic IRQ0 slot; peripherals use unsp_interrupt() */
}

void unsp_interrupt(unsp_t *cpu, int index)
{
    take_interrupt(cpu, index);
}

