use super::downloader::Downloader;
use super::files::{atomic_move, identity_of, sha256_of_file, Stamp, StampFile};
use super::integrity::{verify_before_load, IntegrityError};
use super::manifest::{bundled, Manifest, ModelEntry, ModelError};
use crate::{fsutil, paths};
use serde::Serialize;
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

/// What the UI shows.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "state", rename_all = "camelCase")]
pub enum Status {
    /// Every model file is verified and in place.
    Ready,
    /// Checking files.
    Loading,
    /// Downloading. `progress` is 0..=1 over the bytes of all files being downloaded.
    Downloading { progress: f64, detail: String },
    /// Something failed; the text is short and has no file paths.
    Error(String),
}

/// Lets another thread stop a running [`ModelManager::ensure_all`]. Clone it freely.
#[derive(Debug, Clone, Default)]
pub struct CancelToken(Arc<AtomicBool>);

impl CancelToken {
    pub fn new() -> Self {
        Self::default()
    }
    /// Stops the running download; `ensure_all` returns `ModelError::Cancelled`.
    pub fn cancel(&self) {
        self.0.store(true, Ordering::SeqCst);
    }
    pub fn is_cancelled(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }
    pub(crate) fn reset(&self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

/// Makes sure every model file in the manifest is on disk, downloading and verifying what is missing.
///
/// - A file is "present" when its size and SHA-256 match the manifest. The check runs once; the result is
///   cached in a stamp file keyed by size, mtime, ctime and inode (file index on Windows).
/// - Missing files download over HTTPS (redirects too) to a `.part` file, resume if a `.part` is left over,
///   are checked for size and SHA-256, and only then moved into place atomically.
/// - Entries whose hash is still "TODO" are refused (the dev switch is crate-internal, so a release build
///   cannot turn pinning off).
pub struct ModelManager {
    manifest: Manifest,
    models_dir: PathBuf,
    allow_unpinned: bool,
    allow_insecure_loopback: bool,
    hash_count: AtomicUsize,
    cancel: CancelToken,
    running: Mutex<()>,
}

impl ModelManager {
    /// A manager that always requires pinned hashes and HTTPS.
    pub fn new(manifest: Manifest, models_dir: impl Into<PathBuf>) -> Self {
        Self::with_options(manifest, models_dir.into(), false, false)
    }

    /// A manager for the bundled manifest and the default folder ([`paths::models_dir`]).
    pub fn bundled() -> Self {
        Self::new(bundled(), paths::models_dir())
    }

    pub(crate) fn with_options(manifest: Manifest, models_dir: PathBuf, allow_unpinned: bool, allow_insecure_loopback: bool) -> Self {
        ModelManager {
            manifest,
            models_dir,
            allow_unpinned,
            allow_insecure_loopback,
            hash_count: AtomicUsize::new(0),
            cancel: CancelToken::new(),
            running: Mutex::new(()),
        }
    }

    pub fn manifest(&self) -> &Manifest {
        &self.manifest
    }

    pub fn models_dir(&self) -> &Path {
        &self.models_dir
    }

    /// A handle to stop a running `ensure_all` from another thread.
    pub fn cancel_token(&self) -> CancelToken {
        self.cancel.clone()
    }

    /// How many files this manager has hashed so far (the stamp cache keeps this at 0 on a normal launch).
    pub fn hash_count(&self) -> usize {
        self.hash_count.load(Ordering::SeqCst)
    }

    /// Where a model file will be (or is). None for an unknown id. Call `ensure_all` first.
    pub fn file_path(&self, id: &str) -> Option<PathBuf> {
        self.manifest.entry(id).map(|e| e.path_in(&self.models_dir))
    }

    /// The last check before a model is loaded (see [`verify_before_load`]).
    pub fn verify_before_load(&self, file: &Path) -> Result<(), IntegrityError> {
        verify_before_load(file, &self.models_dir, Some(&self.manifest))
    }

    /// Checks every file and downloads what is missing. **Blocks** until done: run it on a worker thread.
    /// `progress` gets every status change (`Loading`, `Downloading{..}`, then `Ready` or `Error(text)`).
    /// Calling it again from another thread while it runs waits, then finds everything in place.
    pub fn ensure_all<F: FnMut(Status)>(&self, mut progress: F) -> Result<(), ModelError> {
        let _running = self.running.lock().unwrap_or_else(|p| p.into_inner());
        self.cancel.reset();
        progress(Status::Loading);
        match self.run(&mut progress) {
            Ok(()) => {
                progress(Status::Ready);
                Ok(())
            }
            Err(ModelError::Cancelled) => {
                progress(Status::Error("Model download was cancelled.".to_string()));
                Err(ModelError::Cancelled)
            }
            Err(e) => {
                progress(Status::Error(format!(
                    "Model download failed: {}. Check the internet connection and reopen JustSayIt.",
                    short_error(&e)
                )));
                Err(e)
            }
        }
    }

    fn run(&self, progress: &mut dyn FnMut(Status)) -> Result<(), ModelError> {
        fsutil::ensure_private_dir(&self.models_dir)?;
        let mut stamps = StampFile::load(&self.models_dir);
        let mut missing: Vec<&ModelEntry> = Vec::new();
        for e in &self.manifest.entries {
            if self.is_present(e, &mut stamps)? {
                continue;
            }
            missing.push(e);
        }
        stamps.save();
        if missing.is_empty() {
            return Ok(());
        }
        for e in &missing {
            if !e.is_pinned() && !self.allow_unpinned {
                return Err(ModelError::NotPinned(e.id.clone()));
            }
        }

        // Weighted by bytes. Unknown sizes (unpinned dev entries) count as 1 until the server tells us.
        let mut totals: HashMap<String, u64> = missing.iter().map(|e| (e.id.clone(), e.bytes.unwrap_or(1))).collect();
        let mut done: HashMap<String, u64> = missing.iter().map(|e| (e.id.clone(), 0)).collect();
        let fraction = |totals: &HashMap<String, u64>, done: &HashMap<String, u64>| {
            let sum: u64 = totals.values().sum();
            let got: u64 = done.values().sum();
            if sum > 0 { (got as f64 / sum as f64).min(1.0) } else { 0.0 }
        };
        for e in &missing {
            if self.cancel.is_cancelled() {
                return Err(ModelError::Cancelled);
            }
            let detail = label_for(&e.id);
            progress(Status::Downloading { progress: fraction(&totals, &done), detail: detail.clone() });
            self.install(e, &mut |received, total| {
                if let Some(t) = total.filter(|&t| t > 0) {
                    totals.insert(e.id.clone(), t);
                }
                done.insert(e.id.clone(), received);
                progress(Status::Downloading { progress: fraction(&totals, &done), detail: detail.clone() });
            })?;
            let t = totals[&e.id];
            done.insert(e.id.clone(), t);
            progress(Status::Downloading { progress: fraction(&totals, &done), detail: detail.clone() });
            if e.is_pinned() {
                if let Some(id) = identity_of(&e.path_in(&self.models_dir)) {
                    stamps.stamps.insert(e.relative_path.clone(), Stamp::new(&id, &e.sha256));
                    stamps.save();
                }
            }
        }
        Ok(())
    }

    /// True when the file is there and matches the manifest (using the stamp cache when it can).
    fn is_present(&self, e: &ModelEntry, stamps: &mut StampFile) -> Result<bool, ModelError> {
        let path = e.path_in(&self.models_dir);
        let Some(id) = identity_of(&path) else { return Ok(false) };
        let (true, Some(bytes)) = (e.is_pinned(), e.bytes) else { return Ok(false) }; // an unverifiable file is never "present"
        if id.size != bytes {
            return Ok(false);
        }
        if let Some(s) = stamps.stamps.get(&e.relative_path) {
            if s.sha256 == e.sha256 && s.matches(&id) {
                return Ok(true);
            }
        }
        self.hash_count.fetch_add(1, Ordering::SeqCst);
        let digest = sha256_of_file(&path)?;
        if digest != e.sha256 || identity_of(&path) != Some(id) {
            return Ok(false); // wrong, or changed while hashing
        }
        stamps.stamps.insert(e.relative_path.clone(), Stamp::new(&id, &e.sha256));
        Ok(true)
    }

    /// Downloads one entry to `<path>.part`, verifies it and moves it into place.
    fn install(&self, e: &ModelEntry, progress: &mut dyn FnMut(u64, Option<u64>)) -> Result<(), ModelError> {
        let dest = e.path_in(&self.models_dir);
        let mut part_name = dest.file_name().map(|n| n.to_os_string()).unwrap_or_default();
        part_name.push(".part");
        let part = dest.with_file_name(part_name);
        if let Some(dir) = dest.parent() {
            fsutil::ensure_private_dir(dir)?;
        }
        let mut attempt = 0;
        loop {
            attempt += 1;
            let mut dl = Downloader::new(part.clone(), e.bytes, self.allow_insecure_loopback, self.cancel.clone());
            let result = dl
                .download(&e.id, &e.url, progress)
                .and_then(|()| self.verify_part(e, &part))
                .and_then(|()| atomic_move(&part, &dest).map_err(ModelError::from));
            match result {
                Ok(()) => return Ok(()),
                Err(err) => {
                    match &err {
                        ModelError::HashMismatch { .. } | ModelError::SizeMismatch { .. } | ModelError::TooLarge { .. } => {
                            let _ = fs::remove_file(&part); // never keep a bad file
                            // A resumed file may have been glued to a changed upstream: try once from scratch.
                            if attempt == 1 && dl.resumed {
                                continue;
                            }
                        }
                        ModelError::HttpStatus(416) => {
                            let _ = fs::remove_file(&part); // our partial file does not fit: start over once
                            if attempt == 1 {
                                continue;
                            }
                        }
                        _ => {}
                    }
                    return Err(err);
                }
            }
        }
    }

    /// Size and SHA-256 of the finished `.part` file against the manifest. Unpinned entries (dev) only need to be non-empty.
    fn verify_part(&self, e: &ModelEntry, part: &Path) -> Result<(), ModelError> {
        let id = identity_of(part).filter(|i| i.size > 0).ok_or_else(|| ModelError::SizeMismatch { id: e.id.clone() })?;
        let (true, Some(bytes)) = (e.is_pinned(), e.bytes) else {
            return if self.allow_unpinned { Ok(()) } else { Err(ModelError::NotPinned(e.id.clone())) };
        };
        if id.size != bytes {
            return Err(ModelError::SizeMismatch { id: e.id.clone() });
        }
        self.hash_count.fetch_add(1, Ordering::SeqCst);
        if sha256_of_file(part)? != e.sha256 {
            return Err(ModelError::HashMismatch { id: e.id.clone() });
        }
        Ok(())
    }
}

pub(crate) fn label_for(id: &str) -> String {
    match id {
        "vad" => "Voice detection model".to_string(),
        "sensevoice" | "sensevoice-tokens" => "Speech model (Chinese, Cantonese, Japanese, Korean)".to_string(),
        "whisper" => "Speech model (all other languages)".to_string(),
        "llm" => "Cleanup model".to_string(),
        other => format!("Model {other}"),
    }
}

/// One line for the UI: no home-folder path, not endless.
pub(crate) fn short_error(e: &ModelError) -> String {
    let text = e.to_string();
    let home = dirs::home_dir().map(|h| h.to_string_lossy().into_owned());
    let text = match home {
        Some(h) if !h.is_empty() => text.replace(&h, "~"),
        _ => text,
    };
    let one_line = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut short: String = one_line.chars().take(200).collect();
    while short.ends_with('.') {
        short.pop();
    }
    short
}
