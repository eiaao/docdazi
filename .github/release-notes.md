### 安装

| 系统 | 要求 | 文件 |
| --- | --- | --- |
| macOS | macOS 14 或更新版本，Apple 芯片或 Intel | `DocDazi-…-universal.dmg` |
| Windows | 64 位 Windows 10 或 11 | `DocDazi-…-windows-x64-setup.exe` |
| Linux | x64；自动构建，没有在实际桌面上测试过 | `.AppImage` 或 `.deb` |

安装包没有苹果或微软认可的开发者签名，首次打开时系统会拦住：

- **macOS**：把应用拖进“应用程序”，先打开一次，关掉提示。再到“系统设置 › 隐私与安全性”，往下滚，点“仍要打开”。macOS 14 也可以按住 Control 点应用，再选“打开”。
- **Windows**：如果出现 SmartScreen 提示，点“更多信息”，再点“仍要运行”。

**更新**：Windows 版可以在设置里检查更新，或打开自动更新。macOS 版需要自己下载新版本，替换旧的应用。

**校验下载**：算出文件的 SHA-256，与 `SHA256SUMS.txt` 里的对比。macOS 用 `shasum -a 256 文件名`，Windows PowerShell 用 `Get-FileHash 文件名`，Linux 用 `sha256sum 文件名`。

### Install

| System | Needs | File |
| --- | --- | --- |
| macOS | macOS 14 or later, Apple silicon or Intel | `DocDazi-…-universal.dmg` |
| Windows | 64-bit Windows 10 or 11 | `DocDazi-…-windows-x64-setup.exe` |
| Linux | x64; built automatically, not tested on a real desktop | `.AppImage` or `.deb` |

The installers are not signed by a registered developer, so the system stops the first launch:

- **macOS**: drag the app to Applications, open it once and close the message. Then open System Settings › Privacy & Security, scroll down and click **Open Anyway**. On macOS 14 you can also Control-click the app and choose **Open**.
- **Windows**: if SmartScreen appears, click **More info**, then **Run anyway**.

**Updates**: on Windows, check for updates in Settings or turn on automatic updates. On macOS, download the new version yourself and replace the app.

**Check the download**: compare the file's SHA-256 with the one in `SHA256SUMS.txt`. Use `shasum -a 256 FILE` on macOS, `Get-FileHash FILE` in Windows PowerShell, or `sha256sum FILE` on Linux.
