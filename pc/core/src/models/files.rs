//! File checks used by the `ModelManager`: hashing, file identity (never following symlinks / reparse points)
//! and the stamp file that remembers a file was verified.

use crate::fsutil;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};

/// SHA-256 of a file as lowercase hex, read in 4 MB pieces so a 3 GB model never sits in memory.
pub(crate) fn sha256_of_file(path: &Path) -> io::Result<String> {
    let mut f = File::open(path)?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 4 << 20];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(hex(&h.finalize()))
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    const D: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        s.push(D[(b >> 4) as usize] as char);
        s.push(D[(b & 15) as usize] as char);
    }
    s
}

/// What the file system says about one file. Taken without following links, so a symlink (or on Windows any
/// reparse point: symlink, junction, mount point) is never followed and never accepted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileIdentity {
    pub size: u64,
    pub mtime_ns: i64,
    /// Inode change time (Unix) / NTFS ChangeTime (Windows). Unlike mtime it cannot be set back by the file's
    /// owner, so a swap that keeps size and mtime still shows up here.
    pub ctime_ns: i64,
    /// Inode number (Unix) / file index (Windows).
    pub inode: u64,
}

/// Size, mtime, ctime and inode (file index on Windows) of a regular file, or None if it is missing, a symlink
/// or reparse point, or anything but a regular file.
pub(crate) fn identity_of(path: &Path) -> Option<FileIdentity> {
    identity_impl(path)
}

#[cfg(unix)]
fn identity_impl(path: &Path) -> Option<FileIdentity> {
    use std::os::unix::fs::MetadataExt;
    let md = fs::symlink_metadata(path).ok()?; // lstat
    if !md.file_type().is_file() {
        return None;
    }
    Some(FileIdentity {
        size: md.size(),
        mtime_ns: md.mtime() * 1_000_000_000 + md.mtime_nsec(),
        ctime_ns: md.ctime() * 1_000_000_000 + md.ctime_nsec(),
        inode: md.ino(),
    })
}

#[cfg(windows)]
fn identity_impl(path: &Path) -> Option<FileIdentity> {
    use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::Storage::FileSystem::{
        FileBasicInfo, GetFileInformationByHandle, GetFileInformationByHandleEx, BY_HANDLE_FILE_INFORMATION,
        FILE_ATTRIBUTE_REPARSE_POINT, FILE_BASIC_INFO, FILE_FLAG_OPEN_REPARSE_POINT,
    };
    // Windows epoch (1601) -> Unix epoch, in 100 ns ticks.
    const EPOCH_DIFF: i64 = 116_444_736_000_000_000;
    let md = fs::symlink_metadata(path).ok()?;
    if md.file_type().is_symlink() || md.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 || !md.file_type().is_file() {
        return None;
    }
    // Open the file itself (not what a reparse point points to) to read the file index and change time.
    let f = fs::OpenOptions::new().read(true).custom_flags(FILE_FLAG_OPEN_REPARSE_POINT).open(path).ok()?;
    let h = f.as_raw_handle();
    // SAFETY: `h` is a valid open handle for the lifetime of `f`; the structs are plain data that the calls fill in.
    unsafe {
        let mut info: BY_HANDLE_FILE_INFORMATION = std::mem::zeroed();
        if GetFileInformationByHandle(h as _, &mut info) == 0 {
            return None;
        }
        if info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return None;
        }
        let mut basic: FILE_BASIC_INFO = std::mem::zeroed();
        let ok = GetFileInformationByHandleEx(
            h as _,
            FileBasicInfo,
            &mut basic as *mut FILE_BASIC_INFO as *mut _,
            std::mem::size_of::<FILE_BASIC_INFO>() as u32,
        );
        let ticks = |t: i64| (t - EPOCH_DIFF).saturating_mul(100);
        let mtime = ((info.ftLastWriteTime.dwHighDateTime as i64) << 32) | info.ftLastWriteTime.dwLowDateTime as i64;
        let ctime = if ok != 0 { basic.ChangeTime } else { mtime };
        Some(FileIdentity {
            size: ((info.nFileSizeHigh as u64) << 32) | info.nFileSizeLow as u64,
            mtime_ns: ticks(mtime),
            ctime_ns: ticks(ctime),
            inode: ((info.nFileIndexHigh as u64) << 32) | info.nFileIndexLow as u64,
        })
    }
}

#[cfg(not(any(unix, windows)))]
fn identity_impl(path: &Path) -> Option<FileIdentity> {
    let md = fs::symlink_metadata(path).ok()?;
    if !md.file_type().is_file() {
        return None;
    }
    let t = md.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_nanos() as i64;
    Some(FileIdentity { size: md.len(), mtime_ns: t, ctime_ns: t, inode: 0 })
}

/// What was true of a file when its hash last matched the manifest.
/// `ctime_ns` and `inode` are optional so that a stamp file written by an older version still decodes; such a
/// stamp never matches, which costs one re-hash.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Stamp {
    pub size: u64,
    pub mtime_ns: i64,
    pub sha256: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ctime_ns: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub inode: Option<u64>,
}

impl Stamp {
    pub fn new(id: &FileIdentity, sha256: &str) -> Stamp {
        Stamp {
            size: id.size,
            mtime_ns: id.mtime_ns,
            sha256: sha256.to_string(),
            ctime_ns: Some(id.ctime_ns),
            inode: Some(id.inode),
        }
    }

    /// True when the file is still the one that was hashed: same size, mtime, ctime and inode.
    pub fn matches(&self, id: &FileIdentity) -> bool {
        self.size == id.size
            && self.mtime_ns == id.mtime_ns
            && self.ctime_ns == Some(id.ctime_ns)
            && self.inode == Some(id.inode)
    }
}

/// `<models>/.verified.json`: relative path -> stamp. A file whose identity still matches its stamp
/// is not hashed again, so start-up does not read 3 GB every launch.
pub(crate) struct StampFile {
    pub path: PathBuf,
    pub stamps: BTreeMap<String, Stamp>,
}

impl StampFile {
    pub fn load(dir: &Path) -> StampFile {
        let path = dir.join(".verified.json");
        let stamps = fs::read(&path)
            .ok()
            .and_then(|d| serde_json::from_slice::<BTreeMap<String, Stamp>>(&d).ok())
            .unwrap_or_default();
        StampFile { path, stamps }
    }

    /// Best effort: a stamp that cannot be saved only costs a re-hash next time.
    pub fn save(&self) {
        let Ok(data) = serde_json::to_vec(&self.stamps) else { return };
        let _ = fsutil::write_private(&self.path, &data);
    }
}

/// Atomically moves `from` onto `to` (same folder, so same volume).
pub(crate) fn atomic_move(from: &Path, to: &Path) -> io::Result<()> {
    fs::rename(from, to)
}
