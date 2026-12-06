<div align="center">

# WithPin

**An Edge-Pinned Todo & Scratchpad Built for Calm Focus**

[简体中文](README.md) · [English](README.en.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-365a42?style=flat-square)](LICENSE)
[![Windows](https://img.shields.io/badge/Windows-Electron%20x64-365a42?style=flat-square)](#development--build)
[![macOS](https://img.shields.io/badge/macOS-Native%20Swift-252b22?style=flat-square)](#development--build)
[![Suite: WithType](https://img.shields.io/badge/Suite-WithType-365a42?style=flat-square)](../withtype/README.en.md)

[Features](#features) · [Trailer](#video-trailer) · [Quick Start](#quick-start) · [Development](#development--build) · [License](#license)

<br />

<img src="docs/media/today.png" alt="WithPin Today View" width="240" />
&nbsp;&nbsp;
<img src="docs/media/notes.png" alt="WithPin Notes View" width="240" />
&nbsp;&nbsp;
<img src="docs/media/dark.png" alt="WithPin Dark Mode" width="240" />

</div>

**WithPin** is an edge-docked todo list and quick-notes scratchpad designed to stay out of your way. Slide it out from the edge of your screen, jot down a note or check off a task, and press `Esc` to tuck it right back—with local SQLite storage and zero-cloud integration with **[WithType](../withtype/README.en.md)**.

---

## Video Trailer

<div align="center">
  <a href="promo-video/WithPin-19.4s-Vertical-Soft.mp4" title="Watch full 1080×1920 60fps promo video with audio">
    <img src="docs/media/promo-preview.gif" alt="WithPin Promo Video Preview" width="320" />
  </a>
  <br />
  <sub>Click the preview above to watch the full video with audio: <code>promo-video/WithPin-19.4s-Vertical-Soft.mp4</code></sub>
</div>

---

## Features

* **Edge-Docked Drawer, Always Within Reach**
  * Rests quietly as a minimal handle on the left or right edge of your screen; pin it open when needed or press `Esc` to dismiss.
* **Press Enter to Capture**
  * Add tasks directly into Today with `Enter`, set due dates and local reminders, and keep overdue, upcoming, and unscheduled items organized.
* **Auto-Saving Notes & Selection-to-Todo**
  * Pin important scratchpads, search across notes, and highlight any line to turn it into a task (`Save as Todo` or `Ctrl+/`) with a backlink to the source note.
* **Local-First SQLite & 7-Day Auto Backups**
  * Data stays on your machine (`%LOCALAPPDATA%\WithPin\WithPin.sqlite` on Windows; `~/Library/Application Support/WithPin/WithPin.sqlite` on macOS) with rolling 7-day snapshots and manual backup/restore.
* **Local Integration with WithType**
  * Connects privately over local IPC (loopback token on Windows, Unix domain socket on macOS) to capture spoken todos from [WithType](../withtype/README.en.md) and jump back to the original transcript.

<div align="center">
  <img src="docs/media/note-editor.png" alt="WithPin Note Selection to Todo" width="340" />
</div>

---

## Quick Start

### Pair with WithType

1. Open WithPin and enable **"Allow local WithType to create todos"** in Settings.
2. In WithType, go to **Settings → Speech & Models → WithPin Integration** and click **Connect WithPin**.
3. Speak a todo using your Action shortcut—it lands directly in WithPin with a backlink to the dictation history.

---

## Development & Build

### Project Structure

* `windows/` — Windows Electron client, tests, and packaging scripts
* `macos/` — Native macOS Swift client, tests, and build scripts
* `common/` — Shared WithType integration protocol and data contracts
* `docs/` — Design docs and README media assets

### Commands

```bash
# Build Windows x64 package (dist/WithPin-Windows-x64.zip)
bash windows/build.sh

# Run Windows core & integration tests
node --test windows/tests/core.test.cjs

# Build native macOS app bundle (dist/WithPin.app)
bash macos/build.sh

# Run macOS Swift unit tests
cd macos && swift test
```

---

## License

This project is licensed under the **[MIT License](LICENSE)**.
