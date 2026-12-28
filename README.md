<p align="center">
  <img src="docs/brand/docdazi-mark.svg" alt="DocDazi" width="120">
</p>

<h1 align="center">DocDazi</h1>

<p align="center"><b>One calm window for every document you read.</b></p>

<p align="center">A lightweight reader and editor for Markdown, code, tables, logs, pictures, PDF and more.<br>Native on macOS, and a small Tauri app on Windows.</p>

<p align="center"><b>English</b> · <a href="README.zh-CN.md">简体中文</a></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-F27F45" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Windows-Tauri%202-3E8F7A" alt="Windows, Tauri 2">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-3B4A86" alt="License: MIT"></a>
</p>

<p align="center"><a href="#download">Download</a> · <a href="#highlights">Highlights</a> · <a href="#build-from-source">Build from source</a> · <a href="#macos-and-windows">macOS and Windows</a> · <a href="#shortcuts">Shortcuts</a></p>

<p align="center">
  <a href="https://github.com/eiaao/docdazi/releases/download/v0.1.0/docdazi-60s-en.mp4"><img src="docs/video/docdazi-en.gif" alt="Animation: after an AI edits a project, DocDazi shows which files changed and where, and opens the data beside the report to check it" width="920"></a>
  <br><sub>Click to download the full video (60 seconds, with music, 12 MB)</sub>
</p>

A project folder is rarely just Markdown. DocDazi opens the README, the script, the CSV, the growing log and the PDF in one place, and shows each the way it reads best.

> [!NOTE]
> DocDazi is at 0.1.0. The screenshots show the Windows interface with sample documents.

## Download

Get the newest version from [Releases](https://github.com/eiaao/docdazi/releases/latest).

| | Needs | File |
| --- | --- | --- |
| macOS | macOS 14 or later, Apple silicon or Intel | `.dmg` |
| Windows | 64-bit Windows 10 or 11 | `-setup.exe` |

The installers are not signed by a registered developer, so the first launch may be blocked:

- **macOS**: open the app once and close the message. Then open System Settings › Privacy & Security, scroll down and click **Open Anyway**.
- **Windows**: if SmartScreen appears, click **More info**, then **Run anyway**.

## Highlights

<p align="center">
  <img src="docs/screenshots/reading-en.webp" alt="DocDazi reading a Markdown guide, with the folder tree on the left and the outline on the right" width="920">
</p>

### Write on the left, read on the right

Read, edit in place, work on the source, or split the view and let both sides scroll together.

<p align="center">
  <img src="docs/screenshots/split.webp" alt="Split mode: Markdown source on the left, typeset formulas and a Mermaid flowchart on the right" width="860">
</p>

- GitHub Flavored Markdown, with math and Mermaid diagrams drawn offline
- Autosave as you type, and Version History to go back
- Slides, HTML and PDF export, and printing

### More than Markdown

Highlighted code, CSV as a table, logs that follow new lines. Put any two side by side.

<p align="center">
  <img src="docs/screenshots/panes-dark.webp" alt="Dark theme with two panes: a Python script on the left and a CSV file shown as a table on the right" width="860">
</p>

- Pictures, PDF, audio, video, SVG and Jupyter notebooks open in tabs too
- UTF-8, UTF-16, GBK and GB18030 files keep their encoding when saved

### Find it, link it

Search every file in the folder and jump to the line. Connect notes with `[[wiki links]]`, and the sidebar shows what links back.

<p align="center">
  <img src="docs/screenshots/search.webp" alt="Searching a folder for a word, with matching lines from several files; the sidebar lists the documents that mention the open one" width="860">
</p>

- Git states in the file tree, and change marks beside the text
- Filter the tree to supported files, show hidden ones, or leave out what Git ignores
- Open a folder in this window or a new one; each brings back its own tabs, and each file the place you stopped reading

### Beyond the folder

Open a GitHub README or a gist by its link, read-only. Run shell scripts and code blocks after you confirm them; nothing from the web can be run.

## Build from source

```sh
git clone https://github.com/eiaao/docdazi.git
cd docdazi
```

**macOS**: needs macOS 14 and Xcode 26, or later, and Rust 1.89 or later.

```sh
./scripts/build-app.sh
open dist.noindex/DocDazi.app
```

**Windows**: needs Node 22, Rust 1.89 or later, and the Visual Studio C++ build tools.

```powershell
cd desktop
npm ci
npm run tauri dev      # run it while developing
npm run tauri build    # installer in src-tauri\target\release\bundle\nsis
```

## macOS and Windows

Both versions have the features above, in English, Spanish and Simplified Chinese. They differ here:

| | macOS | Windows |
| --- | --- | --- |
| Built with | SwiftUI, AppKit | Tauri 2, Svelte 5 |
| Word, Excel, PowerPoint | Shown in the tab, read-only | Open in their default app |
| Pages, Numbers, Keynote, PSD | Shown in the tab, read-only | Cannot be viewed |
| Quick Look and Finder tags | Yes | No |
| Updates | Download the new version yourself | In the app, when you ask or turn them on |
| Running shell code | Built in | Needs [Git for Windows](https://git-scm.com/download/win) |

Windows progress and known limits are in the [roadmap](desktop/ROADMAP.md) (in Chinese).

## Shortcuts

The ones worth learning first. **⌘/** or **Ctrl+/** shows them all.

| Action | macOS | Windows |
| --- | --- | --- |
| Reading / Editor / Source / Split | ⌘1 – ⌘4 | Ctrl+1 – Ctrl+4 |
| Quick Open | ⌥⌘P | Ctrl+Alt+P |
| Search in folder | ⌥⇧⌘F | Ctrl+Alt+Shift+F |
| Open link | ⌥⌘O | Ctrl+L |
| Focus mode | ⇧⌘F | Ctrl+Shift+F |
| Present | ⌥⌘↩ | Ctrl+Alt+Enter |

## Privacy

Your documents stay on your computer. No account, no analytics, no telemetry. Remote images wait until you allow them, and update checks run only when you ask or turn them on.

## Contributing

Issues and pull requests are welcome. For a rendering issue, include a small Markdown example, your system version and the expected result.

## Credits and license

Based on [MD Lite](https://github.com/glozahn/md-lite) by Gabriel Loza, with ideas from [Markdown Guide](https://www.markdownguide.org/basic-syntax/), [QuickMD](https://qmd.app/) and [Typora](https://typora.io/); not affiliated with any of them. Released under the [MIT License](LICENSE). Bundled libraries keep their own licenses.
