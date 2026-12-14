# NC3000 参考模拟器核心（GPL）

本目录 vendored 了一份 **NC3000 参考模拟器核心**，用于在 Boxes 中提供 NC3000 支持。
它不是本项目原创代码，**整条代码链都是 GPL**，引入本仓库意味着 Boxes 作为衍生作品
必须以 GPL-3.0 开源发布（App Store 分发与 GPL 的兼容性请自行评估）。

## 来源与许可证

| 组件 | 上游 | commit | 许可证 |
|---|---|---|---|
| NC3000 核心 (`src_nc3000/`) | [yao90s/WQX-NC3000-Emulator](https://github.com/yao90s/WQX-NC3000-Emulator) | `3865a5fd30bd11d186a8940e5b8891f24ca65bb3` | GPL-3.0（`LICENSE.GPL-3.0.txt`） |
| SPCE061A 语音 DSP (`spce061a/`) | [yao90s/WQX-SPCE061-Emulator](https://github.com/yao90s/WQX-SPCE061-Emulator) | `0298359fcdef9aac5b6a64c0494ebf7b11fae6e2` | GPL-2.0-or-later（`SPCE061A-LICENSE.GPL-2.0.txt`） |

上游内核基于 [wangyu-/NC2000](https://github.com/wangyu-/NC2000)（GPL-3.0），本项目按
GPL-3.0 发布。为在 macOS/clang 与 Xcode 下编译，vendored 源码已就地应用少量工具链兼容性补丁：
- 去掉 `w65c02.h` 外层的 `extern "C"` 包裹（消除 C/C++ linkage 冲突）；
- 把 `CLoad/CStore` 声明提到文件作用域（仍是 `extern "C"`，与 `mem.cpp` 定义一致）；
- `spce061a/emu/firmware_stub.c`：无 `061.dat` 时的全 0 固件符号占位（不提供发音）。

除此之外逻辑与上游一致，`tools/build_nc3000_ref.sh` 只负责编译。

## 结构与裁剪

- `src_nc3000/`：6502 核心（ansi/w65c02*）、内存/IO/NOR/NAND/键盘/显示、headless 测试台。
- `spce061a/`：凌阳 µ'nSP DSP 核心与 NC3000 通信模型（Firmware 需用户自备 `061.dat`）。
- 已剔除上游的 `toolchain/`、`resource/`（侧边图标 BMP）、`docs/`、`testdata/`、
  `ref/` 等非运行必需内容，以及所有 ROM/固件二进制。

## 复现实验

```bash
# 在 macOS 上构建 headless CLI（输出默认 /tmp/nc3000_ref_headless）
bash tools/build_nc3000_ref.sh /tmp/nc3000_ref_headless

# 准备 ROM（路径前缀 <dir>/nc3000.nor|.nand|.nand0），061.dat 缺失时用 stub DSP
ln -s /abs/path/nc3000.nor  /tmp/roms/nc3000.nor
ln -s /abs/path/nc3000.nand /tmp/roms/nc3000.nand
python3 -c "open('/tmp/roms/nc3000.nand0','wb').write(b'\xff'*(64*528))"

/tmp/nc3000_ref_headless /tmp/roms/nc3000 --ms 1000 --dump-lcd /tmp/lcd.bmp
```

实测（真机 dump，1 秒）：2967698 条指令、BRK/INT 仅 2 次、LCD 输出真实中文菜单
（458 个非白像素），确认参考核心可作为 NC3000 模拟的可运行基座。

## Boxes 桥接 API

`nc3000_bridge.h/.cpp` 把参考核心包成与 `nc1020.h` 同形状的 C++ API：

```cpp
wqx::nc3000::NC3000Config cfg;
cfg.nor_path  = ".../nc3000.nor";
cfg.nand_path = ".../nc3000.nand";
cfg.nand0_path = "";   // 可空：核心自动补 64 页全 FF
wqx::nc3000::Initialize(cfg);
for (int i = 0; i < 16; ++i) wqx::nc3000::RunTimeSlice(1, false);
uint8_t lcd[3200];                 // 必须 >= 3200：灰阶模式(2bpp)写 3200 字节
wqx::nc3000::CopyLcdBuffer(lcd);   // 常规 1bpp 写前 1600 字节；LWWQXLCDView 按 1bpp 消费前 1600
```

按键：`SetKeyMatrix(row, col, down)`（0..7 行 / 0..15 列）。存档：`LoadState/SaveStateAtomic`。

Boxes 专用改动：`src_nc3000/flash_overlay.{h,cpp}` 跟踪固件对 NOR bank / NAND page / info block 的写入，
只把脏页写入 `<状态文件>.flash` 差异文件（原子写）。启动时主固件 dump 保持只读，再把差异层叠加上去；
因此用户在机器内下载的内容可以跨退出保留，而 ROM 池中的导入固件不会被 `save_flash()` 覆盖。
`LoadState()` 会同时恢复对应快照的差异文件。
桥接层自带 `lcd_buf`/`window` 等宿主全局与 SDL shim，因此核心**不依赖 SDL2**，
可在 iOS target 中直接编译。

```bash
# 同时构建 headless CLI 和桥接冒烟测试
bash tools/build_nc3000_ref.sh /tmp/nc3000_headless /tmp/nc3000_bridge_test
/tmp/nc3000_bridge_test <nor> <nand> <nand0> 1000 /tmp/bridge.pgm
```

实测：桥接测试输出的 LCD 与参考 headless **逐字节一致**（458 个非白像素）。
