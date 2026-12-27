//! Paths as a program inside WSL writes them, and back. What the app keeps is always the Windows way.

use serde::{Deserialize, Serialize};

/// A Linux system inside Windows: its name, and where it has the drives of Windows (`/mnt/`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Wsl {
    pub distro: String,
    pub mount: String,
}

impl Wsl {
    /// `/mnt/d/x` is `D:\x`, `/home/x` is `\\wsl.localhost\<name>\home\x`. A Windows path stays.
    pub fn to_windows(&self, path: &str) -> String {
        if !path.starts_with('/') {
            return path.to_string();
        }
        if let Some(rest) = path.strip_prefix(&self.mount) {
            let (drive, rest) = rest.split_once('/').unwrap_or((rest, ""));
            if drive.len() == 1 && drive.as_bytes()[0].is_ascii_alphabetic() {
                return format!("{}:\\{}", drive.to_ascii_uppercase(), rest.replace('/', "\\"));
            }
        }
        format!(r"\\wsl.localhost\{}{}", self.distro, path.replace('/', "\\"))
    }

    pub fn to_unix(&self, path: &str) -> String {
        let bytes = path.as_bytes();
        if bytes.len() >= 2 && bytes[1] == b':' && bytes[0].is_ascii_alphabetic() {
            return format!("{}{}{}", self.mount, bytes[0].to_ascii_lowercase() as char, path[2..].replace('\\', "/"));
        }
        for start in [r"\\wsl.localhost\", r"\\wsl$\"] {
            let Some(head) = path.get(..start.len()).filter(|head| head.eq_ignore_ascii_case(start)) else { continue };
            let rest = &path[head.len()..];
            let (distro, inner) = rest.split_once('\\').unwrap_or((rest, ""));
            if distro.eq_ignore_ascii_case(&self.distro) {
                return format!("/{}", inner.replace('\\', "/"));
            }
        }
        path.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn there_and_back() {
        let wsl = Wsl { distro: "Ubuntu".into(), mount: "/mnt/".into() };
        for (unix, windows) in [("/mnt/d/项目/a b.md", r"D:\项目\a b.md"), ("/home/x/a.md", r"\\wsl.localhost\Ubuntu\home\x\a.md"), ("/mnt/wsl/x", r"\\wsl.localhost\Ubuntu\mnt\wsl\x")] {
            assert_eq!(wsl.to_windows(unix), windows);
            assert_eq!(wsl.to_unix(windows), unix);
        }
        assert_eq!(wsl.to_unix(r"\\wsl$\ubuntu\home\x"), "/home/x");
        // Another system's files have no name here.
        assert_eq!(wsl.to_unix(r"\\wsl.localhost\Debian\home\x"), r"\\wsl.localhost\Debian\home\x");
        assert_eq!(wsl.to_windows(r"D:\x"), r"D:\x");
        assert_eq!(Wsl { distro: "U".into(), mount: "/".into() }.to_windows("/c/x"), r"C:\x");
    }
}
