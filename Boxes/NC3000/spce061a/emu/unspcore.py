"""unSP (u'nSP) instruction decoder, following MAME's unsp disassembler logic.

Reference: MAME src/devices/cpu/unsp/unspdasm*.cpp (GPL-2.0+,
Segher Boessenkool / David Haywood). Base class = ISA 1.0 (SPCE061A family).
"""

REGS = ["sp", "r1", "r2", "r3", "r4", "bp", "sr", "pc"]

ALU_OP_START = [
    "%s += ", "%s += ", "%s -= ", "%s -= ", "cmp %s, ", "<BAD>", "%s = - ", "<BAD>",
    "%s ^= ", "%s = ", "%s |= ", "%s &= ", "test %s, ", "store", "<BAD>", "<BAD>",
]

ALU_OP3 = [
    "%s + ", "%s + ", "%s - ", "%s - ", "cmp %s, ", "<BAD>", "-", "<BAD>",
    "%s ^ ", "", "%s | ", "%s & ", "test %s, ", "store", "<BAD>", "<BAD>",
]

JUMPS = [
    "jb", "jae", "jge", "jl", "jne", "je", "jpl", "jmi",
    "jbe", "ja", "jle", "jg", "jvc", "jvs", "jmp", "<inv>",
]

FORMS = ["[%s]", "[%s--]", "[%s++]", "[++%s]"]

BITOPS = ["tstb", "setb", "clrb", "invb"]
LSFT = ["asr", "asror", "lsl", "lslor", "lsr", "lsror", "rol", "ror"]
SIGNMODES = ["uu", "us", "su?", "ss"]


class Decode:
    """Result of decoding one instruction word."""

    __slots__ = ("text", "length", "kind", "target", "bad")

    def __init__(self, text, length=1, kind="other", target=None, bad=False):
        self.text = text
        self.length = length
        self.kind = kind          # call/jump/branch/ret/other
        self.target = target      # absolute word address for control flow
        self.bad = bad


def _alu_start(op0, opA):
    s = ALU_OP_START[op0]
    return s % REGS[opA] if "%s" in s else s


def _alu_op3(op0, opB):
    s = ALU_OP3[op0]
    return s % REGS[opB] if "%s" in s else s


def _alu_end(op0):
    return ", carry" if op0 in (1, 3) else ""


def _indirect(opN, opB):
    prefix = "ds:" if opN & 4 else ""
    return prefix + (FORMS[opN & 3] % REGS[opB])


def _mul_text(op):
    rs = op & 0x0007
    srd = (op & 0x0100) >> 8
    rd = (op & 0x0E00) >> 9
    srs = (op & 0x1000) >> 12
    sign = (srd << 1) | srs
    return f"MR = {REGS[rd]}*{REGS[rs]}, {SIGNMODES[sign]}"


def _muls_text(op):
    rs = op & 0x0007
    size = (op & 0x0078) >> 3
    srd = (op & 0x0100) >> 8
    rd = (op & 0x0E00) >> 9
    srs = (op & 0x1000) >> 12
    sign = (srd << 1) | srs
    if size == 0:
        size = 16
    return f"MR = [{REGS[rd]}]*[{REGS[rs]}], {SIGNMODES[sign]}, {size}"


def decode(op, ximm, pc=0, iso=10):
    """Decode one 16-bit word (+ next word for 2-word instructions)."""
    if op == 0x0000 or op == 0xFFFF:
        return Decode("--", 1, "invalid", bad=True)

    op0 = (op >> 12) & 0xF
    if op0 == 0xF:
        return _fxxx(op, ximm, iso)

    opA = (op >> 9) & 7
    op1 = (op >> 6) & 7

    if op0 < 15 and opA == 7 and op1 < 2:
        return _jumps(op, pc)

    if op0 == 0xE:
        return _exxx(op, ximm, iso)

    return _remaining(op, ximm, iso)


def _jumps(op, pc):
    op0 = (op >> 12) & 15
    op1 = (op >> 6) & 7
    imm = op & 0x3F
    if op1 == 0:
        target = pc + 1 + imm
    else:
        target = pc + 1 - imm
    kind = "jmp" if op0 == 14 else "branch"
    return Decode(f"{JUMPS[op0]} 0x{target:04X}", 1, kind, target)


def _remaining(op, ximm, iso):
    op0 = (op >> 12) & 0xF
    opA = (op >> 9) & 7
    op1 = (op >> 6) & 7
    opN = (op >> 3) & 7
    opB = op & 7
    opimm = op & 0x3F
    key = (op1 << 4) | op0

    if key in (0x05, 0x15, 0x25, 0x35, 0x45, 0x55, 0x65, 0x75,
               0x85, 0x95, 0xa5, 0xb5, 0xc5, 0xd5,
               0x07, 0x17, 0x27, 0x37, 0x47, 0x57, 0x67, 0x77,
               0x87, 0x97, 0xa7, 0xb7, 0xc7, 0xd7,
               0x1d, 0x5d, 0x6d,
               0x20, 0x21, 0x22, 0x23, 0x24, 0x26, 0x28, 0x2a, 0x2b, 0x2c):
        return Decode("<BAD>", 1, "bad", bad=True)

    # ALU, base + displacement
    if key in (0x00, 0x01, 0x02, 0x03, 0x04, 0x06, 0x08, 0x09, 0x0a, 0x0b, 0x0c):
        return Decode(f"{_alu_start(op0, opA)}[bp+0x{opimm:02X}]{_alu_end(op0)}")
    if key == 0x0d:
        return Decode(f"[bp+0x{opimm:02X}] = {REGS[opA]}")

    # ALU, 6-bit immediate
    if key in (0x10, 0x11, 0x12, 0x13, 0x14, 0x16, 0x18, 0x19, 0x1a, 0x1b, 0x1c):
        return Decode(f"{_alu_start(op0, opA)}0x{opimm:02X}{_alu_end(op0)}")

    # pop / retf / reti
    if key == 0x29:
        if op == 0x9A90:
            return Decode("retf", 1, "ret")
        if op == 0x9A98:
            return Decode("reti", 1, "ret")
        if opA + 1 < 8 and opA + opN < 8:
            return Decode(f"pop {REGS[opA + 1]}, {REGS[opA + opN]} from [{REGS[opB]}]")
        return Decode("<BAD>", 1, "bad", bad=True)

    # push
    if key == 0x2d:
        if opA + 1 >= opN and opA < opN + 7:
            return Decode(f"push {REGS[opA + 1 - opN]}, {REGS[opA]} to [{REGS[opB]}]")
        return Decode("<BAD>", 1, "bad", bad=True)

    # ALU, indirect memory
    if key in (0x30, 0x31, 0x32, 0x33, 0x34, 0x36, 0x38, 0x39, 0x3a, 0x3b, 0x3c):
        return Decode(f"{_alu_start(op0, opA)}{_indirect(opN, opB)}{_alu_end(op0)}")
    if key == 0x3d:
        return Decode(f"{_indirect(opN, opB)} = {REGS[opA]}")

    if key in (0x40, 0x41, 0x42, 0x43, 0x44, 0x46, 0x48, 0x49, 0x4a, 0x4b, 0x4c):
        if opN == 0:
            return Decode(f"{_alu_start(op0, opA)}{REGS[opB]}{_alu_end(op0)}")
        if opN == 1:
            if (op0 in (4, 12, 6) and opA != opB):
                return Decode("<BAD>", 2, "bad", bad=True)
            prefix = "" if op0 in (4, 12) else f"{REGS[opA]} = "
            return Decode(f"{prefix}{_alu_op3(op0, opB)}0x{ximm:04X}{_alu_end(op0)}", 2)
        if opN == 2:
            if (op0 in (4, 12, 6) and opA != opB):
                return Decode("<BAD>", 2, "bad", bad=True)
            prefix = "" if op0 in (4, 12) else f"{REGS[opA]} = "
            return Decode(f"{prefix}{_alu_op3(op0, opB)}[0x{ximm:04X}]{_alu_end(op0)}", 2)
        if opN == 3:
            if op0 in (4, 12):
                return Decode("<BAD>", 2, "bad", bad=True)
            if op0 in (6, 9) and opA != opB:
                return Decode("<BAD>", 2, "bad", bad=True)
            return Decode(
                f"[0x{ximm:04X}] = {_alu_op3(op0, opB)}{REGS[opA]}{_alu_end(op0)}", 2)
        return Decode(f"{_alu_start(op0, opA)}{REGS[opB]} asr {(opN & 3) + 1}{_alu_end(op0)}")

    if key == 0x4d:
        if opN == 3:
            if opA != opB:
                return Decode("<BAD>", 2, "bad", bad=True)
            return Decode(f"[0x{ximm:04X}] = {REGS[opB]}", 2)
        return Decode("<BAD>", 1, "bad", bad=True)

    if key in (0x50, 0x51, 0x52, 0x53, 0x54, 0x56, 0x58, 0x59, 0x5a, 0x5b, 0x5c):
        sh = "lsl" if (opN & 4) == 0 else "lsr"
        return Decode(f"{_alu_start(op0, opA)}{REGS[opB]} {sh} {(opN & 3) + 1}{_alu_end(op0)}")

    if key in (0x60, 0x61, 0x62, 0x63, 0x64, 0x66, 0x68, 0x69, 0x6a, 0x6b, 0x6c):
        sh = "rol" if (opN & 4) == 0 else "ror"
        return Decode(f"{_alu_start(op0, opA)}{REGS[opB]} {sh} {(opN & 3) + 1}{_alu_end(op0)}")

    if key in (0x70, 0x71, 0x72, 0x73, 0x74, 0x76, 0x78, 0x79, 0x7a, 0x7b, 0x7c):
        return Decode(f"{_alu_start(op0, opA)}[0x{opimm:02X}]{_alu_end(op0)}")
    if key == 0x7d:
        return Decode(f"[0x{opimm:02X}] = {REGS[opA]}")

    return Decode("<UNHANDLED>", 1, "bad", bad=True)


def _exxx(op, ximm, iso):
    if iso >= 12:
        if (op & 0xF1C8) == 0xE000:
            bitop = (op & 0x0030) >> 4
            rd = (op & 0x0E00) >> 9
            rs = op & 0x0007
            return Decode(f"{BITOPS[bitop]} {REGS[rd]},{REGS[rs]}")
        if (op & 0xF1C0) == 0xE040:
            bitop = (op & 0x0030) >> 4
            rd = (op & 0x0E00) >> 9
            return Decode(f"{BITOPS[bitop]} {REGS[rd]},{(op & 0x000F)}")
        if (op & 0xF1C0) == 0xE180:
            bitop = (op & 0x0030) >> 4
            rd = (op & 0x0E00) >> 9
            return Decode(f"{BITOPS[bitop]} [{REGS[rd]}],{(op & 0x000F)}")
        if (op & 0xF1C0) == 0xE1C0:
            bitop = (op & 0x0030) >> 4
            rd = (op & 0x0E00) >> 9
            return Decode(f"{BITOPS[bitop]} ds:[{REGS[rd]}],{(op & 0x000F)}")
        if (op & 0xF1C8) == 0xE100:
            bitop = (op & 0x0030) >> 4
            rd = (op & 0x0E00) >> 9
            rs = op & 0x0007
            return Decode(f"{BITOPS[bitop]} [{REGS[rd]}],{REGS[rs]}")
        if (op & 0xF1C8) == 0xE140:
            bitop = (op & 0x0030) >> 4
            rd = (op & 0x0E00) >> 9
            rs = op & 0x0007
            return Decode(f"{BITOPS[bitop]} ds:[{REGS[rd]}],{REGS[rs]}")
        if (op & 0xF1F8) == 0xE008:
            return Decode(_mul_text(op))
        if (op & 0xF180) == 0xE080:
            return Decode(_muls_text(op))
        if (op & 0xF188) == 0xE108:
            rd = (op & 0x0E00) >> 9
            shift = (op & 0x0070) >> 4
            rs = op & 0x0007
            return Decode(f"{REGS[rd]} = {REGS[rd]} {LSFT[shift]} {REGS[rs]}")
    return Decode("<E-UNK>", 1, "bad", bad=True)


def _fxxx(op, ximm, iso):
    grp = (op & 0x01C0) >> 6
    if grp == 0:
        return _fxxx_000(op, iso)
    if grp == 1:
        if (op & 0xF3C0) == 0xF040:
            return Decode(f"call 0x{(op & 0x3F) << 16 | ximm:04X}", 2, "call",
                          ((op & 0x3F) << 16) | ximm)
        return Decode("<DUNNO>", 1, "bad", bad=True)
    if grp == 2:
        if (op & 0xFFC0) == 0xFE80:
            return Decode(f"goto 0x{(op & 0x3F) << 16 | ximm:04X}", 2, "jmp",
                          ((op & 0x3F) << 16) | ximm)
        return Decode(_muls_text(op))
    if grp == 3:
        if (op & 0xFFC0) == 0xFEC0 and iso >= 12:
            return Decode("goto mr", 1, "jmp", "mr")
        return Decode(_muls_text(op))
    if grp == 4:
        if (op & 0xF1F8) == 0xF108:
            return Decode(_mul_text(op))
        return Decode("<DUNNO>", 1, "bad", bad=True)
    if grp == 5:
        return _fxxx_101(op, iso)
    if grp == 6:
        return Decode(_muls_text(op))
    return Decode(_muls_text(op))


def _fxxx_000(op, iso):
    if (op & 0xFFC0) == 0xFE00 and iso >= 12:
        return Decode(f"ds = {(op & 0x3F):02X}")
    if (op & 0xF1F8) == 0xF020 and iso >= 12:
        return Decode(f"{REGS[op & 7]} = ds")
    if (op & 0xF1F8) == 0xF028 and iso >= 12:
        return Decode(f"ds = {REGS[op & 7]}")
    if (op & 0xF1F8) == 0xF030 and iso >= 12:
        return Decode(f"{REGS[op & 7]} = fr")
    if (op & 0xF1F8) == 0xF038 and iso >= 12:
        return Decode(f"fr = {REGS[op & 7]}")
    return Decode(_mul_text(op))


_INT_TABLE = {
    0x40: "int off", 0x41: "int irq", 0x42: "int fiq", 0x43: "int fiq,irq",
    0x44: "fir_mov on", 0x45: "fir_mov off",
    0x48: "irq off", 0x49: "irq on", 0x4c: "fiq off", 0x4e: "fiq on",
}

_BREAK = {0x60, 0x68, 0x70, 0x78}
_NOP = {0x65, 0x6d, 0x75, 0x7d}

_ISO12_TABLE = {
    0x44: "fir_mov on", 0x45: "fir_mov off",
    0x46: "fraction off", 0x47: "fraction on",
    0x4a: "secbank off", 0x4b: "secbank on",
    0x4d: "irqnest off", 0x4f: "irqnest on",
    0x60: "call mr", 0x68: "call mr", 0x70: "call mr", 0x78: "call mr",
    0x61: "call mr", 0x69: "call mr", 0x71: "call mr", 0x79: "call mr",
    0x62: "divs mr, r2", 0x6a: "divs mr, r2", 0x72: "divs mr, r2", 0x7a: "divs mr, r2",
    0x63: "divq mr, r2", 0x6b: "divq mr, r2", 0x73: "divq mr, r2", 0x7b: "divq mr, r2",
    0x64: "r2 = exp r4", 0x6c: "r2 = exp r4", 0x74: "r2 = exp r4", 0x7c: "r2 = exp r4",
}


def _fxxx_101(op, iso):
    low = op & 0x7F
    if iso >= 12 and low in _ISO12_TABLE:
        return Decode(_ISO12_TABLE[low])
    if low in _INT_TABLE:
        return Decode(_INT_TABLE[low])
    if low in _BREAK:
        return Decode("break", 1, "ret")
    if low in _NOP:
        return Decode("nop")
    return Decode("<UNDEFINED>", 1, "bad", bad=True)
