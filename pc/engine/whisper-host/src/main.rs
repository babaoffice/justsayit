//! `jsi-whisper-host`: Whisper (whisper.cpp) in its own process, for `jsi-engine`.
//!
//! Why a process: whisper.cpp and llama.cpp each carry their own, different copy of ggml (0.9.x vs 0.26). Linked into one
//! executable the linker silently keeps one copy and one of the two libraries then calls the wrong ggml. The Mac app
//! solved it with one framework per library; here it is one process per library.
//!
//! Protocol (binary, both ways, stdin/stdout; nothing else may be written to stdout):
//!   frame   = u32 LE json_len, json bytes, u32 LE data_len, data bytes (f32 LE samples in requests)
//!   request = {"op":"detect"} | {"op":"transcribe","lang":"en","prompt":"..."} | {"op":"quit"}
//!   reply   = {"ok":true,"probs":[["en",0.93],...]} | {"ok":true,"text":"..."} | {"ok":false,"error":"..."}
//! The first frame the host sends is {"ok":true,"ready":true,"gpu":bool} once the model is loaded, or an error.
//! Args: --model <ggml file> [--threads N] [--gpu auto|cpu|metal|vulkan|cuda]. EOF on stdin ends the process.

use serde_json::{json, Value};
use std::ffi::c_void;
use std::io::{self, Read, Write};
use whisper_rs::{FullParams, SamplingStrategy, WhisperContext, WhisperContextParameters, WhisperState};

/// Returned from whisper's "encoder begins" callback to stop `whisper_full` right after the mel spectrogram: language
/// detection only needs the mel and the (short) audio context that `whisper_full` sets up.
unsafe extern "C" fn stop_before_encoder(
    _ctx: *mut whisper_rs::whisper_rs_sys::whisper_context,
    _state: *mut whisper_rs::whisper_rs_sys::whisper_state,
    _user: *mut c_void,
) -> bool {
    false
}

fn read_frame(r: &mut impl Read) -> io::Result<Option<(Value, Vec<u8>)>> {
    let mut len = [0u8; 4];
    match r.read_exact(&mut len) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(e) => return Err(e),
    }
    let mut json = vec![0u8; u32::from_le_bytes(len) as usize];
    r.read_exact(&mut json)?;
    r.read_exact(&mut len)?;
    let mut data = vec![0u8; u32::from_le_bytes(len) as usize];
    r.read_exact(&mut data)?;
    let v = serde_json::from_slice(&json).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    Ok(Some((v, data)))
}

fn write_frame(w: &mut impl Write, v: &Value) -> io::Result<()> {
    let json = serde_json::to_vec(v).unwrap();
    w.write_all(&(json.len() as u32).to_le_bytes())?;
    w.write_all(&json)?;
    w.write_all(&0u32.to_le_bytes())?;
    w.flush()
}

fn samples_of(data: &[u8]) -> Vec<f32> {
    data.chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect()
}

struct Whisper<'a> {
    /// Used only for language detection. whisper.cpp's `lang_detect` decodes `[sot]` into the decoder's key/value cache
    /// without clearing it, so after a transcription (whose cache holds `<|en|>` ...) the detection is biased to the
    /// previous language (French read as English 88%). A state that never transcribes has nothing stale to read.
    detect_state: WhisperState,
    state: WhisperState,
    threads: i32,
    _ctx: &'a WhisperContext,
}

impl Whisper<'_> {
    /// Language probabilities from the first seconds of audio, keyed by language code.
    ///
    /// The encoder is the expensive part (about 300 ms for a full 30 s window), and a language is clear from the first
    /// few seconds, so detection uses a shortened audio context (6-10 s) and costs about 100 ms. whisper.cpp only
    /// takes the context as a `whisper_full` parameter, so a first `whisper_full` call computes the mel spectrogram
    /// and sets the context, then stops at once (its encoder-begin callback says no); `lang_detect` then encodes
    /// with that short context and returns the probabilities. `transcribe` sets the full window again.
    fn detect(&mut self, samples: &[f32]) -> Vec<(String, f32)> {
        let n = samples.len().min(9 * 16000);
        if n == 0 {
            return vec![];
        }
        let ac = ((n / 16000 * 50 + 50) as i32).clamp(300, 1500);
        let mut p = FullParams::new(SamplingStrategy::Greedy { best_of: 5 });
        p.set_n_threads(self.threads);
        p.set_print_special(false);
        p.set_print_progress(false);
        p.set_print_realtime(false);
        p.set_print_timestamps(false);
        p.set_audio_ctx(ac);
        p.set_language(Some("en"));
        unsafe { p.set_start_encoder_callback(Some(stop_before_encoder)) };
        let _ = self.detect_state.full(p, &samples[..n]); // returns an error code on purpose (the callback stopped it)
        match self.detect_state.lang_detect(0, self.threads as usize) {
            Ok((top, probs)) => {
                if std::env::var_os("JSI_LOG").is_some() {
                    let mut v: Vec<(usize, f32)> = probs.iter().copied().enumerate().collect();
                    v.sort_by(|a, b| b.1.total_cmp(&a.1));
                    eprintln!("detect: top id {top}, n={n}, ac={ac}, best {:?}", &v[..3.min(v.len())]);
                }
                probs
                .iter()
                .enumerate()
                .filter_map(|(i, pr)| whisper_rs::get_lang_str(i as i32).map(|s| (s.to_string(), *pr)))
                .collect()
            }
            Err(e) => {
                if std::env::var_os("JSI_LOG").is_some() {
                    eprintln!("detect failed: {e}");
                }
                vec![]
            }
        }
    }

    fn transcribe(&mut self, samples: &[f32], lang: &str, prompt: &str) -> Result<String, String> {
        if samples.is_empty() {
            return Ok(String::new());
        }
        let mut p = FullParams::new(SamplingStrategy::Greedy { best_of: 5 });
        p.set_n_threads(self.threads);
        p.set_translate(false);
        p.set_no_context(true);
        p.set_no_timestamps(true);
        p.set_single_segment(false);
        p.set_print_special(false);
        p.set_print_progress(false);
        p.set_print_realtime(false);
        p.set_print_timestamps(false);
        p.set_temperature(0.0);
        p.set_temperature_inc(0.0); // no fallback re-decodes: deterministic and fast
        p.set_suppress_nst(true);
        p.set_detect_language(false);
        p.set_audio_ctx(0); // full 30 s window: reduced context costs accuracy (and resets what detect set)
        p.set_language(Some(lang));
        if !prompt.is_empty() {
            p.set_initial_prompt(prompt);
        }
        self.state.full(p, samples).map_err(|e| format!("whisper_full: {e}"))?;
        let mut text = String::new();
        for i in 0..self.state.full_n_segments() {
            if let Some(seg) = self.state.get_segment(i) {
                if let Ok(s) = seg.to_str_lossy() {
                    text.push_str(&s);
                }
            }
        }
        Ok(text.trim().to_string())
    }
}

fn arg(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut out = io::stdout().lock();
    let fail = |out: &mut io::StdoutLock, msg: String| -> ! {
        let _ = write_frame(out, &json!({"ok": false, "error": msg}));
        std::process::exit(1);
    };
    let Some(model) = arg(&args, "--model") else { fail(&mut out, "missing --model".into()) };
    let threads: i32 = arg(&args, "--threads").and_then(|t| t.parse().ok()).unwrap_or(4).max(1);
    let gpu = arg(&args, "--gpu").unwrap_or_else(|| "auto".into());
    let use_gpu = gpu != "cpu";

    let mut cp = WhisperContextParameters::default();
    cp.use_gpu(use_gpu);
    cp.flash_attn(use_gpu); // flash attention is for the GPU path (Swift: both on)
    let ctx = match WhisperContext::new_with_params(&model, cp) {
        Ok(c) => c,
        Err(e) => fail(&mut out, format!("could not load the Whisper model: {e}")),
    };
    let state = match ctx.create_state() {
        Ok(s) => s,
        Err(e) => fail(&mut out, format!("could not create the Whisper state: {e}")),
    };
    let detect_state = match ctx.create_state() {
        Ok(s) => s,
        Err(e) => fail(&mut out, format!("could not create the Whisper state: {e}")),
    };
    let mut w = Whisper { detect_state, state, threads, _ctx: &ctx };
    if write_frame(&mut out, &json!({"ok": true, "ready": true, "gpu": use_gpu})).is_err() {
        return;
    }

    let stdin = io::stdin();
    let mut input = stdin.lock();
    loop {
        let (req, data) = match read_frame(&mut input) {
            Ok(Some(f)) => f,
            _ => break, // parent gone or protocol error: leave
        };
        let reply = match req["op"].as_str().unwrap_or("") {
            "detect" => {
                let probs = w.detect(&samples_of(&data));
                json!({"ok": true, "probs": probs})
            }
            "transcribe" => {
                let lang = req["lang"].as_str().unwrap_or("en");
                let prompt = req["prompt"].as_str().unwrap_or("");
                match w.transcribe(&samples_of(&data), lang, prompt) {
                    Ok(t) => json!({"ok": true, "text": t}),
                    Err(e) => json!({"ok": false, "error": e}),
                }
            }
            "quit" => break,
            other => json!({"ok": false, "error": format!("unknown op {other}")}),
        };
        if write_frame(&mut out, &reply).is_err() {
            break;
        }
    }
    // Free the Whisper state and context in order before the process exits (ggml's static destructors can assert
    // while a Metal buffer is still alive).
    drop(w);
    drop(ctx);
}
