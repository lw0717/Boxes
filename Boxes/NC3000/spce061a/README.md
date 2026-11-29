# SPCE061A（µ'nSP）模拟器

独立的 **SPCE061A** 模拟器：µ'nSP CPU 核心 + 外设模型（TimerA/B 与 FIQ、UART IRQ7、
端口、DAC/ADC、中断控制器），**直接把真机固件（`061.dat`）跑在上面**，并带 A1600 / MS01
语音解码播放器和一批主机侧工装。把它接到自己的 6502 机器上，就能用**真机协议**驱动一颗
"虚拟 061"。

> 本仓库原来是[文曲星 NC3000 模拟器](https://github.com/yao90s/WQX-NC3000-Emulator)项目的一部分，
> 2026-09-28 拆出来独立维护。
> NC3000 那边把本仓库取到 `spce061a/` 子目录使用：
> `git clone <本仓库> spce061a`，或 `git submodule add <本仓库> spce061a`。

## 目录

| | |
|---|---|
| `emu/` | µ'nSP 核心（`unsp.c/.h`）+ SPCE061A 外设（`spce061a.c/.h`）+ 各平台宿主程序（A1600 / MS01 播放器、STM32 入口）|
| `host/` | 主机侧工装：协议模型 `nc3000_dsp.c`、一致性自检、逐字节探针（`dsp_selftest` / `wd_probe` / `wire_replay`）、S200 工装 |
| `rom/` | **放你自己的** `061.dat`（见下，本仓库不附带）|
| `ref/` | 参考资料：MAME 的 unSP 内核源码、厂商 demo 里挑出来的样本 |
| `testdata/` | 参考样本（`.a16`、WAV）|
| `docs/` | `SPCE061A模拟器_代码解析.md`、`SPCE061A模拟器_使用指南.md`、`NC3000-061协议对照.md`，以及早期分析报告与**人工标注版反汇编**（`docs/archive/early_061/`）|
| `tools/` | `unspdis.py`（反汇编）、`mk_fw_c.js`（固件转 C 数组）、`rom061.js` |
| `toolchain/tcc/` | 可选的小型 C 编译器（用来编 `host/` 里的探针）|

## 快速上手

### 0）准备固件（本仓库不含任何 ROM / 固件）

SPCE061A 的固件是凌阳（Sunplus）的版权物，请用你自己机器 dump 出来的 `061.dat`（64 KB）。
先把它转成模拟器要的 C 数组，否则 `emu/firmware_061.c` 不存在、编不过：

```powershell
node tools\mk_fw_c.js rom\061.dat emu\firmware_061.c firmware_061
```

NC3000 用户还可以顺手把 NAND 里那份升级包（`sysdir/升级061.bin`，去交织之后）也生成一份：

```powershell
node tools\mk_fw_c.js out\升级061_denand.bin host\firmware_061_nand.c firmware_061_nand
```

### 1）编译（任意 C99 编译器都行，下面是仓库自带 TCC 的写法）

```powershell
$tcc = ".\toolchain\tcc\tcc.exe"

# ① 协议一致性自检（22 项）+ 音频回归
& $tcc -O2 -I emu -o build\nc3000_conformance.exe host\nc3000_dsp.c `
       host\nc3000_conformance.c emu\spce061a.c emu\unsp.c emu\firmware_061.c
.\build\nc3000_conformance.exe testdata\t09_a.a16 build\c3000_t09a.wav

# ② A1600 命令行播放器（黑盒跑 a1600 映像）
& $tcc -O2 -I emu -o build\a1600play.exe emu\main_linux.c emu\unsp.c emu\a1600.c emu\a1600_image.c

# ③ MS01 音乐播放器：模拟器跑真机固件，按主控时序喂乐谱
& $tcc -O2 -I emu -I host -o build\ms01play.exe emu\main_linux_ms01.c `
       host\nc3000_dsp.c emu\spce061a.c emu\unsp.c emu\firmware_061.c host\firmware_061_nand.c
.\build\ms01play.exe 1 out\音乐1.wav                    # 原机第 1 首，整曲
.\build\ms01play.exe 1 out\音乐1_8s.wav -t 8            # 只取前 8 秒
.\build\ms01play.exe 1 out\音乐1_nand.wav -fw nand      # 换 NAND 里的 升级061.bin
```

### 2）调试探针（`host/`，编法见各文件头注释）

```powershell
# 不经过 6502，直接把命令喂给 061 固件；能看回包/喂狗/PC 热点
& $tcc -DREF_FW -I emu -I host -o build\wd_probe.exe host\nc3000_dsp.c host\wd_probe.c `
       emu\spce061a.c emu\unsp.c emu\firmware_061.c
.\build\wd_probe.exe BB0A CC0F
```

## 已验证的结论（摘要）

* **真机协议对得上**：链路握手 `BB 0A → BB FA`、停止 `AA 00 → AA 00`、`AA 03` 按状态应答、
  `AA 01/02` 无应答——主控侧和 061 侧两边一致（22 项自检全过）。
* **单词发音**走 `0x99 0x21`（S600）+ `0x11 len payload` 包；**音乐**走 `0x99 0x00`（MS01）；
  音量 `0x44`（0..15）、速度 `0x55`（表 06/09/0C/0F/12）。
* **A1600 端到端流式回归**：解码输出与参考 WAV 相关系数 **1.0000**。
* **MS01 音乐跑真机固件**：按主控时序把原机 `/midi/音乐N.mid` 喂进去，引擎自己合成，
  整曲 28.21 s 与旧 SDK 方案的输出**逐样本一致**。
* **硬件行为**：`P_Watchdog_Clear`、`P_SystemClock`（含 sleep / 唤醒时钟）等寄存器的语义按
  凌阳官方编程手册实现；`CC 0F` 这类命令在"复位后第一条"和"主循环里"会走不同分支，
  复现真机行为（见 `docs/SPCE061A模拟器_代码解析.md`）。

## 许可

µ'nSP CPU 核心（`emu/unsp.c`）是 **MAME** 里那份 SunPlus µ'nSP 实现的移植
（Segher Boessenkool、Ryan Holtz、David Haywood，GPL-2.0+），参考源码放在 `ref/mame_unsp/`。
其余部分同样以 **GPL-2.0-or-later** 发布，见 `LICENSE`。
