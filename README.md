# Boxes（电子盒子）

文曲星 NC1020 / NC3000、步步高 4980/4988 模拟器（iOS / iPadOS，当前版本 4.0(18)）。支持三机型、存档 / 还原、加速、深浅色外观与四种 LCD 显示效果（原版像素 / 边缘锐化 2×2 / 边缘锐化 3×3 / MMPX 2×）；iPad 支持外接键盘 / 手柄按键映射（NC1020/NC3000 共用、4980 独立键码表，映射见 `Boxes/Utils/Input/LWHardwareInputMapping.m`），NC3000 按实物布局区分键盘，4980 有专属 60 键布局与 159×96 屏幕。NC3000 发音需自备 `061.dat` 固件；4980 的开源核心未模拟语音芯片，始终静音。存档界面可查看手动存档 / 上次进度的时间，并支持重新开始；机器内写入的闪存内容以旁文件保存在各存档旁（NC3000 为差异层、4980 为整块 flash sidecar），不会改动导入的固件。

## 代码来源

| 部分 | 上游 | 说明 |
|---|---|---|
| NC1020 模拟器核心 | [rainyx/NC1020](https://github.com/rainyx/NC1020) | `Boxes/NC1020/nc1020.cpp/.h` fork 自该仓库 |
| NC3000 模拟器核心 | [yao90s/WQX-NC3000-Emulator](https://github.com/yao90s/WQX-NC3000-Emulator) | `Boxes/NC3000/src_nc3000/`，vendored 于 commit `3865a5f`；上游内核基于 [wangyu-/NC2000](https://github.com/wangyu-/NC2000) |
| SPCE061A（凌阳 µ'nSP）语音 DSP | [yao90s/WQX-SPCE061-Emulator](https://github.com/yao90s/WQX-SPCE061-Emulator) | `Boxes/NC3000/spce061a/`，vendored 于 commit `0298359` |
| BBK4980 模拟器核心 | [iyzsong/gam4980](https://codeberg.org/iyzsong/gam4980)（原始上游） | `Boxes/BBK4980/src/`，vendored 自 ThisBoringWorld 镜像 `main` commit `eeaa531`，含少量本地安全补丁（见 `Boxes/BBK4980/README.md`） |

NC3000 相关代码整条链为 GPL（核心 GPL-3.0、DSP GPL-2.0-or-later），BBK4980 的 gam4980 核心为 GPL-3.0-or-later；本项目按 GPL-3.0 衍生作品处理。许可证与上游补丁说明见 [`Boxes/NC3000/README.md`](Boxes/NC3000/README.md) 与 [`Boxes/BBK4980/README.md`](Boxes/BBK4980/README.md)。

ROM 与固件均不包含在本仓库，请自行从真机 dump：

| 机型 | 必需文件 | 可选文件 |
|---|---|---|
| NC1020 | `obj_lu.bin`、`obj_nc1020.fls` | — |
| NC3000 | `nc3000.nor`、`nc3000.nand` | `nand0`、`061.dat`（发音） |
| 4980/4988 | `8.BIN`、`E.BIN`（各 2MB） | `.gam` 游戏/资料（如伏魔记） |

NC3000 无 `061.dat` 时静音，显示与按键不受影响；4980 核心没有音频输出路径，始终静音。当前本地验证用的是社区流通的 **4988** ROM，并非 4980 真机 ROM。

## 开源许可

本项目整体以 **GPL-3.0** 开源发布，策略如下：

- **许可证链**：NC3000 核心（`Boxes/NC3000/src_nc3000/`）及其上游 [wangyu-/NC2000](https://github.com/wangyu-/NC2000) 为 GPL-3.0；SPCE061A 语音 DSP（`Boxes/NC3000/spce061a/`，含 MAME µ'nSP 部分）为 GPL-2.0-**or-later**，可升级到 v3；BBK4980 核心（`Boxes/BBK4980/src/`）为 GPL-3.0-or-later，均与 GPL-3.0 兼容。第三方组件 MBProgressHUD 与 `Boxes/View/MMPX/`（Morgan McGuire & Mara Gagiu 的 MMPX 参考实现）为 MIT，可与 GPL-3.0 共存。
- **为什么整体是 GPL-3.0**：上述 GPL 代码以 vendored 源码方式静态链接进 App，构成衍生作品，依 copyleft 必须整体以 GPL-3.0 发布，不能改用更宽松的许可；DSP 的 `or-later` 条款允许升到 v3，故统一到 v3 是自洽且最保守的选择。
- **合规落地**：许可证全文随源码仓库分发（`Boxes/NC3000/LICENSE.GPL-3.0.txt`、`SPCE061A-LICENSE.GPL-2.0.txt`、`Boxes/BBK4980/COPYING` 及子目录 `LICENSE`、`Boxes/View/MMPX/LICENSE`）；上游仓库与精确 commit 可追溯；对 vendored 源码的工具链兼容性补丁逐条标注；ROM / 固件（含 `061.dat`）与 `.gam` 一律用户自备、不入库，避免版权风险与 GPL 分发包污染。
- **上游溯源与补丁清单**：见 [`Boxes/NC3000/README.md`](Boxes/NC3000/README.md) 与 [`Boxes/BBK4980/README.md`](Boxes/BBK4980/README.md)。
- **未决事项**：App Store 分发与 GPL-3.0 的兼容性由项目方自行评估，详见 [`docs/NC3000_分支决策与架构说明.md`](docs/NC3000_分支决策与架构说明.md)。
- **机型进展**：BBK4980 已作为第三机型接入（阶段 A/B 完成，真机验证通过），调研与实施记录见 [`docs/BBK4980_模拟器可行性调研.md`](docs/BBK4980_模拟器可行性调研.md)。

## 文档索引

- [`docs/NC3000_分支决策与架构说明.md`](docs/NC3000_分支决策与架构说明.md)：分支收敛历史、machine backend 架构与已知限制。
- [`docs/BBK4980_模拟器可行性调研.md`](docs/BBK4980_模拟器可行性调研.md)：4980 核心选型、PoC、App 接入、`.gam` 加载与存档修复。
- [`docs/NC1020_fls_必要性评估.md`](docs/NC1020_fls_必要性评估.md)：NC1020 `fls` 必选的实测依据与取舍。
- [`Boxes/NC3000/README.md`](Boxes/NC3000/README.md) / [`Boxes/BBK4980/README.md`](Boxes/BBK4980/README.md)：两份 GPL vendored 核心的来源、许可证与桥接说明。

## 项目生成与构建

Xcode 工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 `project.yml` 管理，
已不再使用 CocoaPods（MBProgressHUD 已作为本地源码放在 `Boxes/Utils/MBProgressHUD/`）。

```bash
brew install xcodegen          # 若尚未安装
xcodegen generate              # 重新生成 Boxes.xcodeproj
```

构建（工程为 `Boxes.xcodeproj`，没有独立的 `Boxes.xcworkspace`）：

```bash
xcodebuild -project Boxes.xcodeproj -scheme Boxes \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

不需 App 环境的 headless 验证（ROM 自备，放到 `<systemdir>/gam4980/`）：

```bash
bash tools/build_bbk4980_ref.sh                        # 输出默认的 /tmp/bbk4980_bridge_test
/tmp/bbk4980_bridge_test <systemdir> 60 /tmp/out.pbm   # 跑 1 秒输出 159×96 PBM
/tmp/bbk4980_bridge_test --keymap <systemdir>          # 59 个 keycode 注入核对
/tmp/bbk4980_bridge_test --savetest <systemdir> <gam-path> <workdir>  # 进度与原子写回归
```

NC3000 参考核心的 headless / 桥接冒烟测试见 [`Boxes/NC3000/README.md`](Boxes/NC3000/README.md)。

自动化测试（无需真机 / 签名）：

```bash
bash tools/run_tests.sh                 # 默认只跑单测（预热后约 10s，改代码后快速验证）
bash tools/run_tests.sh --ui            # 追加 UI 测试（约 2 min，全量验收）
bash tools/run_tests.sh --filter LWWQXRomPoolTests  # 只跑指定测试类/用例（约 5s）
bash tools/run_tests.sh --core          # 追加三机型 headless 核心回归（需自备 Rom/）
bash tools/run_core_regression.sh       # 三机型黄金帧哈希 + 存档/按键/时间基准回归
```

分层方案与后续计划见 [`docs/自动化测试方案.md`](docs/自动化测试方案.md)。黄金帧基线只存 LCD 转储的 SHA-256（`tools/core_golden_hashes.txt`），不含 ROM 或画面；核心行为有意变更时用 `--update-golden` 更新。

修改源文件列表 / build settings 请改 `project.yml` 后重新 generate，不要手改 pbxproj。签名团队不写在 `project.yml` / `pbxproj` 里：如需真机签名，复制 `Config/Local.xcconfig.example` 为 `Config/Local.xcconfig` 并填入自己的 `DEVELOPMENT_TEAM`。`Config/Local.xcconfig` 已被 gitignore，仓库中只保留空的 Base 配置。

设置页「外观」→「显示效果」二级页可切换 LCD 渲染方式：原版像素（默认，整数设备像素对齐的最近邻放大）、边缘锐化 2×2（EPX/Scale2x，每点按上下左右邻居展开 4 个纯黑白子像素）、边缘锐化 3×3（Scale3x，按周围 8 邻居展开 9 个纯黑白子像素）、MMPX 2×（专为小点阵字体设计的保方角放大）。三种放大模式均不产生灰阶；边缘锐化只在 2×2 源块呈对角棋盘格时连接斜线，避免横竖笔画交接被补成圆点；MMPX 来自 [MMPX 参考实现](https://github.com/ITotalJustice/mmpx)（Morgan McGuire & Mara Gagiu，MIT，见 `Boxes/View/MMPX/`）。真机 LCD 只有 160×80（4980 为 159×96）的点阵输出，这些选项只改变放大观感，不会凭空增加核心输出的原始分辨率；渲染实现见 `Boxes/View/LWWQXLCDRenderer.m`。

备份导出 / 导入入口当前未在设置页显示（实现见 `Boxes/Utils/Backup/LWWQXBackupManager.m`）：导出会把整个 Documents 目录（模拟器配置、存档、NC3000 闪存差异、4980 flash sidecar、ROM 池）打成未压缩 zip 通过系统分享面板发出；导入会校验 zip 结构、合并文件并重新加载列表，不会删除备份中不存在的现有文件。备份包含你导入的固件，体积可能很大。

## App Store

App 已上架: <https://apps.apple.com/cn/app/id1402955344>

## 爱发电

<https://afdian.net/@lw0717>

## 在线反馈地址

<https://txc.qq.com/products/647515>

## 模拟器交流 QQ 群

292802001

## Screen Captures

![alt tag](https://raw.githubusercontent.com/rainyx/NC1020/master/pics/85A22575FFCC658B5690D8548FFF93B2.png)

-------------

![alt tag](https://raw.githubusercontent.com/rainyx/NC1020/master/pics/6520DA691ABCF4A83E28695248B24504.png)

-------------

![alt tag](https://raw.githubusercontent.com/rainyx/NC1020/master/pics/117D1F4423AC96726E1A5368396976A9.png)
