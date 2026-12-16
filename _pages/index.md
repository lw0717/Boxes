---
title: 电子盒子
author: lw0717
date: 2024-04-12
category: Boxes
layout: home
permalink: /index.html
---

电子盒子（Boxes）是一款运行于 iOS / iPadOS 的文曲星模拟器，支持 **NC1020** 与 **NC3000** 两种机型。导入对应机型的固件后，即可在 iPhone / iPad 上运行当年的程序、游戏与词典。

## 支持的机型

- **NC1020**
- **NC3000**（按实物布局区分键盘）

## 功能特性

- 双机型支持：NC1020 / NC3000 各自独立的键盘布局
- 存档与还原：手动存档、自动记录上次进度；存档界面可查看存档时间，并支持重新开始
- 运行加速，深浅色外观
- iPad 支持外接键盘与手柄按键映射（见 App 设置页「外接设备按键」）
- NC3000 发音需自备 `061.dat` 固件；无固件时静音，显示与按键不受影响
- NC3000 机器内写入的闪存内容以差异文件保存在各存档旁，不会改动导入的固件
- 设置页「存储」提供备份导出 / 导入，可将配置、存档、固件等打包为 zip

## 固件准备

App 不包含 ROM 与固件，请自行从真机 dump：

| 机型 | 必需文件 | 可选文件 |
|---|---|---|
| NC1020 | `obj_lu.bin`（ROM）、`obj_nc1020.fls` | — |
| NC3000 | `nc3000.nor`、`nc3000.nand` | `nc3000.nand0`、`061.dat`（发音） |

## 演示视频

<https://www.bilibili.com/video/BV1gpmSztEqC/>

## App Store

<https://apps.apple.com/cn/app/id1402955344>

## 爱发电

<https://afdian.net/@lw0717>

## 在线反馈地址

<https://txc.qq.com/products/647515>

## 模拟器交流 QQ 群

292802001

## 开源说明

本软件为开源软件，开源地址：<https://github.com/lw0717/Boxes>

NC3000 模拟器核心基于 GPL 上游项目移植，本项目按 GPL-3.0 衍生作品发布，详见[仓库说明](https://github.com/lw0717/Boxes)。

## 如何联系我们

你可通过以下方式与我们联系：

- 兔小巢：<https://txc.qq.com/products/647515>
- 邮箱：<boxes.app@outlook.com>
