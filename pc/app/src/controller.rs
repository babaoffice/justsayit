//! The controller thread: one place that owns the dictation state machine, the recorder and the overlay, so there is no
//! locking between them. Everything that happens (a key event from the hook, the microphone's 5-minute cap, the engine's
//! answer, a timer) arrives here as a `Msg`. The thread wakes every 33 ms to feed the level meter.

use crate::app::{lock, App};
use crate::audio::Recorder;
use crate::speech::Transcript;
use crate::{paste, wins};
use jsi_app_logic::deliver::{self, CardKind, OverlayAction};
use jsi_app_logic::format;
use jsi_app_logic::level_meter::{LevelSmoother, LevelTrace, BAR_COUNT};
use jsi_app_logic::state_machine::{Action, DictationStateMachine, Input, Phase, RecordingStyle};
use jsi_app_logic::Mode;
use serde_json::json;
use std::sync::atomic::Ordering;
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub enum Msg {
    Input(Input),
    /// The window / tray / a card changed something Esc cares about: recompute `esc_wanted`.
    Sync,
    Transcribed { gen: u64, result: Result<Transcript, String>, recorded_seconds: f64, mode: Mode },
    /// Timers for the overlay: fade the pill out, then hide its window.
    FadeOut(u64),
    HideWindow(u64),
}

/// Shorter than this: "No speech heard" without asking the engine.
const MIN_SECONDS: f64 = 0.3;

pub fn spawn(app: Arc<App>, rx: Receiver<Msg>) {
    std::thread::Builder::new()
        .name("jsi-controller".into())
        .spawn(move || Controller::new(app).run(rx))
        .expect("controller thread");
}

struct Controller {
    app: Arc<App>,
    machine: DictationStateMachine,
    recorder: Recorder,
    smoother: LevelSmoother,
    trace: LevelTrace,
    t0: Instant,
    /// Which transcription is the live one (Esc during "Analysing" makes the answer stale).
    gen: u64,
    overlay_gen: u64,
    shown_hands_free: bool,
}

impl Controller {
    fn new(app: Arc<App>) -> Self {
        let tx = app.tx.clone();
        let style = app.style();
        Self {
            recorder: Recorder::new(move || {
                let _ = tx.send(Msg::Input(Input::LimitReached));
            }),
            machine: DictationStateMachine::new(style),
            smoother: LevelSmoother::default(),
            trace: LevelTrace::new(BAR_COUNT),
            t0: Instant::now(),
            gen: 0,
            overlay_gen: 0,
            shown_hands_free: false,
            app,
        }
    }

    fn run(mut self, rx: Receiver<Msg>) {
        loop {
            match rx.recv_timeout(Duration::from_millis(33)) {
                Ok(m) => self.handle(m),
                Err(RecvTimeoutError::Timeout) => self.tick(),
                Err(RecvTimeoutError::Disconnected) => break,
            }
        }
        self.recorder.cancel();
    }

    fn now(&self) -> f64 {
        self.t0.elapsed().as_secs_f64()
    }

    fn handle(&mut self, m: Msg) {
        match m {
            Msg::Input(i) => self.input(i),
            Msg::Sync => self.sync(),
            Msg::Transcribed { gen, result, recorded_seconds, mode } => self.transcribed(gen, result, recorded_seconds, mode),
            Msg::FadeOut(g) => {
                if g == self.overlay_gen {
                    self.emit_overlay("hidden", false, None, None);
                    self.later(Msg::HideWindow(g), 260);
                }
            }
            Msg::HideWindow(g) => {
                if g == self.overlay_gen {
                    wins::hide_overlay(&self.app.handle);
                }
            }
        }
    }

    // ---- keys ------------------------------------------------------------------------------------------------

    fn input(&mut self, input: Input) {
        let now = self.now();
        if self.machine.is_idle() {
            if input == Input::Escape {
                // Esc with nothing running closes a "Not pasted" card.
                if self.app.card_sticky.load(Ordering::Relaxed) {
                    self.app.emit("card-hide-anim", ());
                }
                return;
            }
            if input == Input::KeyDown {
                self.machine.style = self.app.style();
                let status = self.app.engine_status();
                if let Some(why) = status.not_ready_message() {
                    self.notice(&why, 3000);
                    return;
                }
            }
        }
        if let Some(action) = self.machine.handle(input, now) {
            self.act(action);
        }
        self.refresh_hands_free();
        self.sync();
    }

    fn hands_free(&self) -> bool {
        matches!(self.machine.phase(), Phase::HandsFree | Phase::Confirming) || self.machine.style == RecordingStyle::Tap
    }

    /// The hint under the bars changes when a hold turns into a hands-free recording.
    fn refresh_hands_free(&mut self) {
        if self.machine.is_recording() && self.hands_free() != self.shown_hands_free {
            self.show_recording();
        }
    }

    fn act(&mut self, action: Action) {
        match action {
            Action::StartRecording => match self.recorder.start() {
                Ok(()) => {
                    self.smoother = LevelSmoother::default();
                    self.trace.reset();
                    self.app.busy.store(1, Ordering::Relaxed);
                    self.show_recording();
                    crate::tray::refresh(&self.app);
                }
                Err(why) => {
                    self.machine.reset();
                    eprintln!("JustSayIt: microphone: {why}");
                    self.error("Can't use the microphone. Check Settings \u{203A} Privacy \u{203A} Microphone.", 5000);
                }
            },
            Action::EnterHandsFree => {}
            Action::Finish => self.finish(),
            Action::CancelQuietly => {
                self.recorder.cancel();
                self.idle_overlay_now();
            }
            Action::CancelRecording => {
                self.recorder.cancel();
                self.cancelled();
            }
            Action::CancelAnalysis => {
                self.gen += 1; // the answer, when it comes, is dropped
                self.cancelled();
            }
        }
    }

    fn finish(&mut self) {
        let seconds = self.recorder.seconds();
        let samples = self.recorder.stop();
        if seconds < MIN_SECONDS {
            self.machine.reset();
            self.notice("No speech heard", 2200);
            return;
        }
        self.app.busy.store(2, Ordering::Relaxed);
        self.emit_overlay("analysing", false, None, None);
        crate::tray::refresh(&self.app);
        self.gen += 1;
        let gen = self.gen;
        let mode = self.app.mode();
        let speech = self.app.speech.clone();
        let tx = self.app.tx.clone();
        let vocab = {
            let mut v = lock(&self.app.vocab);
            v.reload();
            v.words.clone()
        };
        std::thread::Builder::new()
            .name("jsi-transcribe".into())
            .spawn(move || {
                let result = speech.transcribe(&samples, mode, &vocab);
                let _ = tx.send(Msg::Transcribed { gen, result, recorded_seconds: seconds, mode });
            })
            .ok();
    }

    fn transcribed(&mut self, gen: u64, result: Result<Transcript, String>, recorded_seconds: f64, mode: Mode) {
        if gen != self.gen {
            return; // cancelled meanwhile
        }
        self.machine.reset();
        self.app.busy.store(0, Ordering::Relaxed);
        match result {
            Err(why) => {
                eprintln!("JustSayIt: transcription failed: {why}");
                self.error("Something went wrong. Try again.", 3500);
            }
            Ok(t) => self.deliver(t, recorded_seconds, mode),
        }
        crate::tray::refresh(&self.app);
        self.sync();
    }

    // ---- the result ------------------------------------------------------------------------------------------

    fn deliver(&mut self, t: Transcript, recorded_seconds: f64, mode: Mode) {
        let clean = t.text.trim().to_string();
        if clean.is_empty() {
            self.notice("No speech heard", 2200);
            return;
        }
        let show_card = lock(&self.app.settings).show_result_card;
        let outcome = paste::paste(&clean);
        let plan = deliver::plan(&clean, outcome, show_card);
        let speech_seconds = if t.speech_seconds > 0.0 { t.speech_seconds } else { recorded_seconds };
        if plan.record_stats {
            let words = jsi_core::words::count(&clean);
            lock(&self.app.stats).record(words, speech_seconds, chrono::Local::now().date_naive());
        }
        if plan.save_history {
            lock(&self.app.history).add(&clean, t.lang.as_deref(), mode.as_str(), speech_seconds, chrono::Utc::now());
        }
        match plan.overlay {
            OverlayAction::Hide => self.idle_overlay_now(),
            OverlayAction::Success => {
                self.emit_overlay("success", false, None, None);
                self.shown(1200);
            }
            OverlayAction::Notice(text) => self.notice(&text, 3200),
        }
        if let Some(card) = plan.card {
            let sticky = card.is_sticky();
            let reason = match &card {
                CardKind::NotPasted(r) => Some(r.clone()),
                CardKind::Pasted => None,
            };
            self.app.card_sticky.store(sticky, Ordering::Relaxed);
            wins::show_card(
                &self.app,
                json!({
                    "text": clean,
                    "langTag": format::language_tag(t.lang.as_deref()),
                    "langName": format::language_name(t.lang.as_deref()),
                    "modeLabel": format::mode_label(mode.as_str()),
                    "sticky": sticky,
                    "reason": reason,
                    "autoHideMs": 4000,
                }),
            );
        }
        self.app.changed();
    }

    // ---- overlay ---------------------------------------------------------------------------------------------

    fn emit_overlay(&mut self, phase: &str, hands_free: bool, text: Option<String>, hint: Option<String>) {
        if phase != "hidden" {
            self.overlay_gen += 1;
            wins::show_overlay(&self.app.handle);
        }
        self.app.emit("overlay", json!({ "phase": phase, "handsFree": hands_free, "text": text, "hint": hint }));
    }

    fn show_recording(&mut self) {
        let hf = self.hands_free();
        self.shown_hands_free = hf;
        let hint = self.app.key().finish_hint(hf);
        self.emit_overlay("recording", hf, None, Some(hint));
    }

    /// The pill stays `ms` milliseconds, then fades out and its window hides.
    fn shown(&mut self, ms: u64) {
        let g = self.overlay_gen;
        self.later(Msg::FadeOut(g), ms);
    }

    fn notice(&mut self, text: &str, ms: u64) {
        self.app.busy.store(0, Ordering::Relaxed);
        self.emit_overlay("notice", false, Some(text.to_string()), None);
        self.shown(ms);
        crate::tray::refresh(&self.app);
    }

    fn error(&mut self, text: &str, ms: u64) {
        self.app.busy.store(0, Ordering::Relaxed);
        self.emit_overlay("error", false, Some(text.to_string()), None);
        self.shown(ms);
        crate::tray::refresh(&self.app);
    }

    fn cancelled(&mut self) {
        self.machine.reset();
        self.app.busy.store(0, Ordering::Relaxed);
        self.emit_overlay("cancelled", false, None, None);
        self.shown(900);
        crate::tray::refresh(&self.app);
        self.sync();
    }

    fn idle_overlay_now(&mut self) {
        self.machine.reset();
        self.app.busy.store(0, Ordering::Relaxed);
        self.overlay_gen += 1;
        self.emit_overlay("hidden", false, None, None);
        let g = self.overlay_gen;
        self.later(Msg::HideWindow(g), 260);
        crate::tray::refresh(&self.app);
    }

    fn later(&self, m: Msg, ms: u64) {
        let tx = self.app.tx.clone();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(ms));
            let _ = tx.send(m);
        });
    }

    fn sync(&mut self) {
        let want = !self.machine.is_idle() || self.app.card_sticky.load(Ordering::Relaxed);
        self.app.esc_wanted.store(want, Ordering::Relaxed);
    }

    // ---- 33 ms tick ------------------------------------------------------------------------------------------

    fn tick(&mut self) {
        if !self.machine.is_recording() {
            return;
        }
        if let Some(why) = self.recorder.failure() {
            eprintln!("JustSayIt: microphone stream error: {why}");
            self.recorder.cancel();
            self.machine.reset();
            self.error("The microphone stopped. Check it and try again.", 4000);
            self.sync();
            return;
        }
        let levels = self.recorder.drain_levels();
        let target = levels.iter().cloned().fold(0.0f32, f32::max);
        let v = self.smoother.step(target);
        self.trace.push(v);
        self.app.emit("overlay-bars", json!({ "bars": self.trace.bars(), "level": v, "elapsed": self.recorder.seconds().floor() as u64 }));
    }
}
