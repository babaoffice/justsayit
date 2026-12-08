//! The numbers behind the overlay's level meter (port of `LevelMeter.swift`). Pure: no audio, no UI.
//!
//! The recorder measures every 20 ms of the real microphone signal (`measure`), turns it into one 0..1 level (`level`),
//! and the app smooths it (`LevelSmoother`) and keeps a short scrolling history (`LevelTrace`). Nothing here invents
//! movement: silence gives exactly 0, so the bars stay a flat line.

/// Signals below `FLOOR_DB` count as silence (room noise); `CEIL_DB` is "very loud speech" (bars at full height).
pub const FLOOR_DB: f32 = -50.0;
pub const CEIL_DB: f32 = -14.0;
/// 20 ms of 16 kHz audio: the unit the recorder measures.
pub const CHUNK: usize = 320;
pub const BAR_COUNT: usize = 24;

/// RMS and peak (both 0..1) of the samples.
pub fn measure(samples: &[f32]) -> (f32, f32) {
    if samples.is_empty() {
        return (0.0, 0.0);
    }
    let mut sum = 0.0f32;
    let mut peak = 0.0f32;
    for &s in samples {
        sum += s * s;
        peak = peak.max(s.abs());
    }
    ((sum / samples.len() as f32).sqrt(), peak)
}

/// One 0..1 level: RMS carries it, the peak adds the quick consonant "tick".
pub fn level(rms: f32, peak: f32) -> f32 {
    (norm(rms) * 0.85 + norm(peak) * 0.15).min(1.0)
}

/// Amplitude (0..1) to 0..1 on a decibel scale between the floor and the ceiling. Below the floor = 0.
pub fn norm(amplitude: f32) -> f32 {
    if amplitude <= 0.000_01 {
        return 0.0;
    }
    let db = 20.0 * amplitude.log10();
    if db <= FLOOR_DB {
        return 0.0;
    }
    ((db - FLOOR_DB) / (CEIL_DB - FLOOR_DB)).min(1.0)
}

/// Fast attack, slower decay, so the bars jump up with the voice and fall back smoothly.
#[derive(Clone, Copy, Debug)]
pub struct LevelSmoother {
    pub value: f32,
    pub attack: f32,
    pub decay: f32,
}

impl Default for LevelSmoother {
    fn default() -> Self {
        Self { value: 0.0, attack: 0.65, decay: 0.2 }
    }
}

impl LevelSmoother {
    pub fn step(&mut self, target: f32) -> f32 {
        let k = if target > self.value { self.attack } else { self.decay };
        self.value += (target - self.value) * k;
        if self.value < 0.003 && target == 0.0 {
            self.value = 0.0; // settle exactly on the idle line
        }
        self.value
    }
}

/// The scrolling bars: `count - 1` finished bars plus the live one on the right. A new bar is finished every
/// `TICKS_PER_BAR` ticks (30 ticks a second, 2 ticks a bar: 24 bars show about 1.5 s) and keeps the loudest value seen
/// in those ticks, so a short syllable is never lost.
#[derive(Clone, Debug)]
pub struct LevelTrace {
    finished: Vec<f32>,
    live: f32,
    since_finish: f32,
    ticks: usize,
}

pub const TICKS_PER_BAR: usize = 2;

impl LevelTrace {
    pub fn new(count: usize) -> Self {
        Self { finished: vec![0.0; count.max(2) - 1], live: 0.0, since_finish: 0.0, ticks: 0 }
    }

    pub fn bars(&self) -> Vec<f32> {
        let mut v = self.finished.clone();
        v.push(self.live);
        v
    }

    pub fn push(&mut self, level: f32) {
        self.live = level;
        self.since_finish = self.since_finish.max(level);
        self.ticks += 1;
        if self.ticks >= TICKS_PER_BAR {
            self.finished.remove(0);
            self.finished.push(self.since_finish);
            self.since_finish = 0.0;
            self.ticks = 0;
        }
    }

    pub fn reset(&mut self) {
        *self = LevelTrace::new(self.finished.len() + 1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn silence_is_exactly_zero() {
        assert_eq!(level(0.0, 0.0), 0.0);
        assert_eq!(level(0.0008, 0.002), 0.0);
        assert_eq!(norm(0.0016), 0.0, "room noise (-56 dB)");
    }

    #[test]
    fn speech_levels() {
        let speech = level(0.06, 0.25);
        assert!(speech > 0.4 && speech < 0.85, "{speech}");
        let loud = level(0.25, 0.8);
        assert!(loud > 0.95 && loud <= 1.0, "{loud}");
    }

    #[test]
    fn measure_a_sine() {
        let sine: Vec<f32> = (0..320).map(|i| 0.1 * (i as f32 * 0.3).sin()).collect();
        let (rms, peak) = measure(&sine);
        assert!((rms - 0.0707).abs() < 0.004 && (peak - 0.1).abs() < 0.002, "{rms} {peak}");
        assert_eq!(measure(&[]), (0.0, 0.0));
    }

    #[test]
    fn smoother_attacks_fast_and_decays_slowly() {
        let mut s = LevelSmoother::default();
        let up: Vec<f32> = (0..3).map(|_| s.step(0.9)).collect();
        assert!(*up.last().unwrap() > 0.7);
        let down: Vec<f32> = (0..30).map(|_| s.step(0.0)).collect();
        assert!(down[0] > 0.5 && *down.last().unwrap() == 0.0);
    }

    #[test]
    fn trace_scrolls() {
        let mut t = LevelTrace::new(24);
        assert!(t.bars().len() == 24 && t.bars().iter().all(|b| *b == 0.0));
        for _ in 0..10 {
            t.push(0.8);
        }
        for _ in 0..10 {
            t.push(0.0);
        }
        let b = t.bars();
        assert_eq!(b.iter().filter(|x| **x > 0.5).count(), 5);
        assert!(*b.last().unwrap() == 0.0 && b.len() == 24);
    }
}
