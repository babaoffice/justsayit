//! Microphone samples to mono 16 kHz f32 (what the engine wants). Interleaved device frames in, 16 kHz mono out.
//! Down-sampling averages the input over each output sample (a box filter: cheap, and enough to keep speech clean).

pub const TARGET_RATE: u32 = 16_000;

pub struct Resampler {
    step: f64,        // input samples per output sample
    acc: f64,         // sum of weighted input samples in the current output bin
    filled: f64,      // how much of the current bin is filled (0..step)
    prev: f32,        // last input sample (for the up-sampling path)
    pos: f64,         // up-sampling: position inside the input
    channels: usize,
}

impl Resampler {
    pub fn new(in_rate: u32, channels: u16) -> Self {
        Self { step: in_rate.max(1) as f64 / TARGET_RATE as f64, acc: 0.0, filled: 0.0, prev: 0.0, pos: 0.0, channels: channels.max(1) as usize }
    }

    /// Mixes the channels to mono and resamples. Appends to `out`.
    pub fn process(&mut self, interleaved: &[f32], out: &mut Vec<f32>) {
        let ch = self.channels;
        for frame in interleaved.chunks_exact(ch) {
            let mono = if ch == 1 { frame[0] } else { frame.iter().sum::<f32>() / ch as f32 };
            self.push(mono, out);
        }
    }

    fn push(&mut self, x: f32, out: &mut Vec<f32>) {
        if self.step < 1.0 {
            // Up-sampling (a device below 16 kHz): linear interpolation.
            while self.pos < 1.0 {
                out.push(self.prev + (x - self.prev) * self.pos as f32);
                self.pos += self.step;
            }
            self.pos -= 1.0;
            self.prev = x;
            return;
        }
        let mut w = 1.0f64;
        loop {
            let take = w.min(self.step - self.filled);
            self.acc += x as f64 * take;
            self.filled += take;
            w -= take;
            if self.filled >= self.step - 1e-9 {
                out.push((self.acc / self.step) as f32);
                self.acc = 0.0;
                self.filled = 0.0;
            }
            if w <= 1e-9 {
                break;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_rate_is_a_copy() {
        let mut r = Resampler::new(16_000, 1);
        let mut out = vec![];
        r.process(&[0.1, 0.2, 0.3], &mut out);
        assert_eq!(out, [0.1, 0.2, 0.3]);
    }

    #[test]
    fn forty_eight_k_stereo_to_sixteen_k_mono() {
        let mut r = Resampler::new(48_000, 2);
        let mut out = vec![];
        // 480 frames (10 ms) of stereo DC 0.5 / 0.3 -> mono 0.4 -> 160 samples of 0.4
        let input: Vec<f32> = (0..480).flat_map(|_| [0.5f32, 0.3]).collect();
        r.process(&input, &mut out);
        assert_eq!(out.len(), 160);
        assert!(out.iter().all(|v| (v - 0.4).abs() < 1e-5));
    }

    #[test]
    fn fractional_ratio_keeps_the_length() {
        let mut r = Resampler::new(44_100, 1);
        let mut out = vec![];
        let input = vec![0.25f32; 44_100];
        r.process(&input, &mut out);
        assert!((out.len() as i64 - 16_000).abs() <= 1, "{}", out.len());
        assert!(out.iter().all(|v| (v - 0.25).abs() < 1e-4));
    }

    #[test]
    fn chunks_give_the_same_result_as_one_piece() {
        let input: Vec<f32> = (0..4410).map(|i| ((i as f32) * 0.01).sin()).collect();
        let mut a = Resampler::new(44_100, 1);
        let mut one = vec![];
        a.process(&input, &mut one);
        let mut b = Resampler::new(44_100, 1);
        let mut many = vec![];
        for c in input.chunks(333) {
            b.process(c, &mut many);
        }
        assert_eq!(one.len(), many.len());
        assert!(one.iter().zip(&many).all(|(x, y)| (x - y).abs() < 1e-5));
    }

    #[test]
    fn eight_k_is_upsampled() {
        let mut r = Resampler::new(8_000, 1);
        let mut out = vec![];
        r.process(&vec![0.5f32; 8_000], &mut out);
        assert!((out.len() as i64 - 16_000).abs() <= 2, "{}", out.len());
    }
}
