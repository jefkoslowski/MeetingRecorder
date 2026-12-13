//! A raw track on disk (Int16 little-endian mono at 48 kHz, appended as it arrives, so a crash
//! loses at most the last unwritten chunk) and `RecTrack`, one input's capture-side state.

use crate::format::CHUNK_FRAMES;
use crate::meter;
use crate::timeline::Timeline;
use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

pub struct RawTrackWriter {
    file: File,
    pub path: PathBuf,
}

impl RawTrackWriter {
    /// Opens `path` for appending, creating it.
    pub fn open(path: &Path) -> std::io::Result<Self> {
        Ok(RawTrackWriter { file: OpenOptions::new().create(true).append(true).open(path)?, path: path.to_owned() })
    }

    #[cfg(test)]
    fn from_file(file: File, path: &Path) -> Self {
        RawTrackWriter { file, path: path.to_owned() }
    }

    pub fn append(&mut self, samples: &[i16]) -> std::io::Result<()> {
        let bytes: Vec<u8> = samples.iter().flat_map(|s| s.to_le_bytes()).collect();
        self.file.write_all(&bytes)
    }

    pub fn append_silence(&mut self, frames: usize) -> std::io::Result<()> {
        let zeros = vec![0u8; CHUNK_FRAMES * 2];
        let mut left = frames * 2;
        while left > 0 {
            let n = left.min(zeros.len());
            self.file.write_all(&zeros[..n])?;
            left -= n;
        }
        Ok(())
    }

    pub fn sync(&self) {
        let _ = self.file.sync_data();
    }
}

pub fn frame_count(path: &Path) -> usize {
    std::fs::metadata(path).map(|m| m.len() as usize / 2).unwrap_or(0)
}

/// Reads a raw track in blocks of samples.
pub struct RawTrackReader(Option<File>);

impl RawTrackReader {
    pub fn open(path: &Path) -> Self {
        RawTrackReader(File::open(path).ok())
    }

    /// Up to `count` samples; fewer at the end, empty after it.
    pub fn read(&mut self, count: usize) -> Vec<i16> {
        let Some(f) = self.0.as_mut() else { return Vec::new() };
        let mut buf = vec![0u8; count * 2];
        let mut got = 0;
        while got < buf.len() {
            match f.read(&mut buf[got..]) {
                Ok(0) | Err(_) => break,
                Ok(n) => got += n,
            }
        }
        buf[..got / 2 * 2].chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]])).collect()
    }
}

/// One input's capture-side state. It always meters; it writes only between `begin` and `end`,
/// and not while paused, so pausing leaves nothing in the file.
pub struct RecTrack {
    created: f64,
    writer: Option<RawTrackWriter>,
    timeline: Option<Timeline>,
    paused: bool,
    first_chunk: bool,
    peak: f32,
    heard_sound: bool,
}

impl RecTrack {
    pub fn new(now: f64) -> Self {
        RecTrack { created: now, writer: None, timeline: None, paused: false, first_chunk: true, peak: 0.0, heard_sound: false }
    }

    /// `captured_at` is when the chunk's last sample was captured, on the same clock as `now`.
    pub fn receive(&mut self, samples: &[i16], now: f64, captured_at: f64) {
        if samples.is_empty() {
            return;
        }
        let top = meter::peak_of(samples);
        self.peak = self.peak.max(top);
        if top > 0.0 {
            self.heard_sound = true;
        }
        if self.paused {
            return;
        }
        let (Some(w), Some(t)) = (self.writer.as_mut(), self.timeline.as_mut()) else { return };
        let silence = t.silence_before(samples.len(), now, self.first_chunk, captured_at);
        self.first_chunk = false;
        // A failed write loses audio, not the recording; the file's real length is what the
        // timeline counts, so the track catches up with silence instead of drifting short.
        if w.append_silence(silence).and_then(|()| w.append(samples)).is_ok() {
            t.wrote(silence + samples.len());
        } else {
            t.lost(frame_count(&w.path));
        }
    }

    /// A device that is gone writes silence to keep this track in step with the others. Not while a
    /// first chunk is pending after `begin` or `rearm`: that chunk is placed by its capture time, which
    /// idle silence written up to now would overtake. End padding evens the lengths if it never comes.
    pub fn tick(&mut self, now: f64) {
        if self.paused || self.first_chunk {
            return;
        }
        let (Some(w), Some(t)) = (self.writer.as_mut(), self.timeline.as_mut()) else { return };
        let silence = t.silence_when_idle(now);
        if silence > 0 {
            if w.append_silence(silence).is_ok() {
                t.wrote(silence);
            } else {
                t.lost(frame_count(&w.path));
            }
        }
    }

    pub fn begin(&mut self, path: &Path, now: f64) -> std::io::Result<()> {
        self.writer = Some(RawTrackWriter::open(path)?);
        self.timeline = Some(Timeline::new(now));
        self.first_chunk = true;
        self.paused = false;
        Ok(())
    }

    /// The capture behind this track was rebuilt: the next chunk catches the track up with the clock,
    /// as a device's first chunk does. A rebuild shorter than the stall time would otherwise leave the
    /// time it took missing from the file for the rest of the recording.
    pub fn rearm(&mut self) {
        self.first_chunk = true;
    }

    pub fn set_paused(&mut self, paused: bool, now: f64) {
        self.paused = paused;
        if let Some(t) = self.timeline.as_mut() {
            t.set_paused(paused, now);
        }
        if !paused {
            self.peak = 0.0;
        }
    }

    pub fn end(&mut self) {
        if let Some(w) = self.writer.take() {
            w.sync();
        }
        self.timeline = None;
    }

    /// The loudest peak since the last read.
    pub fn take_peak(&mut self) -> f32 {
        std::mem::take(&mut self.peak)
    }

    /// True when this input has produced only digital silence for `seconds` since it was created,
    /// which is what a denied system-audio permission looks like (macOS has no API to ask).
    pub fn silent_for(&self, seconds: f64, now: f64) -> bool {
        !self.heard_sound && now - self.created >= seconds
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::RATE;
    use crate::testutil::Scratch;

    #[test]
    fn writer_appends_across_reopen() {
        let s = Scratch::new();
        let p = s.path().join("t.raw");
        RawTrackWriter::open(&p).unwrap().append(&[1, 2, 3]).unwrap();
        RawTrackWriter::open(&p).unwrap().append_silence(2).unwrap();
        assert_eq!(RawTrackReader::open(&p).read(10), vec![1, 2, 3, 0, 0]);
        assert_eq!(frame_count(&p), 5);
    }

    #[test]
    fn a_failed_write_is_not_counted_and_the_track_is_caught_up_later() {
        let s = Scratch::new();
        let p = s.path().join("t.raw");
        std::fs::write(&p, []).unwrap();
        let mut t = RecTrack::new(0.0);
        t.begin(&p, 0.0).unwrap();
        t.receive(&vec![1000; CHUNK_FRAMES], 0.02, 0.02);
        // The file can no longer be written (a full disk behaves the same way): a read-only handle.
        t.writer = Some(RawTrackWriter::from_file(File::open(&p).unwrap(), &p));
        t.receive(&vec![1000; CHUNK_FRAMES], 0.04, 0.04);
        assert_eq!(frame_count(&p), CHUNK_FRAMES);
        assert_eq!(t.timeline.as_ref().unwrap().frames, CHUNK_FRAMES);
        // Writing works again: the lost second chunk is made up with silence, so the track keeps the clock.
        t.writer = Some(RawTrackWriter::open(&p).unwrap());
        t.receive(&vec![1000; CHUNK_FRAMES], 0.06, 0.06);
        assert_eq!(frame_count(&p), 3 * CHUNK_FRAMES);
    }

    #[test]
    fn a_rebuilt_capture_makes_up_a_gap_shorter_than_the_stall() {
        let s = Scratch::new();
        let p = s.path().join("t.raw");
        let mut t = RecTrack::new(0.0);
        t.begin(&p, 0.0).unwrap();
        t.receive(&vec![1000; CHUNK_FRAMES], 0.02, 0.02);
        // The tap is rebuilt: nothing arrives for 0.18 s, under the stall time.
        t.rearm();
        t.receive(&vec![1000; CHUNK_FRAMES], 0.2, 0.2);
        t.end();
        assert_eq!(frame_count(&p), (0.2 * f64::from(RATE)) as usize);
    }

    #[test]
    fn a_paused_track_writes_nothing_but_still_meters() {
        let s = Scratch::new();
        let p = s.path().join("t.raw");
        let mut t = RecTrack::new(0.0);
        t.begin(&p, 0.0).unwrap();
        t.receive(&vec![1000; CHUNK_FRAMES], 0.02, 0.02);
        t.set_paused(true, 0.02);
        t.receive(&vec![1000; CHUNK_FRAMES], 5.0, 5.0);
        t.tick(6.0);
        assert!(t.take_peak() > 0.0);
        t.set_paused(false, 7.0);
        t.receive(&vec![1000; CHUNK_FRAMES], 7.02, 7.02);
        t.end();
        assert_eq!(frame_count(&p), 2 * CHUNK_FRAMES);
    }

    #[test]
    fn a_dropped_device_is_filled_so_the_track_follows_the_clock() {
        let s = Scratch::new();
        let p = s.path().join("t.raw");
        let mut t = RecTrack::new(0.0);
        t.begin(&p, 0.0).unwrap();
        t.receive(&vec![1000; CHUNK_FRAMES], 0.02, 0.02);
        t.tick(3.0);
        t.end();
        assert_eq!(frame_count(&p), 3 * RATE as usize);
    }

    #[test]
    fn idle_fill_does_not_overtake_a_late_first_chunk() {
        let s = Scratch::new();
        let p = s.path().join("t.raw");
        let mut t = RecTrack::new(0.0);
        t.begin(&p, 0.0).unwrap();
        t.receive(&vec![1000; CHUNK_FRAMES], 0.02, 0.02);
        // The capture is rebuilt; ticks pass while it restarts, then its first buffer, captured by
        // 6.0 s, arrives at 6.25 s.
        t.rearm();
        t.tick(6.2);
        t.receive(&vec![1000; CHUNK_FRAMES], 6.25, 6.0);
        t.end();
        assert_eq!(frame_count(&p), 6 * RATE as usize);
    }

    #[test]
    fn digital_silence_is_reported_only_after_the_wait() {
        let mut t = RecTrack::new(0.0);
        t.receive(&vec![0; 100], 1.0, 1.0);
        assert!(!t.silent_for(8.0, 5.0));
        assert!(t.silent_for(8.0, 9.0));
        t.receive(&[5], 9.5, 9.5);
        assert!(!t.silent_for(8.0, 20.0));
    }

    #[test]
    fn a_chunk_that_arrives_late_keeps_its_capture_time() {
        let s = Scratch::new();
        let p = s.path().join("t.raw");
        let mut t = RecTrack::new(0.0);
        t.begin(&p, 0.0).unwrap();
        // The first chunk was captured at 1.0 s and reached us at 1.25 s.
        t.receive(&vec![1000; CHUNK_FRAMES], 1.25, 1.0);
        t.end();
        assert_eq!(frame_count(&p), RATE as usize);
    }
}
