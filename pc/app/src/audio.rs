//! Microphone capture with `cpal` (WASAPI on Windows): mono 16 kHz f32, plus a level meter for the overlay.
//!
//! The cpal `Stream` is not `Send` on every platform, so it lives on its own thread for the length of one recording.
//! Samples are converted to mono and resampled to 16 kHz in the audio callback, collected in memory only (audio is
//! never written to disk), and measured in 20 ms chunks (`jsi_app_logic::level_meter`). A recording is capped at 5 minutes.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use jsi_app_logic::level_meter::{self, CHUNK};
use jsi_app_logic::resample::{Resampler, TARGET_RATE};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex};

/// 5 minutes of 16 kHz audio.
pub const MAX_SAMPLES: usize = 5 * 60 * TARGET_RATE as usize;

#[derive(Default)]
struct Shared {
    samples: Mutex<Vec<f32>>,
    levels: Mutex<VecDeque<f32>>,
    count: AtomicUsize,
    limit_sent: AtomicBool,
    failed: Mutex<Option<String>>,
}

pub struct Recorder {
    shared: Arc<Shared>,
    stop: Option<Sender<()>>,
    thread: Option<std::thread::JoinHandle<()>>,
    /// Called once when the 5-minute cap is reached (from the audio thread).
    on_limit: Arc<dyn Fn() + Send + Sync>,
}

impl Recorder {
    pub fn new(on_limit: impl Fn() + Send + Sync + 'static) -> Self {
        Self { shared: Arc::new(Shared::default()), stop: None, thread: None, on_limit: Arc::new(on_limit) }
    }

    pub fn start(&mut self) -> Result<(), String> {
        self.cancel();
        let shared = Arc::new(Shared::default());
        self.shared = shared.clone();
        let (ready_tx, ready_rx) = channel::<Result<(), String>>();
        let (stop_tx, stop_rx) = channel::<()>();
        let on_limit = self.on_limit.clone();
        let handle = std::thread::Builder::new()
            .name("jsi-audio".into())
            .spawn(move || {
                let built = build_stream(shared.clone(), on_limit);
                match built {
                    Ok(stream) => {
                        let _ = ready_tx.send(Ok(()));
                        let _ = stop_rx.recv(); // until stop / cancel (or the Recorder is dropped)
                        drop(stream);
                    }
                    Err(e) => {
                        let _ = ready_tx.send(Err(e));
                    }
                }
            })
            .map_err(|e| e.to_string())?;
        match ready_rx.recv_timeout(std::time::Duration::from_secs(5)) {
            Ok(Ok(())) => {
                self.stop = Some(stop_tx);
                self.thread = Some(handle);
                Ok(())
            }
            Ok(Err(e)) => Err(e),
            Err(_) => Err("the microphone did not answer".into()),
        }
    }

    /// The levels (0..1, one per 20 ms) measured since the last call.
    pub fn drain_levels(&self) -> Vec<f32> {
        self.shared.levels.lock().map(|mut l| l.drain(..).collect()).unwrap_or_default()
    }

    pub fn seconds(&self) -> f64 {
        self.shared.count.load(Ordering::Relaxed) as f64 / TARGET_RATE as f64
    }

    /// A stream error reported by the driver while recording (device unplugged, access denied).
    pub fn failure(&self) -> Option<String> {
        self.shared.failed.lock().ok().and_then(|f| f.clone())
    }

    /// Stops and returns everything recorded (16 kHz mono).
    pub fn stop(&mut self) -> Vec<f32> {
        self.end();
        self.shared.samples.lock().map(|mut s| std::mem::take(&mut *s)).unwrap_or_default()
    }

    /// Stops and throws the audio away.
    pub fn cancel(&mut self) {
        self.end();
        if let Ok(mut s) = self.shared.samples.lock() {
            s.clear();
        }
    }

    fn end(&mut self) {
        if let Some(tx) = self.stop.take() {
            let _ = tx.send(());
        }
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

impl Drop for Recorder {
    fn drop(&mut self) {
        self.cancel();
    }
}

fn build_stream(shared: Arc<Shared>, on_limit: Arc<dyn Fn() + Send + Sync>) -> Result<cpal::Stream, String> {
    let host = cpal::default_host();
    let device = host.default_input_device().ok_or_else(|| "no microphone found".to_string())?;
    let cfg = device.default_input_config().map_err(|e| e.to_string())?;
    let rate = cfg.sample_rate().0;
    let channels = cfg.channels();
    let sample_format = cfg.sample_format();
    let config: cpal::StreamConfig = cfg.into();

    let mut resampler = Resampler::new(rate, channels);
    let mut pending: Vec<f32> = Vec::with_capacity(CHUNK * 2);
    let mut mono: Vec<f32> = Vec::new();
    let mut handle = move |interleaved: &[f32]| {
        mono.clear();
        resampler.process(interleaved, &mut mono);
        if mono.is_empty() {
            return;
        }
        let total = shared.count.fetch_add(mono.len(), Ordering::Relaxed) + mono.len();
        if total > MAX_SAMPLES {
            if !shared.limit_sent.swap(true, Ordering::SeqCst) {
                on_limit();
            }
            return;
        }
        if let Ok(mut s) = shared.samples.lock() {
            s.extend_from_slice(&mono);
        }
        pending.extend_from_slice(&mono);
        while pending.len() >= CHUNK {
            let (rms, peak) = level_meter::measure(&pending[..CHUNK]);
            if let Ok(mut l) = shared.levels.lock() {
                l.push_back(level_meter::level(rms, peak));
                while l.len() > 200 {
                    l.pop_front();
                }
            }
            pending.drain(..CHUNK);
        }
    };

    let err_shared = Arc::new(Mutex::new(None::<String>));
    let err_target = err_shared.clone();
    let err_fn = move |e: cpal::StreamError| {
        if let Ok(mut f) = err_target.lock() {
            *f = Some(e.to_string());
        }
    };

    let stream = match sample_format {
        cpal::SampleFormat::F32 => device.build_input_stream(&config, move |d: &[f32], _| handle(d), err_fn, None),
        cpal::SampleFormat::I16 => {
            let mut buf: Vec<f32> = Vec::new();
            device.build_input_stream(&config, move |d: &[i16], _| {
                buf.clear();
                buf.extend(d.iter().map(|s| *s as f32 / 32768.0));
                handle(&buf);
            }, err_fn, None)
        }
        cpal::SampleFormat::U16 => {
            let mut buf: Vec<f32> = Vec::new();
            device.build_input_stream(&config, move |d: &[u16], _| {
                buf.clear();
                buf.extend(d.iter().map(|s| (*s as f32 - 32768.0) / 32768.0));
                handle(&buf);
            }, err_fn, None)
        }
        other => return Err(format!("unsupported microphone format {other:?}")),
    }
    .map_err(|e| e.to_string())?;
    stream.play().map_err(|e| e.to_string())?;
    Ok(stream)
}
