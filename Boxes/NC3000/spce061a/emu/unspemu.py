"""A small u'nSP (SPCE061A) interpreter.

Semantics follow MAME's unsp CPU core (unsp_other.cpp / unsp_fxxx.cpp /
unsp_jumps.cpp, GPL-2.0+, Segher Boessenkool / Ryan Holtz / David Haywood) and,
where MAME leaves them unimplemented (the MULS inner-product instruction), the
SPCE061A programming manual.
"""

from __future__ import annotations

MASK = 0xFFFF

N, Z, S, C = 0x0200, 0x0100, 0x0080, 0x0040      # SR bits 9..6


class UnSP:
    """Registers: 0=sp 1=r1 2=r2 3=r3 4=r4 5=bp 6=sr 7=pc."""

    def __init__(self, rom: bytes, base: int = 0x8200, ram_words: int = 0x800):
        self.base = base
        self.rom = rom
        self.ram = [0] * ram_words
        self.r = [0] * 8
        self.sb = 0
        self.fir_mov = 0
        self.io_read = {}
        self.io_write = {}
        self.trace = []
        self.tracing = False
        self.halted = False

    # ---------------------------------------------------------------- memory
    def read(self, addr: int) -> int:
        addr &= MASK
        if addr < len(self.ram):
            return self.ram[addr]
        if 0x7000 <= addr <= 0x7FFF:
            return self.io_read.get(addr, lambda a: 0)(addr)
        if self.base <= addr < self.base + len(self.rom) // 2:
            i = (addr - self.base) * 2
            return self.rom[i] | (self.rom[i + 1] << 8)
        return 0

    def write(self, addr: int, value: int) -> None:
        addr &= MASK
        value &= MASK
        if addr < len(self.ram):
            self.ram[addr] = value
        elif 0x7000 <= addr <= 0x7FFF:
            fn = self.io_write.get(addr)
            if fn:
                fn(addr, value)
        # ROM writes are ignored (no flash programming in the emulator)

    # ---------------------------------------------------------------- helpers
    @property
    def pc(self) -> int:
        return self.r[7]

    @pc.setter
    def pc(self, value: int) -> None:
        self.r[7] = value & MASK

    @property
    def sr(self) -> int:
        return self.r[6]

    @sr.setter
    def sr(self, value: int) -> None:
        self.r[6] = value & MASK

    def push(self, value: int, reg: int) -> None:
        self.write(self.r[reg], value)
        self.r[reg] = (self.r[reg] - 1) & MASK

    def pop(self, reg: int) -> int:
        self.r[reg] = (self.r[reg] + 1) & MASK
        return self.read(self.r[reg])

    def _nzsc(self, value: int, r0: int, r1: int) -> None:
        sr = self.sr & ~(N | Z | S | C)
        if (value >> 16) & 1 != (r0 ^ r1) >> 15 & 1:
            sr |= S
        if value & 0x8000:
            sr |= N
        if value & 0xFFFF == 0:
            sr |= Z
        if value & 0x10000:
            sr |= C
        self.sr = sr

    def _nz(self, value: int) -> None:
        sr = self.sr & ~(N | Z)
        if value & 0x8000:
            sr |= N
        if value & 0xFFFF == 0:
            sr |= Z
        self.sr = sr

    def _reg_read_indirect(self, opn: int, opb: int) -> int:
        """Effective address for the indirect forms, with post/pre-modify."""
        r = self.r
        if opn & 4:                      # ds: prefixed
            ds = (self.sr >> 10) & 0x3F
            base = (ds << 16) | r[opb]
        else:
            base = r[opb]
        lsb = opn & 3
        if lsb == 1:
            r[opb] = (r[opb] - 1) & MASK
        elif lsb == 2:
            r[opb] = (r[opb] + 1) & MASK
        elif lsb == 3:
            r[opb] = (r[opb] + 1) & MASK
            if opn & 4:
                base = ((self.sr >> 10) & 0x3F) << 16 | r[opb]
            else:
                base = r[opb]
        return base & 0xFFFFFF

    # ------------------------------------------------------------- execution
    def step(self) -> None:
        lpc = self.pc
        op = self.read(lpc)
        self.pc = (lpc + 1) & MASK
        if self.tracing:
            self.trace.append((lpc, op))
        self.execute(op)

    def execute(self, op: int) -> None:
        op0 = (op >> 12) & 15
        opa = (op >> 9) & 7
        op1 = (op >> 6) & 7
        opn = (op >> 3) & 7
        opb = op & 7

        if op == 0x9A90:                      # retf
            self.sr = self.pop(0)
            self.pc = self.pop(0)
            return
        if op == 0x9A98:                      # reti
            self.sr = self.pop(0)
            self.pc = self.pop(0)
            return
        if op0 == 0xF:
            self._fxxx(op, op0, opa, op1, opn, opb)
            return
        if op0 < 15 and opa == 7 and op1 < 2:  # relative jumps
            imm = op & 0x3F
            if self._jump_condition(op0):
                target = self.pc + imm if op1 == 0 else self.pc - imm
                self.pc = target & MASK
            return
        self._remaining(op, op0, opa, op1, opn, opb)

    def _jump_condition(self, op0: int) -> bool:
        """Condition code of a 1-word jump (MAME unsp_jumps.cpp)."""
        sr = self.sr
        if op0 == 0:
            return not (sr & C)
        if op0 == 1:
            return bool(sr & C)
        if op0 == 2:
            return not (sr & S)
        if op0 == 3:
            return bool(sr & S)
        if op0 == 4:
            return not (sr & Z)
        if op0 == 5:
            return bool(sr & Z)
        if op0 == 6:
            return not (sr & N)
        if op0 == 7:
            return bool(sr & N)
        if op0 == 8:
            return (sr & (Z | C)) != C
        if op0 == 9:
            return (sr & (Z | C)) == C
        if op0 == 10:
            return bool(sr & (Z | S))
        if op0 == 11:
            return not (sr & (Z | S))
        if op0 == 12:
            return bool(sr & N) == bool(sr & S)
        if op0 == 13:
            return bool(sr & N) != bool(sr & S)
        if op0 == 14:
            return True
        return False

    # --------------------------------------------------------------- opcodes
    def _remaining(self, op: int, op0: int, opa: int, op1: int,
                   opn: int, opb: int) -> None:
        lower = (op1 << 4) | op0
        if lower == 0x2D:                      # push Rx,Ry
            r0, r1 = opn, opa
            while r0:
                r0 -= 1
                self.push(self.r[r1], opb)
                r1 -= 1
            return
        if lower == 0x29:                      # pop Rx,Ry
            r0, r1 = opn, opa
            while r0:
                r0 -= 1
                self.r[r1 + 1] = self.pop(opb)
                r1 += 1
            return

        r0 = self.r[opa]
        r1 = 0
        r2 = 0
        if op1 == 0x00:                        # [bp+imm6]
            r2 = (self.r[5] + (op & 0x3F)) & MASK
            if op0 != 0x0D:
                r1 = self.read(r2)
        elif op1 == 0x01:                      # imm6
            r1 = op & 0x3F
        elif op1 == 0x03:                      # indirect
            r2 = self._reg_read_indirect(opn, opb)
            if op0 != 0x0D:
                r1 = self.read(r2)
        elif op1 == 0x04:
            if opn == 0x00:                    # register
                r1 = self.r[opb]
            elif opn == 0x01:                  # imm16
                r0 = self.r[opb]
                r1 = self.read(self.pc)
                self.pc = (self.pc + 1) & MASK
            elif opn == 0x02:                  # [imm16]
                r0 = self.r[opb]
                r2 = self.read(self.pc)
                self.pc = (self.pc + 1) & MASK
                if op0 != 0x0D:
                    r1 = self.read(r2)
            elif opn == 0x03:                  # [imm16] = r
                r1 = r0
                r0 = self.r[opb]
                r2 = self.read(self.pc)
                self.pc = (self.pc + 1) & MASK
                if op0 == 0x0D:
                    self.write(r2, r0)
                    return
            else:                              # shifted (asr family)
                shift = (self.r[opb] << 4) | self.sb
                if shift & 0x80000:
                    shift |= 0xF00000
                shift >>= opn - 3
                self.sb = shift & 0x0F
                r1 = (shift >> 4) & MASK
        elif op1 == 0x05:                      # lsl / lsr
            if opn & 4:
                shift = ((self.r[opb] << 4) | self.sb) >> (opn - 3)
                self.sb = shift & 0x0F
                r1 = (shift >> 4) & MASK
            else:
                shift = ((self.sb << 16) | self.r[opb]) << (opn + 1)
                self.sb = (shift >> 16) & 0x0F
                r1 = shift & MASK
        elif op1 == 0x06:                      # rol / ror
            shift = (((self.sb << 16) | self.r[opb]) << 4) | self.sb
            if opn & 4:
                shift >>= opn - 3
                self.sb = shift & 0x0F
            else:
                shift <<= opn + 1
                self.sb = (shift >> 20) & 0x0F
            r1 = (shift >> 4) & MASK
        elif op1 == 0x07:                      # direct 6-bit address
            r2 = op & 0x3F
            r1 = self.read(r2)

        do_store = (op0 == 0x0D)
        res = self._alu(op0, r0, r1, r2, opa, do_store)
        if do_store:
            self.write(r2, r0)
            return
        if res is not None:
            if op1 == 0x04 and opn == 0x03:
                self.write(r2, res)
            else:
                self.r[opa] = res & MASK

    def _alu(self, op0: int, r0: int, r1: int, r2: int, opa: int,
             store: bool):
        flags = (opa != 7)
        if op0 == 0x00:
            res = r0 + r1
            if flags:
                self._nzsc(res, r0, r1)
            return res
        if op0 == 0x01:
            c = 1 if self.sr & C else 0
            res = r0 + r1 + c
            if flags:
                self._nzsc(res, r0, r1)
            return res
        if op0 == 0x02:
            res = r0 + ((~r1) & MASK) + 1
            if flags:
                self._nzsc(res, r0, (~r1) & MASK)
            return res
        if op0 == 0x03:
            c = 1 if self.sr & C else 0
            res = r0 + ((~r1) & MASK) + c
            if flags:
                self._nzsc(res, r0, (~r1) & MASK)
            return res
        if op0 == 0x04:                        # cmp
            res = r0 + ((~r1) & MASK) + 1
            if flags:
                self._nzsc(res, r0, (~r1) & MASK)
            return None
        if op0 == 0x06:                        # neg
            res = (-r1) & 0x1FFFF
            if flags:
                self._nz(res)
            return res
        if op0 == 0x08:
            res = r0 ^ r1
            if flags:
                self._nz(res)
            return res
        if op0 == 0x09:
            res = r1
            if flags:
                self._nz(res)
            return res
        if op0 == 0x0A:
            res = r0 | r1
            if flags:
                self._nz(res)
            return res
        if op0 == 0x0B:
            res = r0 & r1
            if flags:
                self._nz(res)
            return res
        if op0 == 0x0C:                        # test
            res = r0 & r1
            if flags:
                self._nz(res)
            return None
        if op0 == 0x0D:                        # store
            return None
        return None

    # ------------------------------------------------------------- F group
    def _fxxx(self, op: int, op0: int, opa: int, op1: int, opn: int,
              opb: int) -> None:
        grp = (op & 0x01C0) >> 6
        if grp == 1:
            if (op & 0xF3C0) == 0xF040:        # call imm16
                target = self.read(self.pc)
                self.pc = (self.pc + 1) & MASK
                self.push(self.pc, 0)
                self.push(self.sr, 0)
                self.pc = target
                self.sr = (self.sr & 0xFFC0) | (op & 0x3F)
                return
            return
        if grp == 2:
            if (op & 0xFFC0) == 0xFE80:        # goto imm16
                target = self.read(self.pc)
                self.pc = (self.pc + 1) & MASK
                self.pc = target
                self.sr = (self.sr & 0xFFC0) | (op & 0x3F)
                return
            self._muls(op, ss=False)          # MULS us (Rd unsigned x Rs signed)
            return
        if grp == 3:
            if (op & 0xFFC0) == 0xFEC0:        # goto mr
                addr = self.r[3]
                seg = self.r[4] & 0x3F
                self.pc = addr
                self.sr = (self.sr & 0xFFC0) | seg
                return
            self._muls(op, ss=False)          # MULS us (Rd unsigned x Rs signed)
            return
        if grp == 4:
            self._mul(op, ss=True)
            return
        if grp == 5:
            low = op & 0x7F
            if low == 0x40:
                self.sr &= ~(0x0200 | 0x0100)          # int off
                return
            if low == 0x44:
                self.fir_mov = 1
                return
            if low == 0x45:
                self.fir_mov = 0
                return
            if low == 0x48:                            # irq off
                return
            if low == 0x49:                            # irq on
                return
            if low in (0x60, 0x68, 0x70, 0x78):        # break
                return
            if low in (0x65, 0x6D, 0x75, 0x7D):        # nop
                return
            return
        if grp in (6, 7):
            self._muls(op, ss=True)           # MULS ss
            return
        # grp 0: MUL us
        self._mul(op, ss=False)

    def _mul(self, op: int, ss: bool) -> None:
        opa = (op >> 9) & 7
        opb = op & 7
        a, b = self.r[opa], self.r[opb]
        if ss:
            sa = a - 0x10000 if a & 0x8000 else a
            sb = b - 0x10000 if b & 0x8000 else b
            res = sa * sb
        else:                                  # us: Rd unsigned, Rs signed
            sb = b - 0x10000 if b & 0x8000 else b
            res = a * sb
        res &= 0xFFFFFFFF
        self.r[4] = (res >> 16) & MASK
        self.r[3] = res & MASK

    def _muls(self, op: int, ss: bool) -> None:
        """MR = [Rd]*[Rs]{,us|ss}{,n} -- n-tap inner product (manual 3.3.6).

        `ss` picks the signedness of the *first* operand, matching MAME's
        implemented `MUL us` (Rd unsigned, Rs signed) and the C model's
        do_muls().  Groups 2/3 are the `us` encodings, 6/7 the `ss` ones; the
        NC3000 firmware uses 312 `us` and 493 `ss` MULS.
        """
        rd = (op >> 9) & 7
        rs = op & 7
        size = (op & 0x0078) >> 3          # bits 6..3 = number of terms
        if size == 0:
            size = 16
        a, b = self.r[rd], self.r[rs]
        total = 0
        for i in range(size):
            x = self.read((a + i) & MASK)
            y = self.read((b + i) & MASK)
            if ss and (x & 0x8000):
                x -= 0x10000
            if y & 0x8000:
                y -= 0x10000
            total += x * y
        total &= 0xFFFFFFFF
        self.r[4] = (total >> 16) & MASK
        self.r[3] = total & MASK
        # the pointers walk over the arrays after the operation
        self.r[rd] = (self.r[rd] + size) & MASK
        self.r[rs] = (self.r[rs] + size) & MASK
        if self.fir_mov:
            # MAME: mem[i] = mem[i-1], i.e. the window shifts *up*
            vals = [self.read((a + i) & MASK) for i in range(size)]
            for i in range(size - 1, 0, -1):
                self.write((a + i) & MASK, vals[i - 1])

    # ------------------------------------------------------------------ run
    def run(self, max_steps: int = 2_000_000, stop_pc=None, on_step=None):
        steps = 0
        while steps < max_steps:
            if stop_pc is not None and self.pc in stop_pc:
                return ("stop_pc", steps)
            if on_step and on_step(self, steps):
                return ("hook", steps)
            self.step()
            steps += 1
        return ("max_steps", steps)
