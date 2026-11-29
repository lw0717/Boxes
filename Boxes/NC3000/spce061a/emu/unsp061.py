"""SPCE061A SoC model in Python: u'nSP core + the peripherals 061.dat touches.

The CPU core comes from ``unspemu.py`` (semantics verified against 061.dat's
A1600 decoder).  The peripherals, interrupt controller and port model are a
1:1 port of the C emulator this project already shipped
(``emu/spce061a.c`` + ``emu/unsp.c``), which was validated on the real
firmware.  It exists so the NC3000 side of the link can be exercised without a
C toolchain.

状态（2026-09-26 排查）：这个 Python 模型目前**没有被任何脚本或工具使用**
（`tools/unspdis.py` 只用 `unspcore.py` 那个反汇编器），而且比 C 模型落后三处
宿主侧能力：没有 `unsp_t.ld_sets_flags`、没有 `spce_t.khz_on`（可选 1 kHz 时基）、
没有 `unsp_t.rd_trace`。CPU 语义已同步（含 MULS 的 us/ss 区分与 FIR_MOV 的移位方向）。

Register/bit meanings follow "SPCE040A/060A/061A Programming Guide v1.2"
（该手册正文已导出到 `out/061_programming_guide.txt`）。
"""

from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from unspemu import UnSP, MASK, N, Z, S, C          # noqa: E402

# ---------------------------------------------------------------- INT bits
INT_FIQ_PWM = 0x8000
INT_IRQ0_PWM = 0x4000
INT_FIQ_TMA = 0x2000
INT_IRQ1_TMA = 0x1000
INT_FIQ_TMB = 0x0800
INT_IRQ2_TMB = 0x0400
INT_IRQ3_EXT2 = 0x0200
INT_IRQ3_EXT1 = 0x0100
INT_IRQ3_KEY = 0x0080
INT_IRQ4_1KHZ = 0x0010

IRQ_ENABLE_MASK = (INT_IRQ0_PWM | INT_IRQ1_TMA | INT_IRQ2_TMB |
                   INT_IRQ3_EXT1 | INT_IRQ3_EXT2 | INT_IRQ3_KEY |
                   INT_IRQ4_1KHZ | 0x00E0 | 0x000F)

# (Fosc/div, fixed Hz) for the timer clock selectors (guide section 6.2);
# div 0 with hz 0 means "constant 0" (timer stopped).
SRC_A = [(2, 0), (4, 0), (0, 2048000), (0, 1024000), (0, 4), (0, 2), (0, 0), (0, 0)]
SRC_B = [(0, 2048), (0, 1024), (0, 256), (0, 0), (0, 4), (0, 2), (0, 0), (0, 0)]
SRC_C = [(2, 0), (256, 0), (0, 32768), (0, 8192), (0, 4096), (0, 1), (0, 0), (0, 0)]

AUDIO_RING = 8192


class Core(UnSP):
    """u'nSP with the SPCE061A interrupt bookkeeping of the C core."""

    def __init__(self, rom: bytes, base: int):
        super().__init__(rom, base)
        self.enable_fiq = 0
        self.enable_irq = 0
        self.in_fiq = 0
        self.in_irq = 0
        self.int_depth = 0
        self.fiq_depth = 0
        self.irq_depth = 0
        self.int_active = 0
        self.int_is_fiq: list[int] = []
        self.int_sp: list[int] = []
        self.vec_area = [0] * 11
        self.fiq_entries = 0
        self.irq_entries = 0
        self.cycles = 0

    # -- interrupt entry / exit ------------------------------------------
    def take_interrupt(self, index: int) -> bool:
        """Port of take_interrupt() in unsp.c; index: 1=FIQ, 2=RESET, 3..10=IRQ0..7."""
        is_fiq = (index == 1)
        if is_fiq:
            if not self.enable_fiq or self.fiq_depth:
                return False
            self.fiq_depth += 1
            self.fiq_entries += 1
        else:
            if not self.enable_irq or self.irq_depth or self.fiq_depth:
                return False
            self.irq_depth += 1
            self.irq_entries += 1
        self.int_is_fiq.append(1 if is_fiq else 0)
        self.int_sp.append(self.r[0])
        self.int_depth += 1
        self.int_active = 1
        self.in_fiq = 1 if self.fiq_depth else 0
        self.in_irq = 1 if self.irq_depth else 0
        self.push(self.pc, 0)
        self.push(self.sr, 0)
        self.pc = self.vec_area[index & 15] & MASK
        return True

    def _release(self, reti: bool) -> None:
        if not self.int_active:
            self.in_fiq = self.in_irq = 0
            return
        if reti:
            if self.int_depth:
                self.int_depth -= 1
                if self.int_is_fiq.pop():
                    self.fiq_depth = max(0, self.fiq_depth - 1)
                else:
                    self.irq_depth = max(0, self.irq_depth - 1)
            else:
                self.fiq_depth = self.irq_depth = 0
        else:
            # A RETF that returns from a *subroutine inside* an ISR must not
            # release the level; release only once the stack is back where the
            # interrupt found it (this is what the C core does).
            while self.int_depth and self.r[0] >= self.int_sp[-1]:
                was_fiq = self.int_is_fiq.pop()
                self.int_sp.pop()
                self.int_depth -= 1
                if was_fiq:
                    self.fiq_depth = max(0, self.fiq_depth - 1)
                elif self.irq_depth:
                    self.irq_depth -= 1
        self.in_fiq = 1 if self.fiq_depth else 0
        self.in_irq = 1 if self.irq_depth else 0

    def execute(self, op: int) -> None:
        if op == 0x9A90:                      # retf
            super().execute(op)
            self.cycles += 5
            self._release(False)
            return
        if op == 0x9A98:                      # reti
            super().execute(op)
            self.cycles += 8
            self._release(True)
            return
        super().execute(op)
        self.cycles += 3


class SPCE061A:
    """SoC: core + ports, timers, interrupts, UART, DAC/ADC, audio ring."""

    def __init__(self, rom: bytes, base: int = 0x8000, fosc: int = 49152000):
        self.cpu = Core(rom, base)
        self.fosc = fosc
        self.cpu.io_read = {}
        self.cpu.io_write = {}
        self._hook_ports()
        self.cpu.io_read.update({
            0x7000: lambda a: self._port_read(0),
            0x7001: lambda a: self.port_a_buffer,
            0x7002: lambda a: self.port_a_dir,
            0x7003: lambda a: self.port_a_attrib,
            0x7004: lambda a: self._port_read(0),
            0x7005: lambda a: self._port_read(1),
            0x7006: lambda a: self.port_b_buffer,
            0x7007: lambda a: self.port_b_dir,
            0x7008: lambda a: self.port_b_attrib,
            0x7009: lambda a: self.port_feedback,
            0x700A: lambda a: self.timer_a_count,
            0x700C: lambda a: self.timer_b_count,
            0x7010: lambda a: self.int_ctrl,
            0x7014: lambda a: self.adc_value,
            0x7022: lambda a: self._uart_cmd2_read(),
            0x7023: lambda a: self._uart_data_read(),
            0x702B: lambda a: self.adc_mux,
            0x702C: lambda a: self.adc_value,
            0x702D: lambda a: self.int_mask,
        })
        self.cpu.io_write.update({
            0x7000: lambda a, v: self._port_write(0, v),
            0x7001: lambda a, v: self._port_write(1, v),
            0x7002: lambda a, v: setattr(self, 'port_a_dir', v & MASK),
            0x7003: lambda a, v: setattr(self, 'port_a_attrib', v & MASK),
            0x7005: lambda a, v: self._port_write(1, v),
            0x7006: lambda a, v: self._port_write(1, v),
            0x7007: lambda a, v: setattr(self, 'port_b_dir', v & MASK),
            0x7008: lambda a, v: setattr(self, 'port_b_attrib', v & MASK),
            0x7009: lambda a, v: setattr(self, 'port_feedback', v & MASK),
            0x700A: lambda a, v: self._timer_a_data(v),
            0x700B: lambda a, v: setattr(self, 'timer_a_ctrl', v & MASK),
            0x700C: lambda a, v: self._timer_b_data(v),
            0x700D: lambda a, v: setattr(self, 'timer_b_ctrl', v & MASK),
            0x700E: lambda a, v: None,
            0x700F: lambda a, v: None,
            0x7010: lambda a, v: setattr(self, 'int_ctrl', v & MASK),
            0x7011: lambda a, v: self._int_clear(v),
            0x7012: lambda a, v: setattr(self, 'watchdog_reload', self.cpu.cycles),
            0x7013: lambda a, v: self._system_clock(v),
            0x7014: lambda a, v: setattr(self, 'adc_value', v & MASK),
            0x7015: lambda a, v: setattr(self, 'adc_ctrl', v & MASK),
            0x7016: lambda a, v: self._dac(v),
            0x7017: lambda a, v: self._dac(v),
            0x7021: lambda a, v: setattr(self, 'uart_cmd1', v & MASK),
            0x7022: lambda a, v: setattr(self, 'uart_cmd2', v & MASK),
            0x7023: lambda a, v: self._uart_data_write(v),
            0x7024: lambda a, v: self._set_baud_lo(v),
            0x7025: lambda a, v: self._set_baud_hi(v),
            0x702A: lambda a, v: setattr(self, 'dac_ctrl', v & MASK),
            0x702B: lambda a, v: setattr(self, 'adc_mux', v & MASK),
            0x702D: lambda a, v: setattr(self, 'int_mask', v & MASK),
        })
        self.load_vectors()

    # ------------------------------------------------------------ vectors
    def load_vectors(self) -> None:
        """0xFFF5..0xFFFF is not in the dump; the firmware keeps the same 11
        words at 0xFC00 (BREAK, FIQ, RESET, IRQ0..IRQ7)."""
        self.cpu.vec_area = [self.cpu.read(0xFC00 + i) for i in range(11)]

    # -------------------------------------------------------------- state
    def _hook_ports(self):
        self.port_a_dir = self.port_a_attrib = self.port_a_data = 0
        self.port_a_buffer = 0
        self.port_b_dir = self.port_b_attrib = self.port_b_data = 0
        self.port_b_buffer = self.port_feedback = 0
        self.port_a_ext = self.port_b_ext = 0
        self.int_ctrl = self.int_mask = self.int_flags = 0
        self.timer_a_data = self.timer_a_ctrl = self.timer_a_count = 0
        self.timer_b_data = self.timer_b_ctrl = self.timer_b_count = 0
        self.timer_frac = self.timer_frac_b = 0
        self.cpu_div = 1
        self.system_clock = self.watchdog_reload = 0
        self.dac1 = self.dac2 = self.dac_ctrl = 0
        self.adc_ctrl = self.adc_mux = self.adc_value = 0
        self.uart_cmd1 = self.uart_cmd2 = 0
        self.uart_baud_lo = self.uart_baud_hi = 0
        self.uart_baud_now = 0
        self.uart_rx_fifo = bytearray()
        self.uart_rx_drops = 0
        self.audio: list[int] = []
        self.audio_dropped = 0
        self.dac_writes = 0
        self.uart_tx = None                     # host callback: chip -> host

    # --------------------------------------------------------------- ports
    def _port_read(self, which: int) -> int:
        if which == 0:
            return ((self.port_a_data & self.port_a_dir) |
                    (self.port_a_ext & ~self.port_a_dir)) & MASK
        return ((self.port_b_data & self.port_b_dir) |
                (self.port_b_ext & ~self.port_b_dir)) & MASK

    def _port_write(self, which: int, value: int) -> None:
        value &= MASK
        if which == 0:
            self.port_a_data = value
            self.port_a_buffer = value
        else:
            self.port_b_data = value
            self.port_b_buffer = (value & self.port_b_dir) | (self.port_b_ext & ~self.port_b_dir)

    # Host-visible pin helpers (the NC3000 side of the link).
    def port_b_out(self) -> int:
        """Level the 061 drives on port B (its own output pins)."""
        return self.port_b_data & self.port_b_dir

    def set_host_levels(self, b_levels: int) -> None:
        """Levels the host drives onto the 061's input pins (e.g. IOB2)."""
        self.port_b_ext = b_levels & MASK
        self.port_b_buffer = (self.port_b_data & self.port_b_dir) | \
                             (self.port_b_ext & ~self.port_b_dir)

    # --------------------------------------------------------------- timer
    def _timer_a_data(self, value: int) -> None:
        self.timer_a_data = value & MASK
        self.timer_a_count = value & MASK

    def _timer_b_data(self, value: int) -> None:
        self.timer_b_data = value & MASK
        self.timer_b_count = value & MASK

    def _system_clock(self, value: int) -> None:
        self.system_clock = value & MASK
        div = {0: 1, 1: 2, 2: 4, 3: 8, 4: 16, 5: 32, 6: 64}.get((value >> 4) & 7, 128)
        self.cpu_div = div

    def _src_step(self, sel, div: int) -> int:
        fosc = self.fosc or 49152000
        d, hz = sel
        num = fosc // d if d else hz
        if not num:
            return 0
        # (num / fosc) * div, scaled by 1<<16
        return (((num << 20) * div) // fosc) >> 4

    def tick(self, cycles: int) -> None:
        div = self.cpu_div or 1
        if (self.timer_a_ctrl & 7) != 6:
            step = self._src_step(SRC_A[self.timer_a_ctrl & 7], div)
            if ((self.timer_a_ctrl >> 3) & 7) != 6:
                b = self._src_step(SRC_B[(self.timer_a_ctrl >> 3) & 7], div)
                if b and b < step:
                    step = b
            self.timer_frac += cycles * step
            ticks = self.timer_frac >> 16
            self.timer_frac &= 0xFFFF
            if ticks:
                period = 0x10000 - (self.timer_a_count & MASK)
                if ticks >= period:
                    self.timer_a_count = (self.timer_a_data + (ticks - period)) & MASK
                    self.int_flags |= INT_FIQ_TMA | INT_IRQ1_TMA
                    if self.int_ctrl & INT_FIQ_TMA:
                        self.cpu.take_interrupt(1)
                    elif self.int_ctrl & INT_IRQ1_TMA:
                        self.cpu.take_interrupt(3 + 1)
                else:
                    self.timer_a_count = (self.timer_a_count + ticks) & MASK
        if (self.timer_b_ctrl & 7) != 6:
            step = self._src_step(SRC_C[self.timer_b_ctrl & 7], div)
            self.timer_frac_b += cycles * step
            ticks = self.timer_frac_b >> 16
            self.timer_frac_b &= 0xFFFF
            if ticks:
                period = 0x10000 - (self.timer_b_count & MASK)
                if ticks >= period:
                    self.timer_b_count = (self.timer_b_data + (ticks - period)) & MASK
                    self.int_flags |= INT_IRQ2_TMB | INT_FIQ_TMB
                    if self.int_ctrl & INT_IRQ2_TMB:
                        self.cpu.take_interrupt(3 + 2)
                else:
                    self.timer_b_count = (self.timer_b_count + ticks) & MASK

    def fire_audio(self) -> None:
        """Host-paced audio clock: re-arm TimerA and raise its FIQ once."""
        self.timer_a_count = self.timer_a_data
        self.int_flags |= INT_FIQ_TMA
        self.cpu.take_interrupt(1)

    def sample_rate(self) -> int:
        if not self.timer_a_ctrl or (self.timer_a_ctrl & 7) == 6:
            return 0
        period = 0x10000 - self.timer_a_data
        if not period:
            return 0
        clk = (self.fosc // 2) if self.fosc else 24576000
        return clk // period

    def _int_clear(self, value: int) -> None:
        self.int_flags &= ~(value & MASK)

    # ----------------------------------------------------------------- DAC
    def _dac(self, value: int) -> None:
        value &= MASK
        self.dac2 = value
        self.dac1 = value
        self.dac_writes += 1
        if len(self.audio) < AUDIO_RING:
            self.audio.append(value - 0x8000)
        else:
            self.audio_dropped += 1

    # ---------------------------------------------------------------- UART
    def _uart_cmd2_read(self) -> int:
        rdy = 0x0080 if self.uart_rx_fifo else 0
        return 0x0040 | rdy          # b6 TxRDY always set (transmitter is instant)

    def _uart_data_read(self) -> int:
        if self.uart_rx_fifo:
            return self.uart_rx_fifo.pop(0)
        return 0

    def _uart_data_write(self, value: int) -> None:
        if self.uart_tx:
            self.uart_tx(value & 0xFF)
        if (self.uart_cmd1 & 0x0040) and self.cpu.enable_irq:
            self.cpu.take_interrupt(3 + 7)

    def _set_baud_lo(self, value: int) -> None:
        self.uart_baud_lo = value & MASK
        self.uart_baud_now = self.uart_baud()

    def _set_baud_hi(self, value: int) -> None:
        self.uart_baud_hi = value & MASK
        self.uart_baud_now = self.uart_baud()

    def uart_baud(self) -> int:
        scale = (self.uart_baud_lo | ((self.uart_baud_hi & 0x1F) << 8)) or 0
        fosc = self.fosc or 24576000
        if not scale:
            return 0
        return (fosc // 4) // scale if fosc >= 30000000 else (fosc // 2) // scale

    def uart_rx(self, byte: int) -> None:
        """Host -> chip."""
        if len(self.uart_rx_fifo) >= 64:
            self.uart_rx_drops += 1
            return
        self.uart_rx_fifo.append(byte & 0xFF)
        if (self.uart_cmd1 & 0x0080) and self.cpu.enable_irq:
            self.cpu.take_interrupt(3 + 7)

    def poll_irq(self) -> None:
        """Level-driven UART IRQ: keep requesting while RxRDY is set."""
        if self.uart_rx_fifo and (self.uart_cmd1 & 0x0080) and self.cpu.enable_irq:
            self.cpu.take_interrupt(3 + 7)

    # --------------------------------------------------------------- run
    def step(self) -> None:
        before = self.cpu.cycles
        self.cpu.step()
        self.tick(max(3, self.cpu.cycles - before))

    def run(self, steps: int) -> int:
        for _ in range(steps):
            self.step()
        return steps

    def run_until(self, pred, max_steps: int = 2_000_000) -> bool:
        for _ in range(max_steps):
            if pred():
                return True
            self.step()
        return False

    def reset(self, entry: int = 0xCB9F) -> None:
        self.cpu.r = [0] * 8
        self.cpu.ram = [0] * len(self.cpu.ram)
        self.cpu.sb = 0
        self.cpu.fir_mov = 0
        self.cpu.enable_fiq = self.cpu.enable_irq = 0
        self.cpu.int_depth = self.cpu.fiq_depth = self.cpu.irq_depth = 0
        self.cpu.int_is_fiq.clear()
        self.cpu.int_sp.clear()
        self.cpu.int_active = 0
        self.cpu.pc = entry


def load_rom(path: str) -> bytes:
    """061.dat is word-addressed with word index = file offset/2 and covers
    word addresses 0x8000..0xFFFF (base 0x8000 with the full image)."""
    with open(path, 'rb') as f:
        return f.read()
