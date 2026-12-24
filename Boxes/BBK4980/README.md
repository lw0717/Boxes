# BBK4980 — vendored gam4980 参考核心

本目录 vendored 步步高 A 系列（4980/4988）电子词典的 libretro 参考核心 `gam4980`，
用于在 Boxes 中提供「步步高 朗文 4980」机型。对应调研与实施记录见
[`docs/BBK4980_模拟器可行性调研.md`](../../docs/BBK4980_模拟器可行性调研.md)。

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

vendored 源码仅保留以下最小本地补丁（其余保持上游原样，补丁处均有
`Local guard (Boxes)` / `Local fix (Boxes)` 注释）：

- `src/libretro.c` `sys_init()`：初始化 `while (sys.ram[_MTCT] != 0xfe)` 循环加 10000 次
  上限（有效 ROM 约 266 次），超限发 `RETRO_ENVIRONMENT_SHUTDOWN` 并返回，避免截断/
  错误 ROM 在 App 主线程死循环。
- `src/libretro.c` `sys_load()` / `retro_load_game()`：`sys_load()` 改为返回 `bool`，
  机型不匹配（`bk_sys_d` 非 0x0ea8/0x0e88）时返回 `false`，避免 bridge 把未加载的
  `.gam` 误报为成功。
- `src/libretro.c` `frame_cb()`：`ms > 1000` 改为 `ms >= 1000`，使 60 帧 16/17ms 精确
  推进 1 秒（上游首秒要到第 61 帧）。

libretro 宿主依赖由 `bk4980_bridge.cpp` 在外部以回调 stub 的方式满足，核心不感知
Boxes 的存在。

## ROM（不入库）

核心运行需要两个 2MB ROM：`8.BIN`（字体，`0x800000-0x9fffff`）与
`E.BIN`（系统，`0xe00000-0xffffff`），从真机导出。二者含步步高版权数据，
**不随本项目分发，也不进入版本库**。

本地验证时把 ROM 放到仓库根的 `Rom/BBK4980/gam4980/`（已被 `.gitignore` 的
`Rom/` 规则忽略），以 `Rom/BBK4980` 作为 `<systemdir>` 传给 bridge。
当前本地那份是社区流通的 **4988 ROM**（SHA1 `8.BIN`=`dddb2d3b…`、
`E.BIN`=`159b7e65…`），仅用于验证核心可用，不是 4980 真机 ROM。

App 中导入的 ROM 会由 bridge 暂存到临时目录再交给核心读取。`StagingRoot()` 优先取
`getenv("TMPDIR")`（iOS 真机 / 模拟器的 App 私有 tmp，可写），`/tmp` 仅作 fallback；
早期写死 `/tmp` 的方案在 iOS 真机沙盒下 `mkdtemp` 返回 NULL，导致初始化失败、LCD 全白
（模拟器上因 macOS 全局 `/tmp` 可写而不复现）。`CleanupStagedRomFiles()` 负责清理，
避免反复初始化泄漏临时 ROM 副本。

## .gam 游戏（不能脱离固件单独运行）

`8.BIN`/`E.BIN` 是系统固件，`*.gam` 是游戏/资料，二者独立。bridge 提供
`LoadGameFromData/FromFile`（包装 `retro_load_game` → `sys_load`），App 可在
初始化后加载 `.gam`。

但 `.gam` **必须先有真固件**：`sys_load()` 依赖 `sys.bk_sys_d`（从系统 ROM 得到的
bank 值）判断 4980/4988，且依赖 `sys_init()` 跑完的固件初始化循环。实测：无 ROM
则 `Initialize` 失败；假 ROM（全 `0xFF`）会让初始化循环死循环。只有真 ROM +
`.gam` 能正常进游戏（已验证伏魔记完美版 v1.0 标题画面）。

本地 `.gam` 样本放在 `Rom/BBK4980/games/`（被 gitignore 忽略，不入库）。

## 存档：state + flash sidecar

核心 `sys_state`（`src/libretro.c:1336-1343`）只序列化 RAM / CPU / bank / flash 命令，
**不含整块 `sys.flash[0x200000]`**；而伏魔记等游戏的进度写在 flash 里。因此单个 state
文件不足以保住游戏进度，App 的一次完整快照是 **state 文件 + `.flash` sidecar**：

- `SaveFlashToFile/LoadFlashFromFile`：整块 2MB flash 存取；加载时先读进暂存 buffer，
  读满才拷回 live flash，短读不会半覆盖。
- `SaveSnapshotAtomic(statePath, flashPath)`：两个文件都先写 `.tmp`，都 stage 成功后
  依次 rename 提交；任一 stage 失败会清理 tmp 且目标保持原样（仿 NC1020 `SaveNC1020Atomic`）。
  两步 rename 不是跨文件事务，但若 state 已提交而 flash 提交失败，会回滚 state 到旧字节
  （或删除新 state），避免留下新 state 配旧 flash。
- 后端 save/auto 调 `SaveSnapshotAtomic`；load 先恢复 state 再叠 flash；启动时自动恢复
  auto 快照（AUTO 损坏时回退 manual，旧存档缺 sidecar 时 best-effort）。**4980 的所有持久化
  都是 `(state, flash)` 成对提交，不单独写任何一份 flash**：没有独立的 `*.live.flash`
  文件，也没有单独的 flash 持久化接口。需要保住进度的两条特殊停止路径各自也写完整的一对——
  电源键在 keydown 时先 `saveStateAutoWithError`（固件清屏前），BRK 退出时
  `SavePreKeySnapshotAtomic` 存按键前一帧（BRK 后 CPU 的 PC 停在 0x0260 陷阱，直接存会立刻
  再退出）。这样 AUTO 损坏回退 MANUAL 时天然得到自洽的 state+flash，不会出现
  「旧 CPU/RAM + 新 flash」错配。旧存档遗留的 `*.live.flash` 仅在 privateRels 中随删除/重置清理。
- 快照 state 与 flash sidecar 都在 archive 的 privateRels 中，备份 / 删除 / 重置自动覆盖。

## Bridge API 与 headless 测试

`bk4980_bridge.h` 暴露与 `nc1020.h` 同形状的 C++ API：`Initialize`/`RunTimeSlice`/
`RunFrames`/`RunTimeSliceMs`/`SetKey`/`CopyLcdBuffer`/`LoadState`/`SaveState`/
`SaveStateToFile`/`LoadStateFromFile`/`LoadGameFromData`/`LoadGameFromFile`/
`SaveFlashToFile`/`LoadFlashFromFile`/`SaveSnapshotAtomic`/
`LoadSnapshotPairFromFile`/`SavePreKeySnapshotAtomic`/`ReadAudio`/`HasAudio`/
`CleanupStagedRomFiles`/
`ShutdownRequested`/`FrameCount`。vendored 核心仅含上述最小本地补丁，libretro 宿主依赖由 bridge 以回调
stub 满足。bridge 为进程级单实例、非线程安全（核心全局状态由 `Initialize` 重置）。
`Initialize` 在 staging / `retro_init` 前校验两个 ROM 均为 2 MiB；加载状态时拒绝
CPU 停在 0x0260 BRK 陷阱（`PC==0x0260 && RAM[0x260]==0`）的快照，避免 post-BRK
状态把 AUTO 变成启动即退出循环。

## 已知上游限制（未改动的部分）

- `src/libretro.c` 的 `sys_load()` 写 `.gam` 头部时 `(size >> 16) * 0xff` 应为
  `& 0xff`，`.gam ≥ 64 KiB` 时长度高位有误；bridge 侧不改此处，仅拒绝
  `< 0x46` 字节或 `> 0x1e0000` 字节的 `.gam`。
- `sys_state` 不含 `sys_step()` 的 `cycles/ticked`、`sys_timer()` 的 `t[5]` 与
  `frame_cb` 的 `static ms`，读档后定时器/RTC 相位可能重置。
- LCD 渲染的 159×96 有效像素从第 0 列开始，解码器不再对 4980 擦除首列
  （NC1020/NC3000 的 160×80 保留历史首列清零行为）。

```bash
bash tools/build_bbk4980_ref.sh                       # -> /tmp/bbk4980_bridge_test
/tmp/bbk4980_bridge_test <systemdir> 60 /tmp/out.pbm  # 60 帧（1 秒）159×96 PBM
/tmp/bbk4980_bridge_test --keymap <systemdir>         # 0x00 电源键无副作用 + 注入 0x01-0x3b，59/59 核对
/tmp/bbk4980_bridge_test --keys <systemdir> 60 /tmp/keys.pbm  # 固定 3 次按键注入
/tmp/bbk4980_bridge_test --game <systemdir> <gam-path> <frames> <out.pbm>
/tmp/bbk4980_bridge_test --savetest <systemdir> <gam-path> <workdir>
# 进度往返、原子写失败隔离、截断 flash 被拒且不污染 live flash
/tmp/bbk4980_bridge_test --verify <systemdir> <workdir>
# 60fps 时间累加、frame_time -> sys_rtc() 每秒推进、裸 state API 大小校验、
# 读档立即刷新 LCD、flash commit 失败回滚 state、损坏 sidecar 拒绝成对加载、
# 短 .gam 拒绝、BRK 陷阱快照被拒绝、错误尺寸 E.BIN 被拒绝、
# 读档重绘触发 BRK 的标志恢复、pre-key 快照过期、
# staged ROM 清理与初始化失败的关机/安全防护
```

## 发音

核心声明了 44.1kHz 采样率，但 `src/libretro.c` 中 `audio_cb` 只有 setter
（`retro_set_audio_sample`）而从未被调用——即**开源核心未模拟语音芯片**。
4980 的「女声原声发音」在现阶段不可用，是否列为 v2 待定（见调研 §5）。
