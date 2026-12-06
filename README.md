<div align="center">

# WithPin · 续页

**轻巧贴在桌面边缘的待办与便签**

[简体中文](README.md) · [English](README.en.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-365a42?style=flat-square)](LICENSE)
[![Windows](https://img.shields.io/badge/Windows-Electron%20x64-365a42?style=flat-square)](#开发与构建)
[![macOS](https://img.shields.io/badge/macOS-Native%20Swift-252b22?style=flat-square)](#开发与构建)
[![Suite: WithType](https://img.shields.io/badge/Suite-WithType-365a42?style=flat-square)](../withtype/README.md)

[核心特性](#核心特性) · [视频演示](#视频演示) · [快速开始](#快速开始) · [开发构建](#开发与构建) · [开源协议](#开源协议)

<br />

<img src="docs/media/today.png" alt="WithPin 今日待办" width="240" />
&nbsp;&nbsp;
<img src="docs/media/notes.png" alt="WithPin 便签列表" width="240" />
&nbsp;&nbsp;
<img src="docs/media/dark.png" alt="WithPin 深色模式" width="240" />

</div>

**WithPin（续页）** 是一款贴在屏幕边缘的轻量桌面待办与随手便签。平时隐于屏幕边缘，点一下展开记事，写完或勾掉即收回，让你随时回到手头的工作。数据纯本地存储，并可与同套件的 **[WithType](../withtype/README.md)** 本地联动，一句话口述直达待办。

---

## 视频演示

<div align="center">
  <a href="promo-video/WithPin-19.4s-Vertical-Soft.mp4" title="点击观看完整 1080×1920 60fps 有声宣传片">
    <img src="docs/media/promo-preview.gif" alt="WithPin 产品宣传片预览" width="320" />
  </a>
  <br />
  <sub>点击动图观看完整高清宣传片：<code>promo-video/WithPin-19.4s-Vertical-Soft.mp4</code></sub>
</div>

---

## 核心特性

* **屏幕贴边，轻呼出、用完即隐**
  * 默认吸附屏幕左/右边缘，仅露出一枚极简把手；点击图钉即可固定，按 `Esc` 收回托盘。
* **回车即记事，提醒与期限一目了然**
  * 输入框直接回车加入「今天」清单，支持截止日期与本地定时提醒，自动归类逾期、今天、本周与待安排事项。
* **便签随手记，选中文字一键转待办**
  * 自动保存便签，支持置顶与全文搜索；选中便签内任意句子点击「存为待办」（或 `Ctrl+/`），即可带原文出处直接转为待办。
* **纯本地 SQLite 与 7 日自动快照**
  * 所有数据保存在本地（Windows：`%LOCALAPPDATA%\WithPin\WithPin.sqlite`；macOS：`~/Library/Application Support/WithPin/WithPin.sqlite`），每日自动备份保留最近 7 份，支持手动导出与恢复。
* **与 WithType 本地语音联动**
  * 通过本机私有 IPC（Windows 本地回环令牌 / macOS 私有 Unix Socket）与 [WithType](../withtype/README.md) 直连，支持语音口述直接生成待办，并可一键跳回原口述历史上下文。

<div align="center">
  <img src="docs/media/note-editor.png" alt="WithPin 便签选中转待办" width="340" />
</div>

---

## 快速开始

### 与 WithType 配对联动

1. 打开 WithPin，在「设置」中开启 **「允许本机 WithType 创建待办」**。
2. 打开 WithType，进入 **「设置 → 语音与模型 → 与 WithPin 联动」** 点击 **「连接 WithPin」**。
3. 口述待办后，即可在 WithPin 中直接查看、编辑时间或点击溯源返回原录音记录。

---

## 开发与构建

### 目录结构

* `windows/` — Windows Electron 客户端、测试与构建脚本
* `macos/` — macOS 原生 Swift 客户端、测试与构建脚本
* `common/` — 跨端共用的 WithType 联动协议与数据契约
* `docs/` — 产品设计文档与媒体资源

### 构建与测试命令

```bash
# 构建 Windows x64 安装/便携包（产物位于 dist/WithPin-Windows-x64.zip）
bash windows/build.sh

# 运行 Windows 核心与联动测试
node --test windows/tests/core.test.cjs

# 构建 macOS 原生应用（产物位于 dist/WithPin.app）
bash macos/build.sh

# 运行 macOS Swift 单元测试
cd macos && swift test
```

---

## 开源协议

本项目基于 **[MIT License](LICENSE)** 开源。
