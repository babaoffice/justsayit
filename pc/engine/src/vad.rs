//! Silero VAD and SenseVoice through sherpa-onnx (port of SherpaBackend.swift).

use crate::{EngineError, Result};
use sherpa_onnx::{
    OfflineRecognizer, OfflineRecognizerConfig, SileroVadModelConfig, VadModelConfig, VoiceActivityDetector,
};
use std::ops::Range;
use std::path::Path;

pub const SAMPLE_RATE: i32 = 16000;

fn path_str(p: &Path) -> Result<String> {
    p.to_str().map(str::to_string).ok_or_else(|| EngineError::LoadFailed("a model path is not valid UTF-8".into()))
}

pub struct SileroVad {
    vad: VoiceActivityDetector,
}

impl SileroVad {
    pub fn new(model: &Path) -> Result<Self> {
        let cfg = VadModelConfig {
            silero_vad: SileroVadModelConfig {
                model: Some(path_str(model)?),
                // far under the 0.5 default: soft, distant and synthetic voices score low, and a sentence must not
                // lose its start (silence, noise, tones and clicks still give no segment)
                threshold: 0.15,
                min_silence_duration: 0.4,
                min_speech_duration: 0.2,
                window_size: 512,
                max_speech_duration: 30.0,
            },
            sample_rate: SAMPLE_RATE,
            num_threads: 1,
            provider: Some("cpu".into()),
            debug: false,
            ..Default::default()
        };
        let vad = VoiceActivityDetector::create(&cfg, 120.0).ok_or_else(|| EngineError::LoadFailed("VAD".into()))?;
        Ok(SileroVad { vad })
    }

    /// A gain that brings the loud frames of a quiet recording up to a normal speech level, for the VAD only (the
    /// recogniser gets the original samples). Silero gives a low speech probability to soft or distant voices, and
    /// then drops the start of a sentence. Recordings that are mostly very quiet noise are left alone (gain 1), and
    /// the gain is capped, so hiss does not turn into "speech".
    pub fn gain(samples: &[f32]) -> f32 {
        let frame = 512;
        if samples.len() < frame {
            return 1.0;
        }
        let mut levels: Vec<f32> = samples
            .chunks_exact(frame)
            .map(|c| (c.iter().map(|x| x * x).sum::<f32>() / frame as f32).sqrt())
            .collect();
        levels.sort_by(|a, b| a.total_cmp(b));
        let loud = levels[((levels.len() - 1) as f32 * 0.9) as usize];
        if loud < 0.004 {
            return 1.0;
        }
        (0.2 / loud).max(1.0).min(8.0)
    }

    /// Grows each segment outwards while there still is sound, so a sentence the VAD only half recognised (it is slow
    /// to notice soft or synthetic voices and then misses the start) is not cut. A segment stops growing at a quiet
    /// stretch of `max_quiet` seconds, where quiet means below a few times the recording's noise floor.
    /// The VAD stays the gate: with no segment from it, nothing is added.
    pub fn extend(segments: &[Range<usize>], samples: &[f32], max_quiet: f64) -> Vec<Range<usize>> {
        let frame = 320; // 20 ms
        let n = samples.len() / frame;
        if segments.is_empty() || n <= 4 {
            return segments.to_vec();
        }
        let level: Vec<f32> = (0..n)
            .map(|f| (samples[f * frame..(f + 1) * frame].iter().map(|x| x * x).sum::<f32>() / frame as f32).sqrt())
            .collect();
        let mut sorted = level.clone();
        sorted.sort_by(|a, b| a.total_cmp(b));
        let floor = sorted[n / 5];
        let limit = (floor * 4.0).max(0.004);
        let max_run = (max_quiet * 50.0) as usize;
        // frame index of the last sound frame found walking from `start`
        let grow = |start: usize, step: isize| -> usize {
            let (mut f, mut last, mut quiet) = (start as isize, start, 0usize);
            while f >= 0 && (f as usize) < n {
                if level[f as usize] >= limit {
                    last = f as usize;
                    quiet = 0;
                } else {
                    quiet += 1;
                    if quiet >= max_run {
                        break;
                    }
                }
                f += step;
            }
            last
        };
        let mut out: Vec<Range<usize>> = Vec::new();
        for seg in segments {
            let a = grow((seg.start / frame).min(n - 1), -1) * frame;
            let b = ((grow(((seg.end.saturating_sub(1)) / frame).min(n - 1), 1) + 1) * frame).min(samples.len());
            let r = seg.start.min(a)..seg.end.max(b);
            match out.last_mut() {
                Some(last) if r.start <= last.end => last.end = last.end.max(r.end),
                _ => out.push(r),
            }
        }
        out
    }

    /// Speech segments as [start, end) sample ranges.
    pub fn segments(&self, input: &[f32]) -> Vec<Range<usize>> {
        let g = Self::gain(input);
        let scaled: Vec<f32>;
        let samples: &[f32] = if g == 1.0 {
            input
        } else {
            scaled = input.iter().map(|x| (x * g).clamp(-1.0, 1.0)).collect();
            &scaled
        };
        let v = &self.vad;
        v.reset();
        let mut out = Vec::new();
        let drain = |out: &mut Vec<Range<usize>>| {
            while !v.is_empty() {
                if let Some(seg) = v.front() {
                    let (s, n) = (seg.start().max(0) as usize, seg.n().max(0) as usize);
                    if n > 0 {
                        out.push(s..s + n);
                    }
                }
                v.pop();
            }
        };
        for chunk in samples.chunks(512) {
            v.accept_waveform(chunk);
            drain(&mut out);
        }
        v.flush();
        drain(&mut out);
        out
    }
}

pub struct SenseVoice {
    rec: OfflineRecognizer,
}

impl SenseVoice {
    pub fn new(model: &Path, tokens: &Path, threads: usize) -> Result<Self> {
        let mut cfg = OfflineRecognizerConfig::default();
        cfg.feat_config.sample_rate = SAMPLE_RATE;
        cfg.feat_config.feature_dim = 80;
        cfg.model_config.sense_voice.model = Some(path_str(model)?);
        cfg.model_config.sense_voice.language = Some(String::new()); // "" = auto
        cfg.model_config.sense_voice.use_itn = true;
        cfg.model_config.tokens = Some(path_str(tokens)?);
        cfg.model_config.num_threads = threads as i32;
        cfg.model_config.provider = Some("cpu".into());
        cfg.model_config.debug = false;
        cfg.decoding_method = Some("greedy_search".into());
        let rec = OfflineRecognizer::create(&cfg).ok_or_else(|| EngineError::LoadFailed("SenseVoice".into()))?;
        Ok(SenseVoice { rec })
    }

    /// The text and the language tag SenseVoice heard ("zh", "yue", "en", "ja", "ko", or "" if none).
    pub fn run(&self, samples: &[f32]) -> (String, String) {
        let stream = self.rec.create_stream();
        stream.accept_waveform(SAMPLE_RATE, samples);
        self.rec.decode(&stream);
        let Some(res) = stream.get_result() else { return (String::new(), String::new()) };
        (res.text.trim().to_string(), res.lang.trim_matches(|c: char| c == '<' || c == '|' || c == '>' || c == ' ').to_string())
    }
}
