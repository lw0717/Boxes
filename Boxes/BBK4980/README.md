# BBK4980 — vendored gam4980 参考核心

本目录 vendored 步步高 A 系列（4980/4988）电子词典的 libretro 参考核心 `gam4980`，
用于在 Boxes 中新增「步步高 朗文 4980」机型。对应调研见
`docs/BBK4980_模拟器可行性调研.md`。

## 来源

| 项 | 内容 |
|---|---|
| 上游（原始） | https://codeberg.org/iyzsong/gam4980 （作者 无云 / iyzsong） |
| 本副本取自 | https://github.com/ThisBoringWorld/gam4980 的 `main` 分支 |
| 固定 commit | `eeaa531b55e7127ab4b5e0bdc5ceba686df59c6a` |
| 许可证 | GPL-3.0-or-later，全文见 `COPYING` |
| vendored 日期 | 2026-12-19 |

`main` 分支相对原始 `master` 增加了 `SWAP_LCD_WIDTH_HEIGHT` 选项与
`gam4980_key_pressed_input_min_interval` 选项；本副本保留这些改动并固定上述 commit，
不跟随上游更新。若后续升级，需重新核对许可与改动来源。

## 文件

| 文件 | 说明 |
|---|---|
| `src/libretro.c` | 核心逻辑 + libretro 导出函数（含 `#include "s6502.c"`） |
| `src/s6502.c` | vrEmu6502 的 computed-goto 6502 核 |
| `src/libretro.h` | libretro API 定义 |
| `COPYING` | GPL-3.0 全文 |

**vendored 源码保持原样，未作任何修改。** libretro 宿主依赖由 `bk4980_bridge.cpp`
在外部以回调 stub 的方式满足，核心不感知 Boxes 的存在。

## ROM（不入库）

核心运行需要两个 2MB ROM：`8.BIN`（字体，`0x800000-0x9fffff`）与
`E.BIN`（系统，`0xe00000-0xffffff`），从真机导出。二者含步步高版权数据，
**不随本项目分发，也不进入版本库**。

本地验证时把 ROM 放到仓库根的 `ROM/BBK4980/gam4980/`（已被 `.gitignore` 的
`ROM/` 规则忽略），以 `ROM/BBK4980` 作为 `<systemdir>` 传给 bridge。
当前本地那份是社区流通的 **4988 ROM**（SHA1 `8.BIN`=`dddb2d3b…`、
`E.BIN`=`159b7e65…`），仅用于验证核心可用，不是 4980 真机 ROM。

## .gam 游戏（不能脱离固件单独运行）

`8.BIN`/`E.BIN` 是系统固件，`*.gam` 是游戏/资料，二者独立。bridge 提供
`LoadGameFromData/FromFile`（包装 `retro_load_game` → `sys_load`），App 可在
初始化后加载 `.gam`。

但 `.gam` **必须先有真固件**：`sys_load()` 依赖 `sys.bk_sys_d`（从系统 ROM 得到的
bank 值）判断 4980/4988，且依赖 `sys_init()` 跑完的固件初始化循环。实测：无 ROM
则 `Initialize` 失败；假 ROM（全 `0xFF`）会让初始化循环死循环。只有真 ROM +
`.gam` 能正常进游戏（已验证伏魔记完美版 v1.0 标题画面）。

本地 `.gam` 样本放在 `ROM/BBK4980/games/`（被 gitignore 忽略，不入库）。

## 发音

核心声明了 44.1kHz 采样率，但 `src/libretro.c` 中 `audio_cb` 只有 setter
（`retro_set_audio_sample`）而从未被调用——即**开源核心未模拟语音芯片**。
4980 的「女声原声发音」在现阶段不可用，是否列为 v2 待定（见调研 §5）。
