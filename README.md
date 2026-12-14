# Boxes（电子盒子）

文曲星 NC1020 / NC3000 模拟器（iOS / iPadOS，当前版本 3.5(14)）。支持双机型、存档 / 还原、加速、深浅色外观；iPad 支持外接键盘 / 手柄按键映射（设置页「外接设备按键」有说明），NC3000 按实物布局区分键盘，发音需自备 `061.dat` 固件。存档界面可查看手动存档 / 上次进度的时间，并支持重新开始；NC3000 机器内写入的闪存内容以差异文件保存在各存档旁，不会改动导入的固件。

## 代码来源

| 部分 | 上游 | 说明 |
|---|---|---|
| App 与 NC1020 模拟器核心 | [rainyx/NC1020](https://github.com/rainyx/NC1020) | 本项目的 NC1020 逻辑 fork 自该仓库 |
| NC3000 模拟器核心 | [yao90s/WQX-NC3000-Emulator](https://github.com/yao90s/WQX-NC3000-Emulator) | `Boxes/NC3000/src_nc3000/`，vendored 于 commit `3865a5f`；上游内核基于 [wangyu-/NC2000](https://github.com/wangyu-/NC2000) |
| SPCE061A（凌阳 µ'nSP）语音 DSP | [yao90s/WQX-SPCE061-Emulator](https://github.com/yao90s/WQX-SPCE061-Emulator) | `Boxes/NC3000/spce061a/`，vendored 于 commit `0298359` |

NC3000 相关代码整条链为 GPL（核心 GPL-3.0、DSP GPL-2.0-or-later），本项目按 GPL-3.0 衍生作品处理；许可证与上游补丁说明见 [`Boxes/NC3000/README.md`](Boxes/NC3000/README.md)。

ROM 与固件均不包含在本仓库，请自行从真机 dump：NC1020 需要 `obj_lu.bin` / `obj_nc1020.fls`，NC3000 需要 `nc3000.nor` / `nc3000.nand`（`nand0` 可选）与 `061.dat`。NC3000 无 `061.dat` 时静音，显示与按键不受影响。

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

修改源文件列表 / build settings 请改 `project.yml` 后重新 generate，不要手改 pbxproj。签名团队不写在 `project.yml` / `pbxproj` 里：如需真机签名，复制 `Config/Local.xcconfig.example` 为 `Config/Local.xcconfig` 并填入自己的 `DEVELOPMENT_TEAM`。`Config/Local.xcconfig` 已被 gitignore，仓库中只保留空的 Base 配置。

设置页「存储」分组提供备份导出 / 导入：导出会把整个 Documents 目录（模拟器配置、存档、NC3000 闪存差异、ROM 池）打成未压缩 zip 通过系统分享面板发出；导入会校验 zip 结构、合并文件并重新加载列表，不会删除备份中不存在的现有文件。备份包含你导入的固件，体积可能很大。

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
