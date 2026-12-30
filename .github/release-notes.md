### 安装

| 系统 | 要求 | 文件 |
| --- | --- | --- |
| macOS | macOS 14 或更新版本，Apple 芯片或 Intel | `DocDazi-…-universal.dmg` |
| Windows | 64 位 Windows 10 或 11 | `DocDazi-…-windows-x64-setup.exe` |

- **macOS**：把应用拖进“应用程序”再打开。应用有 Apple 认可的开发者签名，并经过 Apple 公证。
- **Windows**：安装包没有微软认可的开发者签名。如果出现 SmartScreen 提示，点“更多信息”，再点“仍要运行”。

**更新**：Windows 版可以在设置里检查更新，或打开自动更新。macOS 版从 0.1.0 升级时，需要自己下载新版本，替换旧的应用；以后的版本可以在应用里更新。

**校验下载**：算出文件的 SHA-256，与 `SHA256SUMS.txt` 里的对比。macOS 用 `shasum -a 256 文件名`，Windows PowerShell 用 `Get-FileHash 文件名`。

### Install

| System | Needs | File |
| --- | --- | --- |
| macOS | macOS 14 or later, Apple silicon or Intel | `DocDazi-…-universal.dmg` |
| Windows | 64-bit Windows 10 or 11 | `DocDazi-…-windows-x64-setup.exe` |

- **macOS**: drag the app to Applications and open it. It is signed with a Developer ID and notarized by Apple.
- **Windows**: the installer is not signed by a registered developer. If SmartScreen appears, click **More info**, then **Run anyway**.

**Updates**: on Windows, check for updates in Settings or turn on automatic updates. On macOS, download the new version yourself and replace the app when you come from 0.1.0; later versions can update inside the app.

**Check the download**: compare the file's SHA-256 with the one in `SHA256SUMS.txt`. Use `shasum -a 256 FILE` on macOS, or `Get-FileHash FILE` in Windows PowerShell.
