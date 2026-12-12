//! Brings each track to the same speech loudness, as the original's export.rs: one fixed gain per
//! track from the 95th percentile of 50 ms RMS frames.

use crate::format::RATE;

/// About -18 dBFS: loud enough to listen to, with room for peaks.
pub const TARGET: f64 = 0.125;
/// Below this (about -55 dBFS) a track is silence or hiss and is left alone.
pub const SILENT: f64 = 0.0018;
pub const MAX_BOOST_DB: f64 = 24.0;
pub const MAX_CUT_DB: f64 = -12.0;
const FRAME: usize = (RATE / 20) as usize;

#[derive(Default)]
pub struct Analyzer {
    levels: Vec<f64>,
    sum: f64,
    filled: usize,
}

impl Analyzer {
    pub fn add(&mut self, samples: &[i16]) {
        for s in samples {
            let v = f64::from(*s) / 32768.0;
            self.sum += v * v;
            self.filled += 1;
            if self.filled == FRAME {
                self.levels.push((self.sum / self.filled as f64).sqrt());
                self.sum = 0.0;
                self.filled = 0;
            }
        }
    }

    /// The gain in dB; 0 when the track is silent or empty.
    pub fn gain_db(&self) -> f64 {
        if self.levels.is_empty() {
            return 0.0;
        }
        let mut sorted = self.levels.clone();
        sorted.sort_by(f64::total_cmp);
        let p95 = sorted[(sorted.len() - 1) * 95 / 100];
        if p95 < SILENT {
            return 0.0;
        }
        (20.0 * (TARGET / p95).log10()).clamp(MAX_CUT_DB, MAX_BOOST_DB)
    }
}

pub fn gain_db(samples: &[i16]) -> f64 {
    let mut a = Analyzer::default();
    a.add(samples);
    a.gain_db()
}

/// Keeps peaks under 0.9 full scale with a smooth knee.
pub fn limit(x: f32) -> f32 {
    const KNEE: f32 = 0.9;
    let a = x.abs();
    if a <= KNEE {
        return x;
    }
    // tanh keeps the curve continuous at the knee and below full scale.
    let over = ((a - KNEE) / (1.0 - KNEE)).tanh() * (1.0 - KNEE) * 0.99;
    (KNEE + over).copysign(x)
}

pub fn to_i16(x: f32) -> i16 {
    (x * 32767.0).round().clamp(-32768.0, 32767.0) as i16
}

/// Applies `gain_db` then the limiter.
pub fn apply(gain_db: f64, samples: &[i16]) -> Vec<f32> {
    let g = 10f32.powf(gain_db as f32 / 20.0);
    samples.iter().map(|s| limit(f32::from(*s) / 32768.0 * g)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(rms: f64, n: usize) -> Vec<i16> {
        let amp = rms * 2f64.sqrt();
        (0..n).map(|i| (amp * 32767.0 * (i as f64 * 0.05).sin()) as i16).collect()
    }

    #[test]
    fn quiet_speech_is_boosted_to_target() {
        // RMS 0.03 gains 20*log10(0.125/0.03) = 12.4 dB.
        assert!((gain_db(&tone(0.03, RATE as usize * 2)) - 12.4).abs() < 0.3);
    }

    #[test]
    fn hiss_is_left_alone() {
        assert_eq!(gain_db(&vec![20i16; RATE as usize]), 0.0);
    }

    #[test]
    fn boost_is_capped() {
        assert_eq!(gain_db(&tone(0.004 / 2f64.sqrt(), RATE as usize)), 24.0);
    }

    #[test]
    fn limiter_stays_below_full_scale() {
        assert!(limit(5.0) < 1.0 && limit(-5.0) > -1.0 && limit(0.5) == 0.5);
    }
}
