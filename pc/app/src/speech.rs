//! The speech engine behind a thin trait, so the shell compiles and runs without the real engine.
//!
//! - `MockSpeech` (default): fakes a model download and returns sample text. Lets the whole shell be built, tried and
//!   screenshotted on any machine.
//! - `RealSpeech` (cargo feature `real-engine`, file `speech_real.rs`): jsi-core's `ModelManager` (check / download /
//!   verify the models) and `jsi-engine`'s `Engine` (VAD, SenseVoice, Whisper, cleanup model).

use jsi_app_logic::Mode;
use serde::Serialize;

/// What the window, the tray and the overlay say about the engine.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineStatus {
    /// checking | downloading | loading | ready | error
    pub phase: &'static str,
    /// The one line for the tray and the window ("Checking models\u{2026}", "Downloading models\u{2026} 42%", "Ready").
    pub text: String,
    /// Dictation can start (VAD + SenseVoice are loaded).
    pub ready: bool,
    /// 0..1 while downloading
    pub progress: f64,
    pub detail: String,
}

impl EngineStatus {
    pub fn starting() -> Self {
        Self { phase: "checking", text: "Checking models\u{2026}".into(), ready: false, progress: 0.0, detail: String::new() }
    }

    /// Why dictation can't start yet, as a short line for the overlay (None = ready).
    pub fn not_ready_message(&self) -> Option<String> {
        if self.ready {
            None
        } else if self.phase == "loading" {
            Some("Loading models\u{2026}".into())
        } else {
            Some(self.text.clone())
        }
    }
}

#[derive(Clone, Debug)]
pub struct Transcript {
    pub text: String,
    pub lang: Option<String>,
    /// Seconds of speech the engine found (0 = unknown: the caller uses the recording length).
    pub speech_seconds: f64,
}

pub trait Speech: Send + Sync {
    /// Checks (and if needed downloads) the models, then loads them. Returns at once; watch `status()`.
    fn start(&self);
    fn status(&self) -> EngineStatus;
    /// Try the model download again after an error.
    fn retry(&self);
    /// Blocking: 16 kHz mono samples in, text out. Call it on a worker thread.
    fn transcribe(&self, samples: &[f32], mode: Mode, vocab: &[String]) -> Result<Transcript, String>;
    /// Reads the cleanup prompts of `mode` into the model ahead of the first dictation.
    fn prewarm(&self, mode: Mode);
    /// Releases the models so that the process can leave cleanly. Blocks until done.
    fn shutdown(&self);
}

// ---------------------------------------------------------------------------------------------------------------

#[cfg_attr(feature = "real-engine", allow(dead_code))]
pub mod mock {
    use super::*;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    /// Fakes a model download (about 6 s; instant with `JSI_MOCK_INSTANT=1`) and answers every dictation with sample text.
    pub struct MockSpeech {
        status: Arc<Mutex<EngineStatus>>,
    }

    impl MockSpeech {
        pub fn new() -> Self {
            Self { status: Arc::new(Mutex::new(EngineStatus::starting())) }
        }
    }

    impl Speech for MockSpeech {
        fn start(&self) {
            let st = self.status.clone();
            std::thread::spawn(move || {
                let instant = std::env::var("JSI_MOCK_INSTANT").is_ok();
                let set = |s: EngineStatus| *st.lock().unwrap() = s;
                if !instant {
                    std::thread::sleep(Duration::from_millis(800));
                    for i in 0..=20 {
                        let p = i as f64 / 20.0;
                        set(EngineStatus { phase: "downloading", text: format!("Downloading models\u{2026} {}%", (p * 100.0).round() as u32), ready: false, progress: p, detail: "Mock download (no real engine in this build)".into() });
                        std::thread::sleep(Duration::from_millis(300));
                    }
                }
                set(EngineStatus { phase: "ready", text: "Ready".into(), ready: true, progress: 1.0, detail: String::new() });
            });
        }

        fn status(&self) -> EngineStatus {
            self.status.lock().unwrap().clone()
        }

        fn retry(&self) {}

        fn transcribe(&self, samples: &[f32], mode: Mode, _vocab: &[String]) -> Result<Transcript, String> {
            std::thread::sleep(Duration::from_millis(500));
            let text = match mode {
                Mode::Raw => "this is a sample dictation from the mock engine",
                Mode::Written => "This is a sample dictation from the mock engine.",
                Mode::Spoken => "This is a sample dictation from the mock engine, so you can try the overlay, the paste and the card.",
            };
            Ok(Transcript { text: text.into(), lang: Some("en".into()), speech_seconds: samples.len() as f64 / 16_000.0 })
        }

        fn prewarm(&self, _mode: Mode) {}
        fn shutdown(&self) {}
    }
}

/// The engine this build uses.
pub fn create() -> std::sync::Arc<dyn Speech> {
    #[cfg(feature = "real-engine")]
    {
        std::sync::Arc::new(crate::speech_real::RealSpeech::new())
    }
    #[cfg(not(feature = "real-engine"))]
    {
        std::sync::Arc::new(mock::MockSpeech::new())
    }
}
