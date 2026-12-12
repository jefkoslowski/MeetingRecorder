//! Level meters and the wave history behind each input's drawing.

/// How many readings a wave keeps: 150 at 50 per second, three seconds.
pub const HISTORY: usize = 150;
const FLOOR_DB: f64 = -60.0;

/// Maps a linear peak to 0..=1 on a -60 dB..0 dB scale.
pub fn level(peak: f32) -> f64 {
    if peak <= 0.0 {
        return 0.0;
    }
    (1.0 - 20.0 * f64::from(peak).log10() / FLOOR_DB).clamp(0.0, 1.0)
}

pub fn peak_of(samples: &[i16]) -> f32 {
    let top = samples.iter().map(|s| i32::from(*s).abs()).max().unwrap_or(0);
    top as f32 / 32768.0
}

/// A fixed-length ring of readings, oldest first.
#[derive(Clone, Debug, PartialEq)]
pub struct WaveHistory {
    values: Vec<f64>,
}

impl WaveHistory {
    pub fn new(capacity: usize) -> Self {
        WaveHistory { values: vec![0.0; capacity] }
    }

    pub fn push(&mut self, v: f64) {
        if !self.values.is_empty() {
            self.values.remove(0);
            self.values.push(v);
        }
    }

    pub fn values(&self) -> &[f64] {
        &self.values
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scale_runs_minus_60_to_zero_db() {
        assert_eq!(level(0.0), 0.0);
        assert_eq!(level(1.0), 1.0);
        assert!(level(0.001).abs() < 1e-6); // -60 dB
        assert!((level(0.031_622_776) - 0.5).abs() < 1e-6); // -30 dB
    }

    #[test]
    fn peak_is_the_loudest_sample_in_full_scale() {
        assert_eq!(peak_of(&[0, -16384, 100]), 0.5);
        assert_eq!(peak_of(&[]), 0.0);
    }

    #[test]
    fn history_keeps_its_length() {
        let mut h = WaveHistory::new(3);
        h.push(0.5);
        h.push(0.7);
        assert_eq!(h.values(), &[0.0, 0.5, 0.7]);
    }
}
