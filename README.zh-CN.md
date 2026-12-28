<p align="center">
  <img src="docs/brand/docdazi-mark.svg" alt="文档搭子 DocDazi" width="120">
</p>

<h1 align="center">文档搭子 DocDazi</h1>

<p align="center"><b>什么文档都能陪你看。</b></p>

<p align="center">轻量的文档阅读和编辑工具：Markdown、代码、表格、日志、图片、PDF，都在一个窗口里。<br>macOS 版是原生应用，Windows 版基于 Tauri。</p>

<p align="center"><a href="README.md">English</a> · <b>简体中文</b></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-F27F45" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Windows-Tauri%202-3E8F7A" alt="Windows, Tauri 2">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-3B4A86" alt="许可证：MIT"></a>
</p>

<p align="center"><a href="#下载">下载</a> · <a href="#核心特性">核心特性</a> · <a href="#从源码构建">从源码构建</a> · <a href="#macos-与-windows-的差异">平台差异</a> · <a href="#快捷键">快捷键</a></p>

<p align="center">
  <a href="https://github.com/eiaao/docdazi/releases/download/v0.1.0/docdazi-60s.mp4"><img src="docs/video/docdazi-zh.gif" alt="介绍动画：AI 改完文件后，在文档搭子里查看改了哪些文件、改在哪里，并对照数据核对" width="920"></a>
  <br><sub>点击画面，下载完整的介绍视频（60 秒，带配乐，11 MB）</sub>
</p>

项目文件夹里很少只有 Markdown。README、脚本、CSV、不断增长的日志、别人发来的 PDF，文档搭子都能打开，并用适合阅读的样子显示。

> [!NOTE]
> 当前版本是 0.1.0。截图为 Windows 版界面，内容是示例文档。

## 下载

到 [Releases](https://github.com/eiaao/docdazi/releases/latest) 下载最新版本。

| | 要求 | 文件 |
| --- | --- | --- |
| macOS | macOS 14 或更新版本，Apple 芯片或 Intel | `.dmg` |
| Windows | 64 位 Windows 10 或 11 | `-setup.exe` |

安装包没有苹果或微软认可的开发者签名，首次打开可能被系统拦住：

- **macOS**：先打开一次，关掉提示。再到“系统设置 › 隐私与安全性”，往下滚，点“仍要打开”。
- **Windows**：如果出现 SmartScreen 提示，点“更多信息”，再点“仍要运行”。

## 核心特性

<p align="center">
  <img src="docs/screenshots/reading-zh.webp" alt="文档搭子的阅读界面：左侧是文件树，中间是排版后的 Markdown，右侧是文档大纲" width="920">
</p>

### 左边写，右边看

可以专心阅读、直接编辑、改源码，也可以分屏，让两侧同步滚动。

<p align="center">
  <img src="docs/screenshots/split-zh.webp" alt="分屏模式：左侧是 Markdown 源码，右侧是排版后的公式和 Mermaid 流程图" width="860">
</p>

- 支持 GitHub 风格的 Markdown，公式和 Mermaid 图表离线绘制
- 边写边自动保存，「版本历史」可以找回之前的内容
- 可以当幻灯片演示，也可以导出 HTML、PDF 或打印

### 不只是 Markdown

代码有高亮，CSV 显示成表格，日志自动跟随新行。任意两份文件可以左右并排。

<p align="center">
  <img src="docs/screenshots/panes-dark-zh.webp" alt="深色主题下的双窗格：左侧是 Python 脚本，右侧是显示成表格的 CSV 文件" width="860">
</p>

- 图片、PDF、音视频、SVG 和 Jupyter 笔记也在标签页里打开
- 支持 UTF-8、UTF-16、GBK 和 GB18030，保存时保持原编码

### 找得到，连得上

搜索文件夹里的所有文字，直接跳到那一行。用 `[[笔记名]]` 连接文档，左栏会列出哪些文档提到了它。

<p align="center">
  <img src="docs/screenshots/search-zh.webp" alt="在文件夹中搜索一个词，列出多个文件里匹配的行；左栏显示提到当前文档的其他文档" width="860">
</p>

- 文件树显示 Git 状态，正文旁标出改动的位置
- 文件树可以只列支持的文件、显示隐藏文件，或隐藏 Git 忽略的文件
- 文件夹可以在当前窗口或新窗口打开，各自恢复自己的标签页，每个文件回到上次读到的地方

### 不止于本地文件夹

粘贴链接就能只读打开 GitHub README 或 gist。Shell 脚本和代码块确认后即可运行，来自网页的内容一律不能运行。

## 从源码构建

```sh
git clone https://github.com/eiaao/docdazi.git
cd docdazi
```

**macOS**：需要 macOS 14、Xcode 26 和 Rust 1.89，或更新版本。

```sh
./scripts/build-app.sh
open dist.noindex/DocDazi.app
```

**Windows**：需要 Node 22、Rust 1.89 或更新版本，以及 Visual Studio C++ 生成工具。

```powershell
cd desktop
npm ci
npm run tauri dev      # 调试运行
npm run tauri build    # 安装程序在 src-tauri\target\release\bundle\nsis
```

## macOS 与 Windows 的差异

以上特性两个版本都有，界面支持简体中文、英语和西班牙语。不同之处：

| | macOS | Windows |
| --- | --- | --- |
| 技术 | SwiftUI、AppKit | Tauri 2、Svelte 5 |
| Word、Excel、PPT | 在标签页里只读查看 | 用默认应用打开 |
| Pages、Numbers、Keynote、PSD | 在标签页里只读查看 | 不能查看 |
| 快速查看、访达标签 | 支持 | 不支持 |
| 更新 | 自己下载新版本 | 在应用内检查，或打开自动更新 |
| 运行 Shell 代码 | 直接可用 | 需要 [Git for Windows](https://git-scm.com/download/win) |

Windows 版的进度和已知限制见[路线图](desktop/ROADMAP.md)。

## 快捷键

先记住这几个就够用，按 **⌘/** 或 **Ctrl+/** 可以查看全部。

| 操作 | macOS | Windows |
| --- | --- | --- |
| 阅读 / 编辑 / 源码 / 分屏 | ⌘1 – ⌘4 | Ctrl+1 – Ctrl+4 |
| 快速打开 | ⌥⌘P | Ctrl+Alt+P |
| 在文件夹中搜索 | ⌥⇧⌘F | Ctrl+Alt+Shift+F |
| 打开链接 | ⌥⌘O | Ctrl+L |
| 专注模式 | ⇧⌘F | Ctrl+Shift+F |
| 演示 | ⌥⌘↩ | Ctrl+Alt+Enter |

## 隐私

文档留在你的电脑上。不用注册账号，没有统计分析，也不上传使用数据。远程图片经你允许才加载，检查更新只在你手动检查或打开自动检查时进行。

## 参与贡献

欢迎提交 Issue 和 Pull Request。反馈显示问题时，请附上一小段 Markdown 示例、系统版本和预期效果。

## 致谢与许可证

基于 Gabriel Loza 的 [MD Lite](https://github.com/glozahn/md-lite) 开发，部分想法来自 [Markdown Guide](https://www.markdownguide.org/basic-syntax/)、[QuickMD](https://qmd.app/) 和 [Typora](https://typora.io/)，与它们没有隶属关系。本项目使用 [MIT 许可证](LICENSE)，内置的第三方库保留各自的许可证。
