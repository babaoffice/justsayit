//! Model files: the pinned manifest, the downloader, the integrity checks. Port of `ModelManifest.swift`,
//! `ModelManager.swift`, `FileDownloader.swift`, `ModelFiles.swift` and `ModelIntegrity.swift`.
//!
//! Networking is **blocking** `reqwest` with rustls: call [`ModelManager::ensure_all`] from a worker thread
//! (for example `std::thread::spawn` or Tauri's `spawn_blocking`); progress comes through the callback and a
//! [`CancelToken`] stops it. No async runtime is needed.

mod downloader;
mod files;
mod integrity;
mod manager;
mod manifest;

pub use files::{FileIdentity, Stamp};
pub use integrity::{verify_before_load, IntegrityError};
pub use manager::{CancelToken, ModelManager, Status};
pub use manifest::{bundled, Manifest, ModelEntry, ModelError};

#[cfg(test)]
pub(crate) mod test_support;
#[cfg(test)]
mod tests;
