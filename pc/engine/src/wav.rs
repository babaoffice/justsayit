//! 16-bit PCM WAV to 16 kHz mono f32 (port of `WAV.samples` in SpeechEngine.swift).

use crate::{EngineError, Result};

/// 16-bit PCM WAV bytes to 16 kHz mono f32 (mixes channels down and resamples linearly, like the Python engine).
pub fn samples_from_wav(data: &[u8], max_seconds: usize) -> Result<Vec<f32>> {
    let bad = |m: &str| EngineError::BadAudio(m.to_string());
    let u16_at = |o: usize| -> usize { data[o] as usize | (data[o + 1] as usize) << 8 };
    let u32_at = |o: usize| -> usize { u16_at(o) | u16_at(o + 2) << 16 };
    if data.len() <= 44 || &data[0..4] != b"RIFF" || &data[8..12] != b"WAVE" {
        return Err(bad("not a WAV file"));
    }
    let (mut pos, mut rate, mut ch, mut bits, mut fmt_tag) = (12usize, 0usize, 0usize, 0usize, 0usize);
    let mut pcm: Option<(usize, usize)> = None;
    while pos + 8 <= data.len() {
        let id = &data[pos..pos + 4];
        let mut size = u32_at(pos + 4);
        let body = pos + 8;
        if body + size > data.len() {
            size = data.len() - body;
        }
        if id == b"fmt " && size >= 16 {
            fmt_tag = u16_at(body);
            ch = u16_at(body + 2);
            rate = u32_at(body + 4);
            bits = u16_at(body + 14);
        } else if id == b"data" {
            pcm = Some((body, size));
            break;
        }
        pos = body + size + (size & 1);
    }
    let Some((start, len)) = pcm else { return Err(bad("expected 16-bit PCM")) };
    if !(fmt_tag == 1 || fmt_tag == 0xFFFE) || bits != 16 {
        return Err(bad("expected 16-bit PCM"));
    }
    if !(8000..=96000).contains(&rate) || !(1..=8).contains(&ch) {
        return Err(bad("unsupported format"));
    }
    let frames = len / (2 * ch);
    if frames == 0 {
        return Err(bad("no audio"));
    }
    if frames > max_seconds * rate {
        return Err(bad("audio is too long"));
    }
    let mut mono = vec![0f32; frames];
    for (i, m) in mono.iter_mut().enumerate() {
        let mut acc = 0f32;
        for c in 0..ch {
            let o = start + (i * ch + c) * 2;
            acc += i16::from_le_bytes([data[o], data[o + 1]]) as f32;
        }
        *m = acc / ch as f32 / 32768.0;
    }
    if rate == 16000 {
        return Ok(mono);
    }
    let n = frames * 16000 / rate;
    let step = (frames - 1) as f64 / (n.max(2) - 1) as f64;
    let mut out = vec![0f32; n];
    for (i, o) in out.iter_mut().enumerate() {
        let x = i as f64 * step;
        let j = x as usize;
        let f = (x - j as f64) as f32;
        *o = mono[j] * (1.0 - f) + mono[(j + 1).min(frames - 1)] * f;
    }
    Ok(out)
}
