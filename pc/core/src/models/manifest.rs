use serde::{Deserialize, Serialize};
use std::fmt;
use std::path::{Path, PathBuf};

/// `models.json` of the Swift package, embedded at compile time (one source of truth).
const MODELS_JSON: &str = include_str!("../../../../app/Packages/JSICore/Sources/JSICore/Resources/models.json");

/// One downloadable model file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelEntry {
    /// Stable name: `vad`, `sensevoice`, `sensevoice-tokens`, `whisper`, `llm`.
    pub id: String,
    /// HTTPS address, pinned to a commit or release.
    pub url: String,
    /// Lowercase hex SHA-256 of the file, or "TODO" until it is filled in.
    pub sha256: String,
    /// Exact size in bytes, or None while the manifest says "TODO".
    pub bytes: Option<u64>,
    /// Where the file goes, relative to the models folder (always with `/`).
    pub relative_path: String,
}

impl ModelEntry {
    pub fn new(id: &str, url: &str, sha256: &str, bytes: Option<u64>, relative_path: &str) -> Self {
        ModelEntry { id: id.into(), url: url.into(), sha256: sha256.into(), bytes, relative_path: relative_path.into() }
    }

    /// True when both the hash and the size are real values, so the file can be verified.
    pub fn is_pinned(&self) -> bool {
        self.bytes.is_some() && is_sha256(&self.sha256)
    }

    /// The file's place inside `models_dir`.
    pub fn path_in(&self, models_dir: &Path) -> PathBuf {
        let mut p = models_dir.to_path_buf();
        for part in self.relative_path.split('/') {
            p.push(part);
        }
        p
    }
}

pub(crate) fn is_sha256(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct RawEntry {
    id: String,
    url: String,
    sha256: String,
    bytes: serde_json::Value,
    relative_path: String,
}

/// The list of model files the app needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Manifest {
    pub entries: Vec<ModelEntry>,
}

impl Manifest {
    pub fn new(entries: Vec<ModelEntry>) -> Self {
        Manifest { entries }
    }

    /// Parses a manifest (a JSON array of entries). Rejects duplicate ids and unsafe relative paths.
    pub fn from_json(json: &str) -> Result<Manifest, ModelError> {
        let raw: Vec<RawEntry> =
            serde_json::from_str(json).map_err(|e| ModelError::InvalidManifest(format!("bad JSON: {}", e.classify_name())))?;
        let mut entries: Vec<ModelEntry> = Vec::new();
        for r in raw {
            if entries.iter().any(|e| e.id == r.id) {
                return Err(ModelError::InvalidManifest(format!("duplicate id {}", r.id)));
            }
            let comps: Vec<&str> = r.relative_path.split('/').collect();
            if r.relative_path.is_empty()
                || r.relative_path.starts_with('/')
                || comps.iter().any(|c| c.is_empty() || *c == ".." || *c == ".")
                // Windows: a backslash or a drive colon would walk out of the models folder.
                || r.relative_path.contains(['\\', ':'])
            {
                return Err(ModelError::InvalidManifest(format!("unsafe path for {}", r.id)));
            }
            let hash = r.sha256.trim().to_lowercase();
            entries.push(ModelEntry {
                id: r.id,
                url: r.url,
                sha256: if hash == "todo" { "TODO".to_string() } else { hash },
                bytes: r.bytes.as_u64(), // "TODO" (a string) -> None
                relative_path: r.relative_path,
            });
        }
        Ok(Manifest { entries })
    }

    /// The entry with this id.
    pub fn entry(&self, id: &str) -> Option<&ModelEntry> {
        self.entries.iter().find(|e| e.id == id)
    }
}

trait ClassifyName {
    fn classify_name(&self) -> &'static str;
}
impl ClassifyName for serde_json::Error {
    fn classify_name(&self) -> &'static str {
        match self.classify() {
            serde_json::error::Category::Io => "io",
            serde_json::error::Category::Syntax => "syntax",
            serde_json::error::Category::Data => "data",
            serde_json::error::Category::Eof => "eof",
        }
    }
}

/// The manifest shipped with the app (`models.json` of the Swift package).
pub fn bundled() -> Manifest {
    Manifest::from_json(MODELS_JSON).expect("the bundled models.json is valid (checked by a unit test)")
}

/// Errors from the model manifest and downloader. `Display` is short and has no file paths, fit for the UI.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ModelError {
    ManifestMissing,
    InvalidManifest(String),
    NotPinned(String),
    InsecureUrl(String),
    InsecureRedirect,
    HttpStatus(u16),
    SizeMismatch { id: String },
    HashMismatch { id: String },
    TooLarge { id: String },
    Cancelled,
    /// A network failure (connection, TLS, timeout), without the address.
    Network(String),
    /// A disk failure, without the path.
    Io(String),
}

impl fmt::Display for ModelError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ModelError::ManifestMissing => write!(f, "model list is missing"),
            ModelError::InvalidManifest(why) => write!(f, "invalid model list ({why})"),
            ModelError::NotPinned(id) => write!(f, "{id} has no pinned hash, refusing to install it"),
            ModelError::InsecureUrl(id) => write!(f, "{id} is not an HTTPS address"),
            ModelError::InsecureRedirect => write!(f, "refused a redirect to a non-HTTPS address"),
            ModelError::HttpStatus(code) => write!(f, "server answered HTTP {code}"),
            ModelError::SizeMismatch { id } => write!(f, "{id} has the wrong size"),
            ModelError::HashMismatch { id } => write!(f, "{id} failed its integrity check"),
            ModelError::TooLarge { id } => write!(f, "{id} is larger than expected"),
            ModelError::Cancelled => write!(f, "cancelled"),
            ModelError::Network(m) => write!(f, "network problem ({m})"),
            ModelError::Io(m) => write!(f, "disk problem ({m})"),
        }
    }
}

impl std::error::Error for ModelError {}

impl From<std::io::Error> for ModelError {
    fn from(e: std::io::Error) -> Self {
        // Kind only: the OS message can contain the file path.
        ModelError::Io(format!("{:?}", e.kind()))
    }
}
