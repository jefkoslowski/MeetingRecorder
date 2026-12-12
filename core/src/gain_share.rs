//! Mixes several microphones into one by gain sharing, as the original's audio.rs does: each
//! block's gain follows that mic's share of the recent power, so the mic someone speaks into
//! dominates and the idle ones fade out.

/// How much of the last block's level carries over: about 50 ms of memory.
const SMOOTHING: f64 = 0.6;

pub struct GainSharer {
    envelope: Vec<f64>,
    gains: Vec<f64>,
}

impl GainSharer {
    pub fn new(inputs: usize) -> Self {
        GainSharer { envelope: vec![0.0; inputs], gains: vec![1.0 / inputs as f64; inputs] }
    }

    /// Mixes one block per input; a shorter block is silence after its end.
    pub fn mix(&mut self, blocks: &[Vec<i16>]) -> Vec<i16> {
        let n = blocks.len();
        let count = blocks.iter().map(Vec::len).max().unwrap_or(0);
        if n == 0 || count == 0 {
            return Vec::new();
        }
        for (e, block) in self.envelope.iter_mut().zip(blocks) {
            let power = block.iter().map(|s| (f64::from(*s) / 32768.0).powi(2)).sum::<f64>() / count as f64;
            *e = SMOOTHING * *e + (1.0 - SMOOTHING) * power;
        }
        let total: f64 = self.envelope.iter().sum::<f64>() + 1e-12;
        let target: Vec<f64> = self.envelope.iter().map(|e| e / total).collect();
        let mut out = vec![0i16; count];
        for (i, o) in out.iter_mut().enumerate() {
            // From the last block's gains to this one's across the block, so no step is audible.
            let t = i as f64 / count as f64;
            let mut sum = 0.0;
            for k in 0..n {
                if let Some(s) = blocks[k].get(i) {
                    sum += f64::from(*s) * (self.gains[k] + (target[k] - self.gains[k]) * t);
                }
            }
            *o = sum.round().clamp(-32768.0, 32767.0) as i16;
        }
        self.gains = target;
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(amp: f64, n: usize) -> Vec<i16> {
        (0..n).map(|i| (amp * 32767.0 * (i as f64 * 0.1).sin()) as i16).collect()
    }

    #[test]
    fn the_speaking_mic_wins_over_the_idle_one() {
        let mut s = GainSharer::new(2);
        let mut out = Vec::new();
        for _ in 0..10 {
            out = s.mix(&[tone(0.5, 960), tone(0.001, 960)]);
        }
        let loud = tone(0.5, 960);
        let got: f64 = out.iter().map(|v| f64::from(*v).abs()).sum();
        let want: f64 = loud.iter().map(|v| f64::from(*v).abs()).sum();
        // Almost all of the speaking mic comes through: gain near 1, not 1/2.
        assert!(got / want > 0.95, "ratio {}", got / want);
    }

    #[test]
    fn a_shorter_track_is_silence_after_its_end() {
        let mut s = GainSharer::new(2);
        assert_eq!(s.mix(&[tone(0.3, 960), tone(0.3, 100)]).len(), 960);
        // Once the short track is over, the long one is no longer shared with it and comes through whole.
        let mut out = Vec::new();
        for _ in 0..10 {
            out = s.mix(&[tone(0.3, 960), Vec::new()]);
        }
        let got: f64 = out.iter().map(|v| f64::from(*v).abs()).sum();
        let want: f64 = tone(0.3, 960).iter().map(|v| f64::from(*v).abs()).sum();
        assert!(got / want > 0.95, "ratio {}", got / want);
    }
}
