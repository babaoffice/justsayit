//! Small file helpers: private directories and private atomic writes.
//!
//! Unix: directories 0700, files 0600 (created with that mode from the first byte, never world-readable).
//! Windows: no mode bits. Files under the user's profile (`%APPDATA%`) inherit an ACL for that user only, so the
//! default is already private; nothing is changed.

use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};

/// Creates `dir` (and missing parents) and, on Unix, tightens it to 0700 if it is looser.
pub fn ensure_private_dir(dir: &Path) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
        fs::DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
        if let Ok(md) = fs::metadata(dir) {
            if md.permissions().mode() & 0o077 != 0 {
                let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o700));
            }
        }
        Ok(())
    }
    #[cfg(not(unix))]
    {
        fs::create_dir_all(dir)
    }
}

fn tmp_name(file: &Path) -> PathBuf {
    let name = file.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    file.with_file_name(format!(".{name}.{}.tmp", std::process::id()))
}

/// Creates `path` as a new private file (fails if it exists; never follows a symlink on Unix).
pub(crate) fn create_private_new(path: &Path) -> io::Result<fs::File> {
    let mut o = OpenOptions::new();
    o.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        o.mode(0o600).custom_flags(libc::O_NOFOLLOW);
    }
    o.open(path)
}

/// Writes a file only this user can read, atomically (it never exists with looser permissions).
pub(crate) fn write_private(file: &Path, data: &[u8]) -> io::Result<()> {
    let tmp = tmp_name(file);
    let _ = fs::remove_file(&tmp);
    let result = (|| {
        let mut f = create_private_new(&tmp)?;
        f.write_all(data)?;
        f.sync_all()?;
        drop(f);
        fs::rename(&tmp, file)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}
