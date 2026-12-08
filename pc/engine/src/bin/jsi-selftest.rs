//! `jsi-selftest <wav> [spoken|written|raw]`: runs a WAV through the whole engine (VAD, language, ASR, cleanup) and
//! prints the same JSON as the Mac app's `JustSayIt --selftest`:
//! `{"asr_ms":..,"cleaned":..,"lang":"..","llm_ms":..,"raw":"..","text":".."}` (keys sorted).
//!
//! Environment (same names as the Mac app): JUSTSAYIT_SELFTEST_REPEAT=n runs the clip n times (n-1 warm-ups to
//! stderr) and prints the last result; JUSTSAYIT_SELFTEST_MODELS overrides the models folder;
//! JUSTSAYIT_SELFTEST_BEFORE=a.wav:b.wav runs other clips first; JUSTSAYIT_TIMING=1 prints timings to stderr.
//! `jsi-selftest --batch <mode> a.wav b.wav ...` loads the models once and prints one JSON line per file (plus "file"
//! and "speech_seconds"); errors become {"file":..,"error":..}. For comparing many clips fast.
//! Extra: JSI_CLEANUP=4b|1.7b, JSI_GPU=auto|cpu|vulkan|cuda|metal, JSI_THREADS=n, JSI_VOCAB=a,b,c (default: vocab.txt).

use jsi_engine::{samples_from_wav, CleanupModel, Engine, EngineConfig, Gpu, Mode};
use std::time::Duration;

fn main() {
    std::process::exit(run());
}

fn mode_of(s: Option<&str>) -> Mode {
    match s {
        Some("written") => Mode::Written,
        Some("raw") => Mode::Raw,
        _ => Mode::Spoken,
    }
}

fn config() -> (EngineConfig, Vec<String>) {
    let env = |k: &str| std::env::var(k).ok();
    let mut cfg = match env("JUSTSAYIT_SELFTEST_MODELS") {
        Some(m) => EngineConfig::new(m),
        None => EngineConfig::default(),
    };
    cfg.cleanup_model = match env("JSI_CLEANUP").as_deref() {
        Some("1.7b") => CleanupModel::Qwen3_1_7b,
        _ => CleanupModel::Qwen3_4b,
    };
    cfg.gpu = match env("JSI_GPU").as_deref() {
        Some("cpu") => Gpu::Cpu,
        Some("vulkan") => Gpu::Vulkan,
        Some("cuda") => Gpu::Cuda,
        Some("metal") => Gpu::Metal,
        _ => Gpu::Auto,
    };
    cfg.threads = env("JSI_THREADS").and_then(|v| v.parse().ok()).unwrap_or(0);
    let vocab: Vec<String> = match env("JSI_VOCAB") {
        Some(v) => v.split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect(),
        None => jsi_core::vocab::load(&jsi_core::paths::vocab_file()),
    };
    (cfg, vocab)
}

fn result_json(r: &jsi_engine::Transcription) -> serde_json::Map<String, serde_json::Value> {
    // keys in sorted order, like the Mac app's JSONSerialization(.sortedKeys)
    let mut m = serde_json::Map::new();
    m.insert("asr_ms".into(), r.asr_ms.into());
    m.insert("cleaned".into(), r.cleaned.into());
    m.insert("lang".into(), r.lang.clone().into());
    m.insert("llm_ms".into(), r.llm_ms.into());
    m.insert("raw".into(), r.raw.clone().into());
    m.insert("text".into(), r.text.clone().into());
    m
}

fn batch(args: &[String]) -> i32 {
    let mode = mode_of(args.first().map(String::as_str));
    let (cfg, vocab) = config();
    let engine = match Engine::start_with(cfg, mode != Mode::Raw) {
        Ok(e) => e,
        Err(e) => {
            eprintln!("selftest failed: {e}");
            return 1;
        }
    };
    let _ = engine.wait_ready(mode != Mode::Raw, Duration::from_secs(120));
    for e in engine.readiness().errors {
        eprintln!("engine: {e}");
    }
    for file in &args[1..] {
        let r = std::fs::read(file)
            .map_err(|e| jsi_engine::EngineError::BadAudio(e.to_string()))
            .and_then(|d| samples_from_wav(&d, 6 * 60))
            .and_then(|s| engine.transcribe(&s, mode, &vocab));
        let mut m = match &r {
            Ok(r) => result_json(r),
            Err(e) => {
                let mut m = serde_json::Map::new();
                m.insert("error".into(), e.to_string().into());
                m
            }
        };
        m.insert("file".into(), file.clone().into());
        if let Ok(r) = &r {
            m.insert("speech_seconds".into(), (r.speech_seconds as f64).into());
        }
        println!("{}", serde_json::Value::Object(m));
    }
    engine.shutdown();
    0
}

fn run() -> i32 {
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).map(String::as_str) == Some("--batch") {
        return batch(&args[2..]);
    }
    let Some(wav) = args.get(1).and_then(|p| std::fs::read(p).ok()) else {
        eprintln!("usage: jsi-selftest file.wav [spoken|written|raw]");
        return 2;
    };
    let mode = mode_of(args.get(2).map(String::as_str));
    let env = |k: &str| std::env::var(k).ok();
    let repeats = env("JUSTSAYIT_SELFTEST_REPEAT").and_then(|v| v.parse::<usize>().ok()).unwrap_or(1).max(1);
    let (cfg, vocab) = config();

    let mut code = 0;
    let engine = match Engine::start_with(cfg, mode != Mode::Raw) {
        Ok(e) => e,
        Err(e) => {
            eprintln!("selftest failed: {e}");
            return 1;
        }
    };
    let result = (|| -> jsi_engine::Result<jsi_engine::Transcription> {
        let samples = samples_from_wav(&wav, 6 * 60)?;
        engine.wait_ready(mode != Mode::Raw, Duration::from_secs(120))?;
        for e in engine.readiness().errors {
            eprintln!("engine: {e}");
        }
        for path in env("JUSTSAYIT_SELFTEST_BEFORE").unwrap_or_default().split(':').filter(|p| !p.is_empty()) {
            if let Ok(d) = std::fs::read(path) {
                let o = engine.transcribe(&samples_from_wav(&d, 6 * 60)?, mode, &vocab)?;
                eprintln!("before: {} asr {} ms, llm {} ms", o.lang, o.asr_ms, o.llm_ms);
            }
        }
        let mut r = engine.transcribe(&samples, mode, &vocab)?;
        for n in 1..repeats {
            eprintln!("warm-up {n}: asr {} ms, llm {} ms", r.asr_ms, r.llm_ms);
            r = engine.transcribe(&samples, mode, &vocab)?;
        }
        Ok(r)
    })();
    match result {
        Ok(r) => println!("{}", serde_json::Value::Object(result_json(&r))),
        Err(e) => {
            eprintln!("selftest failed: {e}");
            code = 1;
        }
    }
    // Release the models first so the process leaves through a normal exit (ggml's static destructors assert while a
    // Metal device still has live buffers).
    engine.shutdown();
    code
}
