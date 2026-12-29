//! Moving a file to the recycle bin, and never past it: where there is none the file stays.

use crate::error::{AppError, AppResult};
use std::path::{Path, PathBuf};

/// Returns where the file is in the recycle bin. The error `no-trash`: there is none for it, and it was not touched.
#[cfg(windows)]
pub fn discard(path: &Path) -> AppResult<Option<PathBuf>> {
    let path = path.to_path_buf();
    // The shell wants a thread of its own with a window's kind of COM.
    std::thread::spawn(move || shell::discard(&path)).join().map_err(|_| AppError::new("io", "the recycle bin could not be asked"))?
}

#[cfg(not(windows))]
pub fn discard(path: &Path) -> AppResult<Option<PathBuf>> {
    Err(AppError::new("no-trash", path.display().to_string()))
}

#[cfg(windows)]
mod shell {
    use super::*;
    use std::cell::RefCell;
    use std::os::windows::ffi::OsStrExt;
    use std::os::windows::fs::OpenOptionsExt;
    use std::path::{Component, Prefix};
    use std::rc::Rc;
    use windows::core::{implement, Error, Ref, Result, HRESULT, PCWSTR};
    use windows::Win32::Foundation::E_ABORT;
    use windows::Win32::Storage::FileSystem::GetDriveTypeW;
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_ALL, COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE};
    use windows::Win32::UI::Shell::{
        FileOperation, IFileOperation, IFileOperationProgressSink, IFileOperationProgressSink_Impl, IShellItem, SHCreateItemFromParsingName, FILEOPERATION_FLAGS, FOFX_RECYCLEONDELETE, FOF_ALLOWUNDO, FOF_NOCONFIRMATION,
        FOF_NOERRORUI, FOF_SILENT, FOF_WANTNUKEWARNING, SIGDN_FILESYSPATH, TSF_DELETE_RECYCLE_IF_POSSIBLE,
    };

    /// GetDriveTypeW, for a share that has a letter.
    const DRIVE_REMOTE: u32 = 4;

    #[derive(Default)]
    struct Outcome {
        /// The shell would delete it for good.
        refused: bool,
        bin: Option<PathBuf>,
    }

    fn wide(text: &std::ffi::OsStr) -> Vec<u16> {
        text.encode_wide().chain([0]).collect()
    }

    fn is_far(path: &Path) -> bool {
        match path.components().next() {
            Some(Component::Prefix(prefix)) => match prefix.kind() {
                Prefix::Disk(letter) | Prefix::VerbatimDisk(letter) => {
                    let root = wide(std::ffi::OsStr::new(&format!("{}:\\", letter as char)));
                    unsafe { GetDriveTypeW(PCWSTR(root.as_ptr())) == DRIVE_REMOTE }
                }
                _ => true,
            },
            _ => true,
        }
    }

    pub fn discard(path: &Path) -> AppResult<Option<PathBuf>> {
        let none = || AppError::new("no-trash", path.display().to_string());
        if is_far(path) {
            return Err(none());
        }
        let outcome = Rc::new(RefCell::new(Outcome::default()));
        let done = unsafe {
            CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE).ok().and_then(|()| {
                let done = delete(path, outcome.clone());
                CoUninitialize();
                done
            })
        };
        let outcome = outcome.take();
        if outcome.refused {
            return Err(none());
        }
        match done {
            Ok(()) if !path.exists() => {}
            // The shell says little about why: "aborted" for a file that is locked.
            other => return Err(why_not(path, other)),
        }
        Ok(outcome.bin)
    }

    fn why_not(path: &Path, done: Result<()>) -> AppError {
        // DELETE: what the shell wanted as well.
        if let Err(err) = std::fs::OpenOptions::new().access_mode(0x0001_0000).open(path) {
            if AppError::is_in_use(&err) || err.kind() == std::io::ErrorKind::PermissionDenied {
                return AppError::io_at(err, path.display());
            }
        }
        eprintln!("DocDazi: not in the recycle bin: {}: {done:?}", path.display());
        AppError::new("not-trashed", path.display().to_string())
    }

    unsafe fn delete(path: &Path, outcome: Rc<RefCell<Outcome>>) -> Result<()> {
        let operation: IFileOperation = CoCreateInstance(&FileOperation, None, CLSCTX_ALL)?;
        // Without a word, unless Windows is about to delete it for good after all, as one too large for the bin: then it asks.
        operation.SetOperationFlags(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_NOERRORUI | FOF_SILENT | FOF_WANTNUKEWARNING | FILEOPERATION_FLAGS(FOFX_RECYCLEONDELETE.0))?;
        let name = wide(path.as_os_str());
        let item: IShellItem = SHCreateItemFromParsingName(PCWSTR(name.as_ptr()), None)?;
        let sink: IFileOperationProgressSink = Sink(outcome).into();
        operation.DeleteItem(&item, &sink)?;
        operation.PerformOperations()?;
        if operation.GetAnyOperationsAborted()?.as_bool() { Err(Error::from_hresult(E_ABORT)) } else { Ok(()) }
    }

    #[implement(IFileOperationProgressSink)]
    struct Sink(Rc<RefCell<Outcome>>);

    #[allow(non_snake_case)]
    impl IFileOperationProgressSink_Impl for Sink_Impl {
        fn PreDeleteItem(&self, flags: u32, _: Ref<IShellItem>) -> Result<()> {
            // Not set for what cannot go to the bin. An error ends the operation before anything is deleted.
            if flags & TSF_DELETE_RECYCLE_IF_POSSIBLE.0 as u32 == 0 {
                self.0.borrow_mut().refused = true;
                return Err(Error::from_hresult(E_ABORT));
            }
            Ok(())
        }

        fn PostDeleteItem(&self, _: u32, _: Ref<IShellItem>, _: HRESULT, created: Ref<IShellItem>) -> Result<()> {
            if let Some(item) = created.as_ref() {
                unsafe {
                    let name = item.GetDisplayName(SIGDN_FILESYSPATH)?;
                    let path = name.to_string();
                    CoTaskMemFree(Some(name.0 as _));
                    self.0.borrow_mut().bin = Some(PathBuf::from(path.map_err(|_| Error::from_hresult(E_ABORT))?));
                }
            }
            Ok(())
        }

        fn StartOperations(&self) -> Result<()> {
            Ok(())
        }
        fn FinishOperations(&self, _: HRESULT) -> Result<()> {
            Ok(())
        }
        fn PreRenameItem(&self, _: u32, _: Ref<IShellItem>, _: &PCWSTR) -> Result<()> {
            Ok(())
        }
        fn PostRenameItem(&self, _: u32, _: Ref<IShellItem>, _: &PCWSTR, _: HRESULT, _: Ref<IShellItem>) -> Result<()> {
            Ok(())
        }
        fn PreMoveItem(&self, _: u32, _: Ref<IShellItem>, _: Ref<IShellItem>, _: &PCWSTR) -> Result<()> {
            Ok(())
        }
        fn PostMoveItem(&self, _: u32, _: Ref<IShellItem>, _: Ref<IShellItem>, _: &PCWSTR, _: HRESULT, _: Ref<IShellItem>) -> Result<()> {
            Ok(())
        }
        fn PreCopyItem(&self, _: u32, _: Ref<IShellItem>, _: Ref<IShellItem>, _: &PCWSTR) -> Result<()> {
            Ok(())
        }
        fn PostCopyItem(&self, _: u32, _: Ref<IShellItem>, _: Ref<IShellItem>, _: &PCWSTR, _: HRESULT, _: Ref<IShellItem>) -> Result<()> {
            Ok(())
        }
        fn PreNewItem(&self, _: u32, _: Ref<IShellItem>, _: &PCWSTR) -> Result<()> {
            Ok(())
        }
        fn PostNewItem(&self, _: u32, _: Ref<IShellItem>, _: &PCWSTR, _: &PCWSTR, _: u32, _: HRESULT, _: Ref<IShellItem>) -> Result<()> {
            Ok(())
        }
        fn UpdateProgress(&self, _: u32, _: u32) -> Result<()> {
            Ok(())
        }
        fn ResetTimer(&self) -> Result<()> {
            Ok(())
        }
        fn PauseTimer(&self) -> Result<()> {
            Ok(())
        }
        fn ResumeTimer(&self) -> Result<()> {
            Ok(())
        }
    }
}
