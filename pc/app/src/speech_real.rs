//! The real engine (cargo feature `real-engine`): `jsi_core::models::ModelManager` makes sure the pinned model files
//! are on disk (download with progress, SHA-256 check), then `jsi_engine::Engine` loads them in the background.
//! The same order as the Mac `EngineController`.

use crate::speech::{EngineStatus, Speech, Transcript};
use jsi_app_logic::Mode;
use jsi_core::models::{ModelManager, Status};
use jsi_engine::{CleanupModel, Engine, EngineConfig};
use std::sync::{Arc, Mutex};
use std::time::Duration;

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

struct Shared {
    models: Mutex<EngineStatus>,
    engine: Mutex<Option<Arc<Engine>>>,
    manager: ModelManager,
    started: Mutex<bool>,
    mode: Mutex<Mode>,
}

pub struct RealSpeech {
    s: Arc<Shared>,
}

/// A build with a GPU backend (`vulkan` / `cuda`) uses the 4B cleanup model; a CPU-only build the 1.7B one (4B on a CPU
/// takes 3-5 s per sentence). The model files that are downloaded follow the choice.
fn cleanup_model() -> CleanupModel {
    CleanupModel::recommended(cfg!(any(feature = "vulkan", feature = "cuda")))
}

fn manager() -> ModelManager {
    let cleanup = cleanup_model();
    let mut manifest = jsi_core::models::bundled();
    if let Some(entry) = cleanup.manifest_entry() {
        if manifest.entry(&entry.id).is_none() {
            // the 1.7B model is not in models.json: add its pinned entry, and do not download the 4B one
            manifest.entries.retain(|e| e.id != "llm");
            manifest.entries.push(entry);
        }
    }
    ModelManager::new(manifest, jsi_core::paths::models_dir())
}

fn jsi_mode(m: Mode) -> jsi_engine::Mode {
    match m {
        Mode::Spoken => jsi_engine::Mode::Spoken,
        Mode::Written => jsi_engine::Mode::Written,
        Mode::Raw => jsi_engine::Mode::Raw,
    }
}

impl RealSpeech {
    pub fn new() -> Self {
        Self { s: Arc::new(Shared { models: Mutex::new(EngineStatus::starting()), engine: Mutex::new(None), manager: manager(), started: Mutex::new(false), mode: Mutex::new(Mode::Spoken) }) }
    }

    fn run(s: Arc<Shared>) {
        let set = |st: EngineStatus| *lock(&s.models) = st;
        let result = s.manager.ensure_all(|st| match st {
            Status::Ready => {}
            Status::Loading => set(EngineStatus::starting()),
            Status::Downloading { progress, detail } => set(EngineStatus { phase: "downloading", text: format!("Downloading models\u{2026} {}%", (progress.clamp(0.0, 1.0) * 100.0).round() as u32), ready: false, progress, detail }),
            Status::Error(text) => set(EngineStatus { phase: "error", text, ready: false, progress: 0.0, detail: String::new() }),
        });
        if result.is_err() {
            return; // the Error status is already set
        }
        set(EngineStatus { phase: "loading", text: "Loading models\u{2026}".into(), ready: false, progress: 1.0, detail: String::new() });
        let mut cfg = EngineConfig::default();
        cfg.cleanup_model = cleanup_model();
        match Engine::start(cfg) {
            Ok(engine) => {
                let engine = Arc::new(engine);
                *lock(&s.engine) = Some(engine.clone());
                let mut prewarmed = false;
                loop {
                    let r = engine.readiness();
                    // "Ready" as soon as speech works; what is still loading or missing (Whisper host, cleanup model) is added.
                    let notes: Vec<String> = r.errors.iter().map(|e| e.chars().take(80).collect()).collect();
                    let text = if !r.finished {
                        if r.cleanup { "Ready".to_string() } else { "Ready \u{2013} cleanup still loading".to_string() }
                    } else if notes.is_empty() {
                        "Ready".to_string()
                    } else {
                        format!("Ready \u{2013} {}", notes.join("; "))
                    };
                    if r.speech {
                        set(EngineStatus { phase: "ready", text, ready: true, progress: 1.0, detail: String::new() });
                    } else if r.finished {
                        let why = r.errors.last().cloned().unwrap_or_else(|| "unknown error".into());
                        set(EngineStatus { phase: "error", text: format!("Speech model error: {}", why.chars().take(90).collect::<String>()), ready: false, progress: 0.0, detail: String::new() });
                    }
                    if r.cleanup && !prewarmed {
                        prewarmed = true;
                        engine.prewarm(jsi_mode(*lock(&s.mode))); // the first dictation skips the prompt prefill
                    }
                    if r.finished {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(500));
                }
            }
            Err(e) => set(EngineStatus { phase: "error", text: format!("Speech model error: {e}"), ready: false, progress: 0.0, detail: String::new() }),
        }
    }
}

impl Speech for RealSpeech {
    fn start(&self) {
        let mut started = lock(&self.s.started);
        if *started {
            return;
        }
        *started = true;
        let s = self.s.clone();
        std::thread::Builder::new().name("jsi-models".into()).spawn(move || Self::run(s)).ok();
    }

    fn status(&self) -> EngineStatus {
        lock(&self.s.models).clone()
    }

    fn retry(&self) {
        let mut started = lock(&self.s.started);
        if lock(&self.s.models).phase == "error" && lock(&self.s.engine).is_none() {
            *started = true;
            *lock(&self.s.models) = EngineStatus::starting();
            let s = self.s.clone();
            std::thread::Builder::new().name("jsi-models".into()).spawn(move || Self::run(s)).ok();
        }
    }

    fn transcribe(&self, samples: &[f32], mode: Mode, vocab: &[String]) -> Result<Transcript, String> {
        let engine = lock(&self.s.engine).clone().ok_or_else(|| "The speech engine is not loaded yet".to_string())?;
        let t = engine.transcribe(samples, jsi_mode(mode), vocab).map_err(|e| e.to_string())?;
        Ok(Transcript { text: t.text, lang: if t.lang.is_empty() { None } else { Some(t.lang) }, speech_seconds: t.speech_seconds as f64 })
    }

    fn prewarm(&self, mode: Mode) {
        *lock(&self.s.mode) = mode;
        if let Some(e) = lock(&self.s.engine).clone() {
            if e.readiness().cleanup {
                std::thread::spawn(move || e.prewarm(jsi_mode(mode)));
            }
        }
    }

    fn shutdown(&self) {
        self.s.manager.cancel_token().cancel();
        let engine = lock(&self.s.engine).take();
        if let Some(e) = engine {
            // `Engine::shutdown` takes the engine by value; the app holds the only other clone only while a transcription
            // runs, so wait a moment for it, then free the models (llama.cpp / whisper.cpp assert if `exit` runs with a model alive).
            for _ in 0..100 {
                if Arc::strong_count(&e) == 1 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            if let Ok(e) = Arc::try_unwrap(e) {
                e.shutdown();
            }
        }
    }
}
