//! Small safe file helpers for the stores (port of `PrivateFiles.swift`).
//!
//! On Windows the per-user `%APPDATA%` folder is private to the user by its inherited ACL (user, SYSTEM,
//! administrators), so there are no mode bits to tighten. What is kept from the Mac code: atomic writes (a temporary
//! file in the same folder, flushed, then renamed over the target: the file never exists half written), a size cap
//! when reading, symlinks and non-regular files counted as missing, and "move an unreadable file aside, never
//! overwrite it with an empty one".

use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

#[derive(Debug)]
pub enum ReadResult {
    Missing,
    TooLarge,
    Data(Vec<u8>),
}

/// Reads a regular file, at most `max_bytes`. A symlink or anything but a regular file counts as missing; a bigger file
/// is `TooLarge` and is not read into memory.
pub fn read_capped(file: &Path, max_bytes: u64) -> ReadResult {
    let Ok(meta) = fs::symlink_metadata(file) else { return ReadResult::Missing };
    if !meta.file_type().is_file() {
        return ReadResult::Missing;
    }
    if meta.len() > max_bytes {
        return ReadResult::TooLarge;
    }
    let Ok(f) = fs::File::open(file) else { return ReadResult::Missing };
    let mut data = Vec::new();
    if f.take(max_bytes + 1).read_to_end(&mut data).is_err() {
        return ReadResult::Missing;
    }
    if data.len() as u64 > max_bytes {
        ReadResult::TooLarge
    } else {
        ReadResult::Data(data)
    }
}

fn random_hex() -> String {
    uuid::Uuid::new_v4().simple().to_string()[..16].to_string()
}

/// Writes `text` to `file` atomically: a temporary file with a random name in the same folder, created exclusively,
/// written in full, flushed to the disk, then renamed over the target. The temporary file is removed on any error.
pub fn write_private(text: &str, file: &Path) -> std::io::Result<()> {
    let dir = file.parent().unwrap_or(Path::new("."));
    fs::create_dir_all(dir)?;
    let name = file.file_name().and_then(|n| n.to_str()).unwrap_or("file");
    let tmp = dir.join(format!(".{}.{}.tmp", name, random_hex()));
    let result = (|| {
        let mut f = fs::OpenOptions::new().write(true).create_new(true).open(&tmp)?;
        f.write_all(text.as_bytes())?;
        f.sync_all()?;
        drop(f);
        fs::rename(&tmp, file)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

fn exists_no_follow(p: &Path) -> bool {
    fs::symlink_metadata(p).is_ok()
}

/// Keeps an unreadable store file aside instead of overwriting it with an empty one: `<name>.unreadable.json`, or
/// `<name>.unreadable-<unix time>[-n].json` when that name is already taken, so an earlier copy is never replaced.
/// `history.json` -> `history.unreadable.json`.
pub fn move_aside_unreadable(file: &Path) {
    let dir = file.parent().unwrap_or(Path::new("."));
    let stem = file.file_stem().and_then(|s| s.to_str()).unwrap_or("file");
    let mut aside: PathBuf = dir.join(format!("{stem}.unreadable.json"));
    if exists_no_follow(&aside) {
        let ts = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
        let mut n = 0;
        loop {
            aside = dir.join(format!("{stem}.unreadable-{ts}{}.json", if n == 0 { String::new() } else { format!("-{n}") }));
            n += 1;
            if !exists_no_follow(&aside) || n >= 1000 {
                break;
            }
        }
    }
    let _ = fs::rename(file, aside);
}

/// `<stem>.unreadable[-<time>].json` and stale `.<name>.*.tmp` files (a write that was cut short) next to `file`.
pub fn remove_leftovers(file: &Path) {
    let dir = file.parent().unwrap_or(Path::new("."));
    let Ok(rd) = fs::read_dir(dir) else { return };
    let name = file.file_name().and_then(|n| n.to_str()).unwrap_or("");
    let stem = file.file_stem().and_then(|n| n.to_str()).unwrap_or("");
    let tmp_prefix = format!(".{name}.");
    let unreadable_prefix = format!("{stem}.unreadable");
    for e in rd.flatten() {
        let n = e.file_name().to_string_lossy().to_string();
        if (n.starts_with(&unreadable_prefix) && n.ends_with(".json")) || (n.starts_with(&tmp_prefix) && n.ends_with(".tmp")) {
            let _ = fs::remove_file(e.path());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn atomic_write_and_read() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("a.json");
        write_private("hello", &f).unwrap();
        write_private("hello again", &f).unwrap();
        match read_capped(&f, 1000) {
            ReadResult::Data(b) => assert_eq!(b, b"hello again"),
            other => panic!("{other:?}"),
        }
        let names: Vec<_> = fs::read_dir(d.path()).unwrap().flatten().map(|e| e.file_name().to_string_lossy().to_string()).collect();
        assert_eq!(names, ["a.json"], "no temp file is left behind");
    }

    #[test]
    fn read_cap_and_missing() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("big.json");
        fs::write(&f, vec![b'x'; 100]).unwrap();
        assert!(matches!(read_capped(&f, 50), ReadResult::TooLarge));
        assert!(matches!(read_capped(&f, 100), ReadResult::Data(_)));
        assert!(matches!(read_capped(&d.path().join("nope"), 50), ReadResult::Missing));
        assert!(matches!(read_capped(d.path(), 50), ReadResult::Missing), "a folder is not a file");
    }

    #[test]
    fn unreadable_files_are_never_replaced() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("history.json");
        for round in 0..2 {
            fs::write(&f, format!("{{broken {round}")).unwrap();
            move_aside_unreadable(&f);
        }
        let names: Vec<_> = fs::read_dir(d.path()).unwrap().flatten().map(|e| e.file_name().to_string_lossy().to_string()).collect();
        assert_eq!(names.iter().filter(|n| n.starts_with("history.unreadable")).count(), 2);
        assert!(!names.contains(&"history.json".to_string()));
        fs::write(d.path().join(".history.json.abc123.tmp"), "x").unwrap();
        remove_leftovers(&f);
        assert!(fs::read_dir(d.path()).unwrap().next().is_none(), "unreadable copies and temp files are removed");
    }
}
