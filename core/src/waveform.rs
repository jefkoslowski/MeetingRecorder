//! The player's waveform: one peak per 50 ms is kept for a whole meeting (72,000 numbers an hour),
//! and each drawing resamples them to the columns on screen.

/// Frames per kept peak: 50 ms at 48 kHz.
pub const FRAMES_PER_PEAK: usize = 2_400;

/// The loudest absolute sample of each run of `per_peak` frames; the last run may be shorter.
pub fn block_peaks(samples: &[f32], per_peak: usize) -> Vec<f32> {
    if per_peak == 0 {
        return Vec::new();
    }
    samples.chunks(per_peak).map(|c| c.iter().fold(0f32, |top, s| top.max(s.abs()))).collect()
}

/// `columns` values covering the fraction `from..to` (0...1) of `peaks`, each the loudest peak in its share.
pub fn columns(peaks: &[f32], from: f64, to: f64, columns: usize) -> Vec<f32> {
    if peaks.is_empty() || columns == 0 || to <= from {
        return vec![0.0; columns];
    }
    let n = peaks.len() as f64;
    (0..columns)
        .map(|c| {
            let a = ((from + (to - from) * c as f64 / columns as f64) * n).floor().max(0.0) as usize;
            let b = (((from + (to - from) * (c + 1) as f64 / columns as f64) * n).ceil() as usize).max(a + 1).min(peaks.len());
            peaks.get(a..b).map(|s| s.iter().fold(0f32, |t, p| t.max(*p))).unwrap_or(0.0)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_block_keeps_its_loudest_sample_either_sign() {
        let samples = [0.1, -0.5, 0.2, 0.0, 0.3, 0.05, -0.9];
        assert_eq!(block_peaks(&samples, 3), [0.5, 0.3, 0.9]);
        assert!(block_peaks(&samples, 0).is_empty());
    }

    #[test]
    fn columns_take_the_loudest_peak_of_their_share() {
        let peaks = [0.1, 0.9, 0.2, 0.3, 0.4, 0.8];
        assert_eq!(columns(&peaks, 0.0, 1.0, 3), [0.9, 0.3, 0.8]);
        assert_eq!(columns(&peaks, 0.5, 1.0, 1), [0.8]);
    }

    #[test]
    fn more_columns_than_peaks_repeat_peaks_and_nothing_gives_silence() {
        assert_eq!(columns(&[0.5, 0.25], 0.0, 1.0, 4), [0.5, 0.5, 0.25, 0.25]);
        assert_eq!(columns(&[], 0.0, 1.0, 2), [0.0, 0.0]);
    }
}
