//! `jsi-engine`: the JustSayIt speech engine for Windows and Linux (and macOS, for testing).
//!
//! A port of `app/Sources/JSIEngine` (SpeechEngine, SherpaBackend, WhisperBackend, LlamaBackend):
//!
//! ```text
//! 16 kHz mono f32 -> Silero VAD (sherpa-onnx, gain + extend, 0.2 s padding)
//!                 -> language: Whisper detects on the first 9 s            (jsi-whisper-host process)
//!                 -> zh / yue: SenseVoice (sherpa-onnx)   else: Whisper large-v3-turbo with the vocabulary as prompt
//!                 -> Hans->Hant (zh/yue), sanitise, hallucination filter     (jsi-core)
//!                 -> cleanup model (llama.cpp, prompt-prefix cache, prompt-lookup drafting) + guard   (jsi-core)
//! ```
//!
//! Whisper runs in a separate process (`jsi-whisper-host`, package `pc/engine/whisper-host`) because whisper.cpp and
//! llama.cpp bundle different ggml versions that cannot share one executable. The host binary must sit beside the
//! application executable (or be named by `$JSI_WHISPER_HOST`). Without it the engine still runs: SenseVoice
//! transcribes everything and the engine reports "Whisper host not found" in [`Readiness::errors`].

mod llama;
mod vad;
mod wav;
mod whisper_client;

pub use jsi_core::prompts::Mode;
pub use wav::samples_from_wav;

use jsi_core::models::{self, IntegrityError, Manifest, ModelEntry};
use jsi_core::{guard, is_chinese, paths, prompts, route, text, vocab};
use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

// ---------------------------------------------------------------------------------------------------------------
// Errors

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EngineError {
    LoadFailed(String),
    NotReady(String),
    BadAudio(String),
}

impl fmt::Display for EngineError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            EngineError::LoadFailed(w) => write!(f, "Could not load the {w} model"),
            EngineError::NotReady(w) => write!(f, "{w}"),
            EngineError::BadAudio(w) => write!(f, "Bad audio: {w}"),
        }
    }
}

impl std::error::Error for EngineError {}
pub type Result<T> = std::result::Result<T, EngineError>;

// ---------------------------------------------------------------------------------------------------------------
// Configuration

/// Which GPU backend to use. The backend itself is a build-time choice (cargo features `metal` / `vulkan` / `cuda`);
/// at run time this only says GPU or not: `Cpu` forces CPU, everything else uses whatever the build has (and falls
/// back to CPU when the build has no GPU backend or no usable device).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Gpu {
    #[default]
    Auto,
    Cpu,
    Vulkan,
    Cuda,
    Metal,
}

/// The cleanup model. Its file lives in `<models_dir>/<relative_path>`.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum CleanupModel {
    /// Qwen3-4B-Instruct-2507 Q4_K_M (2.5 GB): the Mac app's model. For machines with a GPU.
    #[default]
    Qwen3_4b,
    /// Qwen3-1.7B Q4_K_M (1.1 GB): for CPU-only PCs (4B on CPU is about 3-5 s per sentence).
    Qwen3_1_7b,
    /// Any ChatML GGUF in the models folder. Not in the manifest, so it is refused in release builds.
    Custom { relative_path: String, no_think: bool },
}

impl CleanupModel {
    /// The model to use when nothing else is chosen: 4B with a GPU, 1.7B without.
    pub fn recommended(gpu_available: bool) -> CleanupModel {
        if gpu_available { CleanupModel::Qwen3_4b } else { CleanupModel::Qwen3_1_7b }
    }

    /// File path relative to the models folder (always with `/`).
    pub fn relative_path(&self) -> &str {
        match self {
            CleanupModel::Qwen3_4b => "llm/Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
            CleanupModel::Qwen3_1_7b => "llm/Qwen3-1.7B-Q4_K_M.gguf",
            CleanupModel::Custom { relative_path, .. } => relative_path,
        }
    }

    /// Qwen3 (hybrid) thinks before it answers unless the prompt already holds an empty think block; the
    /// 2507 Instruct build never thinks.
    pub fn no_think(&self) -> bool {
        match self {
            CleanupModel::Qwen3_4b => false,
            CleanupModel::Qwen3_1_7b => true,
            CleanupModel::Custom { no_think, .. } => *no_think,
        }
    }

    /// The manifest line for this model, for `models.json` and the downloader. The 4B is already in
    /// `models.json` (id `llm`); the 1.7B is new (id `llm-small`), pinned to the HF commit shown.
    pub fn manifest_entry(&self) -> Option<ModelEntry> {
        match self {
            CleanupModel::Qwen3_4b => models::bundled().entry("llm").cloned(),
            CleanupModel::Qwen3_1_7b => Some(ModelEntry::new(
                "llm-small",
                "https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/d7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_K_M.gguf",
                "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897",
                Some(1_107_409_472),
                "llm/Qwen3-1.7B-Q4_K_M.gguf",
            )),
            CleanupModel::Custom { .. } => None,
        }
    }
}

#[derive(Debug, Clone)]
pub struct EngineConfig {
    /// The folder with the model files (`jsi_core::paths::models_dir()` by default; same layout as `models.json`).
    pub models_dir: PathBuf,
    pub cleanup_model: CleanupModel,
    pub gpu: Gpu,
    /// CPU threads for SenseVoice (at most 8 used), Whisper and the cleanup model on the CPU. 0 = automatic.
    pub threads: usize,
}

impl EngineConfig {
    pub fn new(models_dir: impl Into<PathBuf>) -> Self {
        EngineConfig { models_dir: models_dir.into(), cleanup_model: CleanupModel::default(), gpu: Gpu::Auto, threads: 0 }
    }
}

impl Default for EngineConfig {
    fn default() -> Self {
        EngineConfig::new(paths::models_dir())
    }
}

/// (SenseVoice, Whisper, cleanup) thread counts. The Mac app uses 8 / 4 / 4.
fn resolve_threads(requested: usize) -> (usize, usize, usize) {
    let cores = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(4);
    if requested > 0 {
        return (requested.min(8), requested, requested);
    }
    (cores.clamp(2, 8), (cores / 2).clamp(2, 4), (cores / 2).clamp(2, 4))
}

// ---------------------------------------------------------------------------------------------------------------
// Results

/// What has loaded so far. Dictation needs `speech`; `whisper` adds the other 97 languages; `cleanup` adds cleanup.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Readiness {
    /// Silero VAD + SenseVoice
    pub speech: bool,
    pub whisper: bool,
    pub cleanup: bool,
    /// The background loading is over (successfully or not).
    pub finished: bool,
    pub errors: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Transcription {
    /// The recognised text before cleanup (Traditional characters for Chinese).
    pub raw: String,
    /// What to paste: the cleaned text, or `raw` when cleanup was skipped or rejected.
    pub text: String,
    /// Language code the transcript was made as ("yue", "zh", "en", ...). Empty when there was no speech.
    pub lang: String,
    pub asr_ms: u64,
    pub llm_ms: u64,
    pub cleaned: bool,
    /// Seconds of speech the VAD found.
    pub speech_seconds: f32,
}

// ---------------------------------------------------------------------------------------------------------------
// Engine

struct Speech {
    vad: vad::SileroVad,
    sense: vad::SenseVoice,
}

struct Inner {
    cfg: EngineConfig,
    state: Mutex<Readiness>,
    speech: Mutex<Option<Speech>>,
    whisper: Mutex<Option<whisper_client::WhisperClient>>,
    llm: Mutex<Option<llama::Llama>>,
    cleanup_device: Mutex<String>,
    /// One transcription at a time.
    serial: Mutex<()>,
    cancelled: AtomicBool,
    pending_loaders: AtomicUsize,
    last_vocab: Mutex<Option<Vec<String>>>,
    timing: bool,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

/// Speech recognition and cleanup, all in this process (plus the Whisper host process). Models load in the background
/// after [`Engine::start`]; one request at a time.
pub struct Engine {
    inner: Arc<Inner>,
    loaders: Mutex<Vec<JoinHandle<()>>>,
}

impl Engine {
    /// Starts loading the models in the background (VAD + SenseVoice, Whisper and the cleanup model, in parallel) and
    /// returns at once; watch [`Engine::readiness`] or call [`Engine::wait_ready`]. A dictation can run while the
    /// later models are still loading.
    pub fn start(cfg: EngineConfig) -> Result<Engine> {
        Self::start_with(cfg, true)
    }

    /// Like [`Engine::start`], but with `load_cleanup = false` the cleanup model is not loaded at all (raw mode only).
    /// `JUSTSAYIT_NO_LLM=1` does the same.
    pub fn start_with(cfg: EngineConfig, load_cleanup: bool) -> Result<Engine> {
        if !cfg.models_dir.is_dir() {
            return Err(EngineError::NotReady("The models folder does not exist".into()));
        }
        let load_cleanup = load_cleanup && std::env::var("JUSTSAYIT_NO_LLM").ok().as_deref() != Some("1");
        let inner = Arc::new(Inner {
            cfg,
            state: Mutex::new(Readiness::default()),
            speech: Mutex::new(None),
            whisper: Mutex::new(None),
            llm: Mutex::new(None),
            cleanup_device: Mutex::new(String::new()),
            serial: Mutex::new(()),
            cancelled: AtomicBool::new(false),
            pending_loaders: AtomicUsize::new(3),
            last_vocab: Mutex::new(None),
            timing: std::env::var("JUSTSAYIT_TIMING").ok().as_deref() == Some("1"),
        });
        let t_start = Instant::now();
        let mut handles = Vec::new();
        for (name, which) in [("jsi-load-speech", 0u8), ("jsi-load-whisper", 1), ("jsi-load-cleanup", 2)] {
            let inner = inner.clone();
            let h = std::thread::Builder::new()
                .name(name.into())
                .spawn(move || {
                    match which {
                        0 => inner.load_speech(),
                        1 => inner.load_whisper(),
                        _ => {
                            if load_cleanup {
                                inner.load_cleanup()
                            }
                        }
                    }
                    inner.stage(name, t_start);
                    if inner.pending_loaders.fetch_sub(1, Ordering::SeqCst) == 1 {
                        lock(&inner.state).finished = true;
                    }
                })
                .map_err(|e| EngineError::NotReady(format!("could not start loading: {e}")))?;
            handles.push(h);
        }
        Ok(Engine { inner, loaders: Mutex::new(handles) })
    }

    /// What has loaded so far.
    pub fn readiness(&self) -> Readiness {
        lock(&self.inner.state).clone()
    }

    /// Waits (polling) until speech is ready, and also the cleanup model when `cleanup` is true, or loading is over.
    /// Like the Swift `waitUntilReady`: it also needs Whisper.
    pub fn wait_ready(&self, cleanup: bool, timeout: Duration) -> Result<()> {
        let end = Instant::now() + timeout;
        while Instant::now() < end {
            let r = self.readiness();
            if (r.speech && r.whisper && (!cleanup || r.cleanup)) || r.finished {
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        Err(EngineError::NotReady("Models are still loading".into()))
    }

    /// "gpu" or "cpu": where the cleanup model runs (empty until it has loaded).
    pub fn cleanup_device(&self) -> String {
        lock(&self.inner.cleanup_device).clone()
    }

    /// 16 kHz mono f32 samples in, text out. Runs the whole pipeline: VAD, language, ASR, cleanup.
    /// `vocab` is the user's word list (names, products) that Whisper and the cleanup model should spell exactly.
    pub fn transcribe(&self, samples_16k: &[f32], mode: Mode, vocab: &[String]) -> Result<Transcription> {
        self.inner.transcribe(samples_16k, mode, vocab)
    }

    /// Runs only the cleanup model on text that is already transcribed (same prompt, model and guard as `transcribe`).
    /// None when the model is not loaded, the mode is raw, or the guard rejected the result.
    pub fn cleanup(&self, raw: &str, lang: &str, mode: Mode, vocab: &[String]) -> Option<String> {
        self.inner.cleanup(raw, lang, mode, vocab)
    }

    /// Reads the cleanup prompts for `mode` into the model ahead of the first dictation (a long prompt takes a few
    /// hundred ms the first time; after that it is cached, one copy for Chinese and one for the other languages).
    /// Call it when the app is idle: at start-up with the saved mode, and when the user changes the mode.
    /// Uses the vocabulary of the last `transcribe`, else the user's `vocab.txt`.
    pub fn prewarm(&self, mode: Mode) {
        let v = lock(&self.inner.last_vocab).clone().unwrap_or_else(|| vocab::load(&paths::vocab_file()));
        self.prewarm_with(mode, &v);
    }

    /// [`Engine::prewarm`] with an explicit vocabulary (the prompt, and so the cache, includes it).
    pub fn prewarm_with(&self, mode: Mode, vocab: &[String]) {
        if mode == Mode::Raw {
            return;
        }
        let llm = lock(&self.inner.llm);
        let Some(llm) = llm.as_ref() else { return };
        for (lang, text) in [("yue", "你好，測試一下。"), ("en", "Hello, this is a test.")] {
            let (system, user) = prompts::cleanup_prompt(mode, lang, vocab, text);
            let _ = llm.chat(&system, &user, 1);
        }
    }

    /// Frees every model in the right order (cleanup model, then the Whisper host, then SenseVoice and the VAD) so the
    /// process can leave through a normal exit. Waits for a model that is still loading (a few seconds at most).
    pub fn shutdown(self) {
        self.inner.cancelled.store(true, Ordering::SeqCst);
        let handles: Vec<_> = std::mem::take(&mut *lock(&self.loaders));
        for h in handles {
            let _ = h.join();
        }
        let _serial = lock(&self.inner.serial);
        if let Some(l) = lock(&self.inner.llm).take() {
            l.shutdown();
        }
        if let Some(w) = lock(&self.inner.whisper).take() {
            w.shutdown();
        }
        *lock(&self.inner.speech) = None;
        let mut s = lock(&self.inner.state);
        *s = Readiness::default();
        s.finished = true;
    }
}

impl Inner {
    fn stage(&self, name: &str, t0: Instant) {
        if self.timing {
            eprintln!("load: {name} done at {} ms", t0.elapsed().as_millis());
        }
    }

    fn fail(&self, message: impl Into<String>) {
        lock(&self.state).errors.push(message.into());
    }

    fn manifest(&self) -> Manifest {
        let mut m = models::bundled();
        if let Some(e) = self.cfg.cleanup_model.manifest_entry() {
            if m.entry(&e.id).is_none() {
                m.entries.push(e);
            }
        }
        m
    }

    /// Re-checks a file against the stamp written when it was verified (a cheap stat; a re-hash if it changed) right
    /// before it loads. Returns a short message when a file was swapped or edited, else None.
    fn refused(&self, file: &Path, what: &str) -> Option<String> {
        match models::verify_before_load(file, &self.cfg.models_dir, Some(&self.manifest())) {
            Ok(()) => None,
            // a development-only model file that is not in the manifest: allowed in debug builds only
            Err(IntegrityError::NotInManifest(_)) if cfg!(debug_assertions) => None,
            Err(e) => Some(format!("{what} model file failed its check, not loading it ({e})")),
        }
    }

    fn file(&self, rel: &str) -> PathBuf {
        let mut p = self.cfg.models_dir.clone();
        for part in rel.split('/') {
            p.push(part);
        }
        p
    }

    /// Silero VAD + SenseVoice.
    fn load_speech(&self) {
        let vad_f = self.file("vad/silero_vad_v5.onnx");
        let sv = "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17";
        let model = self.file(&format!("{sv}/model.int8.onnx"));
        let tokens = self.file(&format!("{sv}/tokens.txt"));
        if ![&vad_f, &model, &tokens].iter().all(|p| p.is_file()) {
            return self.fail("speech model files are missing");
        }
        for (f, w) in [(&vad_f, "Speech"), (&model, "Speech"), (&tokens, "Speech")] {
            if let Some(why) = self.refused(f, w) {
                return self.fail(why);
            }
        }
        let (sv_threads, _, _) = resolve_threads(self.cfg.threads);
        let built = vad::SileroVad::new(&vad_f).and_then(|v| Ok((v, vad::SenseVoice::new(&model, &tokens, sv_threads)?)));
        match built {
            Ok((vad, sense)) => {
                *lock(&self.speech) = Some(Speech { vad, sense });
                lock(&self.state).speech = true;
            }
            Err(e) => self.fail(e.to_string()),
        }
    }

    /// Whisper, in the host process.
    fn load_whisper(&self) {
        let model = self.file("whisper/ggml-large-v3-turbo-q5_0.bin");
        if !model.is_file() {
            return self.fail("Whisper model file is missing");
        }
        if let Some(why) = self.refused(&model, "Whisper") {
            return self.fail(why);
        }
        let Some(host) = whisper_client::find_host() else {
            return self.fail(format!(
                "Whisper host ({}) not found beside the app: only Chinese, Cantonese and English will be recognised",
                whisper_client::HOST_NAME
            ));
        };
        if self.cancelled.load(Ordering::SeqCst) {
            return;
        }
        let (_, w_threads, _) = resolve_threads(self.cfg.threads);
        match whisper_client::WhisperClient::start(&host, &model, self.cfg.gpu, w_threads) {
            Ok(c) => {
                *lock(&self.whisper) = Some(c);
                lock(&self.state).whisper = true;
            }
            Err(e) => self.fail(e.to_string()),
        }
    }

    /// The cleanup model: the slowest to load, so it loads beside the speech models instead of after them.
    fn load_cleanup(&self) {
        if self.cancelled.load(Ordering::SeqCst) {
            return;
        }
        let rel = self.cfg.cleanup_model.relative_path().to_string();
        let path = self.file(&rel);
        if !path.is_file() {
            return self.fail("cleanup model file is missing");
        }
        if let Some(why) = self.refused(&path, "Cleanup") {
            return self.fail(why);
        }
        let (_, _, llm_threads) = resolve_threads(self.cfg.threads);
        match llama::Llama::load(path, self.cfg.cleanup_model.clone(), self.cfg.gpu, llm_threads) {
            Ok(l) => {
                // one tiny generation with the real spoken prompt: compiles the GPU kernels and fills the prompt cache
                let v = vocab::load(&paths::vocab_file());
                let (system, user) = prompts::cleanup_prompt(Mode::Spoken, "yue", &v, "你好，測試一下。");
                let _ = l.chat(&system, &user, 16);
                *lock(&self.cleanup_device) = l.device.clone();
                *lock(&self.llm) = Some(l);
                lock(&self.state).cleanup = true;
            }
            Err(e) => self.fail(e.to_string()),
        }
    }

    fn transcribe(&self, samples: &[f32], mode: Mode, vocab: &[String]) -> Result<Transcription> {
        let _serial = lock(&self.serial);
        let speech_guard = lock(&self.speech);
        let Some(speech) = speech_guard.as_ref() else {
            let why = lock(&self.state).errors.last().cloned().unwrap_or_else(|| "Loading models".into());
            return Err(EngineError::NotReady(why));
        };
        *lock(&self.last_vocab) = Some(vocab.to_vec());
        let t0 = Instant::now();
        let ms = |t: Instant| t.elapsed().as_millis() as u64;
        let empty = |t0: Instant| Transcription {
            raw: String::new(),
            text: String::new(),
            lang: String::new(),
            asr_ms: ms(t0),
            llm_ms: 0,
            cleaned: false,
            speech_seconds: 0.0,
        };

        // 1. VAD: keep the speech, with 0.2 s of padding either side of each piece
        let mut segs = speech.vad.segments(samples);
        if !segs.is_empty() {
            segs = vad::SileroVad::extend(&segs, samples, 0.5);
        }
        let t_vad = ms(t0);
        if self.timing {
            let v: Vec<String> =
                segs.iter().map(|s| format!("{:.2}-{:.2}", s.start as f64 / 16000.0, s.end as f64 / 16000.0)).collect();
            eprintln!("vad segments: {v:?}");
        }
        if segs.is_empty() {
            return Ok(empty(t0));
        }
        let speech_seconds = segs.iter().map(|s| s.len()).sum::<usize>() as f64 / 16000.0;
        let pad = 3200;
        let mut merged: Vec<std::ops::Range<usize>> = Vec::new();
        for s in &segs {
            let r = s.start.saturating_sub(pad)..(s.end + pad).min(samples.len());
            match merged.last_mut() {
                Some(last) if r.start <= last.end => last.end = last.end.max(r.end),
                _ => merged.push(r),
            }
        }
        let mut audio: Vec<f32> = Vec::with_capacity(merged.iter().map(|r| r.len()).sum());
        for r in &merged {
            audio.extend_from_slice(&samples[r.clone()]);
        }

        // 2 + 3. language, then SenseVoice (Chinese / Cantonese) or Whisper (everything else)
        let (lang, mut text, t_lang);
        let mut whisper = lock(&self.whisper);
        let mut used_whisper = false;
        if let Some(w) = whisper.as_mut() {
            // Language detection costs ~60 ms on the Mac (short audio context, see the host).
            match w.detect(&audio) {
                Ok(probs) => {
                    let l = route::choose_language(&probs);
                    t_lang = ms(t0);
                    if route::uses_sense_voice(&l) {
                        text = speech.sense.run(&audio).0;
                    } else {
                        let prompt = vocab.join(", ");
                        match w.transcribe(&audio, &l, &prompt) {
                            Ok(t) => {
                                text = drop_non_speech_tags(&t);
                                if guard::is_likely_hallucination(&text, speech_seconds) {
                                    text.clear();
                                }
                            }
                            Err(e) => {
                                self.fail(e.to_string());
                                text = String::new();
                            }
                        }
                    }
                    lang = l;
                    used_whisper = true;
                }
                Err(e) => {
                    // the host died or failed: drop it, record why, carry on with SenseVoice alone
                    self.fail(e.to_string());
                    if let Some(dead) = whisper.take() {
                        drop(dead);
                    }
                    lock(&self.state).whisper = false;
                    t_lang = 0;
                    (text, lang) = sense_only(speech, &audio);
                }
            }
        } else {
            // Whisper not loaded (yet): SenseVoice alone, with the language it reports
            t_lang = 0;
            (text, lang) = sense_only(speech, &audio);
        }
        drop(whisper);
        let _ = used_whisper;
        if is_chinese(&lang) {
            text = text::to_traditional(&text);
        }
        let raw = text::sanitize(&text);
        let asr_ms = ms(t0);
        if self.timing {
            eprintln!("timing: vad {t_vad} ms, +lang {} ms, +asr {} ms", t_lang.saturating_sub(t_vad), asr_ms - t_lang.max(t_vad));
        }
        if raw.is_empty() {
            return Ok(Transcription {
                raw: String::new(),
                text: String::new(),
                lang,
                asr_ms,
                llm_ms: 0,
                cleaned: false,
                speech_seconds: speech_seconds as f32,
            });
        }
        drop(speech_guard);

        // 4. cleanup
        let (mut out, mut cleaned, mut llm_ms) = (raw.clone(), false, 0u64);
        if mode != Mode::Raw && raw.chars().count() >= 6 && lock(&self.llm).is_some() {
            let t1 = Instant::now();
            if let Some(c) = self.cleanup(&raw, &lang, mode, vocab) {
                out = c;
                cleaned = true;
            }
            llm_ms = ms(t1);
        }
        if self.timing {
            eprintln!(
                "[{lang}] asr {asr_ms}ms llm {llm_ms}ms | {} -> {} chars{}",
                raw.chars().count(),
                out.chars().count(),
                if cleaned { " cleaned" } else { "" }
            );
        }
        Ok(Transcription { raw, text: out, lang, asr_ms, llm_ms, cleaned, speech_seconds: speech_seconds as f32 })
    }

    fn cleanup(&self, raw: &str, lang: &str, mode: Mode, vocab: &[String]) -> Option<String> {
        if mode == Mode::Raw {
            return None;
        }
        let llm = lock(&self.llm);
        let llm = llm.as_ref()?;
        let (system, user) = prompts::cleanup_prompt(mode, lang, vocab, raw);
        let gen = llm.chat(&system, &user, 64.max(raw.chars().count() * 3))?;
        let candidate = text::sanitize(&prompts::strip_model_output(&gen));
        if guard::accept_cleanup(raw, &candidate, lang) {
            return Some(text::sanitize(&if is_chinese(lang) {
                text::fix_question_mark(&text::to_traditional(&candidate))
            } else {
                candidate
            }));
        }
        if self.timing {
            eprintln!("cleanup rejected, using raw");
        }
        None
    }
}

/// SenseVoice alone: the text and the language it reports ("zh" when it reports none of zh/yue/en/ja/ko).
fn sense_only(speech: &Speech, audio: &[f32]) -> (String, String) {
    let (t, l) = speech.sense.run(audio);
    let l = if ["zh", "yue", "en", "ja", "ko"].contains(&l.as_str()) { l } else { "zh".to_string() };
    (t, l)
}

/// Whisper writes "[BLANK_AUDIO]", "(music)" and similar for non-speech; a transcript that is only that is empty.
/// (The regex `^[\[\(\*♪][^\]\)]*[\]\)\*♪]?$` of the Swift app, by hand.)
pub fn drop_non_speech_tags(t: &str) -> String {
    let s = t.trim();
    let mut chars = s.chars();
    let Some(first) = chars.next() else { return String::new() };
    if !matches!(first, '[' | '(' | '*' | '♪') {
        return s.to_string();
    }
    let rest: Vec<char> = chars.collect();
    // everything but the last character may not close a bracket; the last may be a closer
    let body = if rest.is_empty() { &rest[..] } else { &rest[..rest.len() - 1] };
    if body.iter().any(|c| matches!(c, ']' | ')')) { s.to_string() } else { String::new() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_speech_tags() {
        for t in ["[BLANK_AUDIO]", "(music)", "*laughs*", "♪ la la ♪", "[Music", " [ silence ] "] {
            assert_eq!(drop_non_speech_tags(t), "", "{t}");
        }
        for t in ["Hello there", "(a) then more (b)", "[a] and [b]", "I said (hi) ok"] {
            assert_eq!(drop_non_speech_tags(t), t, "{t}");
        }
    }

    #[test]
    fn cleanup_model_paths() {
        assert!(CleanupModel::Qwen3_4b.manifest_entry().unwrap().is_pinned());
        assert!(CleanupModel::Qwen3_1_7b.manifest_entry().unwrap().is_pinned());
        assert!(CleanupModel::Qwen3_1_7b.no_think() && !CleanupModel::Qwen3_4b.no_think());
        assert_eq!(CleanupModel::recommended(false), CleanupModel::Qwen3_1_7b);
    }

    #[test]
    fn threads() {
        assert_eq!(resolve_threads(3), (3, 3, 3));
        let (a, b, c) = resolve_threads(0);
        assert!((2..=8).contains(&a) && (2..=4).contains(&b) && (2..=4).contains(&c));
    }
}
