//! Keeps one track in step with the clock, as the original's Timeline: a track that falls behind
//! (a device dropped, a Bluetooth headset switched profile) catches up with silence, and time
//! spent paused does not count. Times are seconds on any monotonic clock.

use crate::format::RATE;

/// Nothing for this long counts as a quiet spell.
pub const STALL: f64 = 0.25;

pub struct Timeline {
    origin: f64,
    paused_at: Option<f64>,
    last_arrival: f64,
    quiet: bool,
    /// Frames in the file, silence included.
    pub frames: usize,
}

impl Timeline {
    pub fn new(at: f64) -> Self {
        Timeline { origin: at, paused_at: None, last_arrival: at, quiet: false, frames: 0 }
    }

    pub fn set_paused(&mut self, paused: bool, at: f64) {
        if paused {
            self.paused_at.get_or_insert(at);
        } else if let Some(began) = self.paused_at.take() {
            self.origin += (at - began).max(0.0);
            self.last_arrival = at;
        }
    }

    fn due(&self, at: f64) -> usize {
        ((at - self.origin).max(0.0) * f64::from(RATE)) as usize
    }

    /// Silence to write before a chunk of `chunk_frames` that arrives at `at`: what the track is
    /// short of, but only after a quiet spell or at a device's first chunk. A read that returns
    /// at once finds audio that was only waiting for us, and the track catches up by itself.
    /// The chunk is placed where its last sample was captured (`captured_at`, never after `at`), not
    /// where it arrived: a Bluetooth input delivers its first buffers a few tenths of a second
    /// late, and arrival time would push the voice that far behind the other tracks.
    pub fn silence_before(&mut self, chunk_frames: usize, at: f64, first: bool, captured_at: f64) -> usize {
        if first || at - self.last_arrival > STALL {
            self.quiet = true;
        }
        self.last_arrival = at;
        if !self.quiet {
            return 0;
        }
        self.due(captured_at.min(at)).saturating_sub(self.frames + chunk_frames)
    }

    /// Silence to write when no chunk has come for a while (a device that is gone), so the track
    /// follows the clock. Zero while paused or flowing.
    pub fn silence_when_idle(&mut self, at: f64) -> usize {
        if self.paused_at.is_some() || at - self.last_arrival <= STALL {
            return 0;
        }
        self.quiet = true;
        self.due(at).saturating_sub(self.frames)
    }

    /// A write failed: the file holds `frames` frames, and the track is behind until silence
    /// catches it up.
    pub fn lost(&mut self, frames: usize) {
        self.frames = frames;
        self.quiet = true;
    }

    pub fn wrote(&mut self, count: usize) {
        self.frames += count;
        self.quiet = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::CHUNK_FRAMES;

    fn running(seconds: usize) -> Timeline {
        let mut t = Timeline::new(0.0);
        t.wrote(seconds * RATE as usize);
        t.silence_before(0, seconds as f64, false, seconds as f64); // the last chunk arrived just now
        t
    }

    #[test]
    fn audio_that_keeps_coming_needs_nothing() {
        let mut t = running(10);
        assert_eq!(t.silence_before(CHUNK_FRAMES, 10.02, false, 10.02), 0);
    }

    #[test]
    fn a_stalled_device_catches_up_with_silence() {
        let mut t = running(10);
        // Nothing for 2 s, then a chunk: 2 s of silence minus the chunk itself.
        assert_eq!(t.silence_before(CHUNK_FRAMES, 12.0, false, 12.0), 2 * RATE as usize - CHUNK_FRAMES);
    }

    #[test]
    fn a_device_that_is_gone_follows_the_clock() {
        let mut t = running(10);
        assert_eq!(t.silence_when_idle(10.1), 0);
        let n = t.silence_when_idle(11.0);
        assert_eq!(n, RATE as usize);
        t.wrote(n);
        assert_eq!(t.silence_when_idle(11.5), RATE as usize / 2);
    }

    #[test]
    fn paused_time_does_not_count() {
        let mut t = running(10);
        t.set_paused(true, 10.0);
        assert_eq!(t.silence_when_idle(15.0), 0);
        t.set_paused(false, 15.0);
        assert_eq!(t.silence_before(CHUNK_FRAMES, 15.02, false, 15.02), 0);
    }

    #[test]
    fn first_chunk_of_a_late_device_starts_with_silence() {
        let mut t = Timeline::new(0.0);
        assert_eq!(t.silence_before(CHUNK_FRAMES, 1.0, true, 1.0), RATE as usize - CHUNK_FRAMES);
    }

    #[test]
    fn a_late_first_chunk_is_placed_where_it_was_captured() {
        // A headset's microphone delivers its first buffer 0.25 s after the sound was captured.
        let mut t = Timeline::new(0.0);
        let captured = 6.0;
        let silence = t.silence_before(CHUNK_FRAMES, captured + 0.25, true, captured);
        assert_eq!(silence, 6 * RATE as usize - CHUNK_FRAMES);
    }

    #[test]
    fn a_capture_time_after_arrival_is_not_believed() {
        let mut t = Timeline::new(0.0);
        assert_eq!(t.silence_before(CHUNK_FRAMES, 1.0, true, 5.0), RATE as usize - CHUNK_FRAMES);
    }
}
