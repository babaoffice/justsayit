use super::files::{identity_of, sha256_of_file, Stamp, StampFile};
use super::manifest::{bundled, Manifest};
use std::fmt;
use std::path::Path;
use std::sync::Mutex;

/// Why a model file was refused right before loading. `Display` is short and has no file paths.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum IntegrityError {
    Missing(String),
    NotInManifest(String),
    NotPinned(String),
    Changed(String),
}

impl fmt::Display for IntegrityError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            IntegrityError::Missing(n) => write!(f, "{n} model file is missing or is not a regular file"),
            IntegrityError::NotInManifest(n) => write!(f, "{n} model file is not in the model list"),
            IntegrityError::NotPinned(n) => write!(f, "{n} model has no pinned hash"),
            IntegrityError::Changed(n) => write!(f, "{n} model file changed after it was verified"),
        }
    }
}

impl std::error::Error for IntegrityError {}

static LOCK: Mutex<()> = Mutex::new(());

/// A last check, right before a model is loaded: the file on disk must still be the one that was verified.
///
/// The `ModelManager` hashes each file once and records its size, mtime, ctime and inode (file index on Windows)
/// in `.verified.json`. This compares the file with that record (one `lstat`, no reading). If it differs, or there
/// is no record, the file is hashed again and loaded only when the hash matches the manifest; a replaced or edited
/// file is refused. A symlink (or reparse point) is refused as "missing".
///
/// `manifest`: None uses the bundled manifest. `file` must be a path under `models_dir` that the manifest lists.
pub fn verify_before_load(file: &Path, models_dir: &Path, manifest: Option<&Manifest>) -> Result<(), IntegrityError> {
    let owned;
    let manifest = match manifest {
        Some(m) => m,
        None => {
            owned = bundled();
            &owned
        }
    };
    let Some(entry) = manifest.entries.iter().find(|e| e.path_in(models_dir) == file) else {
        return Err(IntegrityError::NotInManifest(
            file.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
        ));
    };
    let name = entry.id.clone();
    let Some(id) = identity_of(file) else { return Err(IntegrityError::Missing(name)) };
    let (true, Some(bytes)) = (entry.is_pinned(), entry.bytes) else {
        // development builds: an unpinned entry is only checked for being a regular file
        return if cfg!(debug_assertions) { Ok(()) } else { Err(IntegrityError::NotPinned(name)) };
    };
    if id.size != bytes {
        return Err(IntegrityError::Changed(name));
    }

    let _guard = LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let mut stamps = StampFile::load(models_dir);
    if let Some(s) = stamps.stamps.get(&entry.relative_path) {
        if s.sha256 == entry.sha256 && s.matches(&id) {
            return Ok(());
        }
    }

    // The file differs from the record: read it again.
    match sha256_of_file(file) {
        Ok(d) if d == entry.sha256 && identity_of(file) == Some(id) => {} // and was not swapped while it was read
        _ => return Err(IntegrityError::Changed(name)),
    }
    stamps.stamps.insert(entry.relative_path.clone(), Stamp::new(&id, &entry.sha256));
    stamps.save();
    Ok(())
}
