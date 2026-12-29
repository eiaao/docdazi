//! The `{ code, message }` every command rejects with (contract: "失败时 reject 一个 { code, message }").

use crate::disk::Baseline;
use crate::encoding::Encoding;
use serde::Serialize;
use std::io;

#[derive(Debug, Serialize)]
pub struct AppError {
    pub code: &'static str,
    pub message: String,
    /// Only on `conflict`: the file as it is on disk now (`null` when it is gone).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub disk: Option<Option<Baseline>>,
    /// Only on `unencodable`: the encodings that hold the text.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub encodings: Option<Vec<Encoding>>,
    /// Only on `permission-denied`: the file, or its disk, is read-only.
    #[serde(rename = "readOnly", skip_serializing_if = "std::ops::Not::not")]
    pub read_only: bool,
}

pub type AppResult<T> = Result<T, AppError>;

impl AppError {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        // Windows' other spelling of long paths says nothing to people.
        let message = message.into().replace(r"\\?\UNC\", r"\\").replace(r"\\?\", "");
        AppError { code, message, disk: None, encodings: None, read_only: false }
    }

    pub fn conflict(disk: Option<Baseline>) -> Self {
        AppError { disk: Some(disk), ..Self::new("conflict", "the file on disk differs from the expected version") }
    }

    pub fn unencodable(encodings: Vec<Encoding>) -> Self {
        AppError { encodings: Some(encodings), ..Self::new("unencodable", "the text has characters its encoding does not") }
    }

    pub fn stale(message: impl Into<String>) -> Self {
        Self::new("stale", message)
    }

    pub fn invalid(message: impl Into<String>) -> Self {
        Self::new("invalid-argument", message)
    }

    /// Another program has the file open in a way that rules this out: ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION,
    /// ERROR_USER_MAPPED_FILE. Elsewhere the system does not say so.
    pub fn is_in_use(err: &io::Error) -> bool {
        cfg!(windows) && matches!(err.raw_os_error(), Some(32 | 33 | 1224))
    }

    /// Adds the path or step to an I/O failure, keeping the code the kind maps to.
    pub fn io_at(err: io::Error, context: impl std::fmt::Display) -> Self {
        let error = AppError::from(err);
        AppError { read_only: error.read_only, ..AppError::new(error.code, format!("{context}: {}", error.message)) }
    }
}

impl From<io::Error> for AppError {
    fn from(err: io::Error) -> Self {
        let code = match err.kind() {
            _ if AppError::is_in_use(&err) => "in-use",
            io::ErrorKind::NotFound => "not-found",
            io::ErrorKind::PermissionDenied | io::ErrorKind::ReadOnlyFilesystem => "permission-denied",
            io::ErrorKind::AlreadyExists => "already-exists",
            _ => "io",
        };
        AppError { read_only: err.kind() == io::ErrorKind::ReadOnlyFilesystem, ..AppError::new(code, err.to_string()) }
    }
}

impl std::fmt::Display for AppError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_in_messages_are_spelled_as_people_know_them() {
        assert_eq!(AppError::new("io", r"\\?\C:\Users\a b\计划.md: no").message, r"C:\Users\a b\计划.md: no");
        assert_eq!(AppError::io_at(io::Error::other("no"), r"\\?\UNC\server\share\a.md").message, r"\\server\share\a.md: no");
        assert_eq!(AppError::new("io", r"\\server\share\a.md").message, r"\\server\share\a.md");
    }
}
