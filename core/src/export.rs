//! The export plan: everything between the raw tracks and the encoder. It pads the tracks to one
//! length, mixes several microphones by gain sharing, levels each side to the same speech loudness,
//! writes the levelled 16-bit stems, creates the meeting folder and its manifest, and returns the
//! encoding jobs. The Swift app encodes the jobs (AAC and FLAC need Apple's encoders) and deletes
//! the work folder.

use crate::format::{Format, CHUNK_FRAMES, RATE};
use crate::gain_share::GainSharer;
use crate::manifest::{self, Manifest};
use crate::naming;
use crate::session::{SessionRecord, TrackKind};
use crate::speech_level::{self, Analyzer};
use crate::track::{frame_count, RawTrackReader, RawTrackWriter};
use serde::Serialize;
use std::path::{Path, PathBuf};

pub const TRACKS_FOLDER: &str = ".tracks";
pub const WORK_FOLDER: &str = "export";

#[derive(Debug)]
pub enum ExportError {
    NothingRecorded,
    Io(std::io::Error),
}

impl From<std::io::Error> for ExportError {
    fn from(e: std::io::Error) -> Self {
        ExportError::Io(e)
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Codec {
    Aac,
    Flac,
}

/// One file for the encoder: Int16 little-endian interleaved 48 kHz `input` to `output`.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Job {
    pub input: PathBuf,
    pub output: PathBuf,
    pub channels: u32,
    pub codec: Codec,
    pub bitrate: u32,
}

#[derive(Debug, Serialize)]
pub struct Plan {
    pub folder: PathBuf,
    pub work_dir: PathBuf,
    pub jobs: Vec<Job>,
}

fn unique_folder(root: &Path, record: &SessionRecord, utc_offset_secs: i64) -> PathBuf {
    let base = naming::folder_name(record.started_at, utc_offset_secs, &record.title);
    let mut url = root.join(&base);
    let mut n = 2;
    while url.exists() {
        url = root.join(format!("{base} {n}"));
        n += 1;
    }
    url
}

fn pad_to(path: &Path, frames: usize) -> std::io::Result<()> {
    let have = frame_count(path);
    if have < frames {
        RawTrackWriter::open(path)?.append_silence(frames - have)?;
    }
    Ok(())
}

fn gain_of(path: &Path) -> f64 {
    let mut r = RawTrackReader::open(path);
    let mut a = Analyzer::default();
    loop {
        let block = r.read(RATE as usize);
        if block.is_empty() {
            return a.gain_db();
        }
        a.add(&block);
    }
}

fn mix_mics(paths: &[PathBuf], out: &Path, length: usize) -> std::io::Result<()> {
    let mut readers: Vec<_> = paths.iter().map(|p| RawTrackReader::open(p)).collect();
    let mut writer = RawTrackWriter::open(out)?;
    let mut sharer = GainSharer::new(paths.len());
    let mut left = length;
    while left > 0 {
        let n = left.min(CHUNK_FRAMES);
        let blocks: Vec<Vec<i16>> = readers.iter_mut().map(|r| r.read(n)).collect();
        writer.append(&sharer.mix(&blocks))?;
        left -= n;
    }
    Ok(())
}

/// One side of the meeting as it is read back: levelled samples, or silence when it has no track.
struct Side {
    reader: Option<RawTrackReader>,
    gain_db: f64,
}

impl Side {
    fn new(path: Option<&Path>) -> Side {
        Side { gain_db: path.map(gain_of).unwrap_or(0.0), reader: path.map(RawTrackReader::open) }
    }
    fn block(&mut self, n: usize) -> Vec<f32> {
        let raw = self.reader.as_mut().map(|r| r.read(n)).unwrap_or_default();
        let mut v = speech_level::apply(self.gain_db, &raw);
        v.resize(n, 0.0);
        v
    }
}

/// Writes a levelled stem of `channels` from `sources`; with `sum` the sources are mixed into one
/// channel (the original's `amix` with normalize off), otherwise each source is a channel.
fn write_stem(sources: [Option<&Path>; 2], out: &Path, length: usize, channels: usize, sum: bool) -> std::io::Result<()> {
    let mut sides = [Side::new(sources[0]), Side::new(sources[1])];
    let mut writer = RawTrackWriter::open(out)?;
    let mut left = length;
    while left > 0 {
        let n = left.min(RATE as usize);
        let a = sides[0].block(n);
        let b = sides[1].block(n);
        let mut mixed = Vec::with_capacity(n * channels);
        for i in 0..n {
            if sum {
                mixed.push(speech_level::to_i16(speech_level::limit(a[i] + b[i])));
            } else if channels == 2 {
                mixed.push(speech_level::to_i16(a[i]));
                mixed.push(speech_level::to_i16(b[i]));
            } else {
                mixed.push(speech_level::to_i16(a[i]));
            }
        }
        writer.append(&mixed)?;
        left -= n;
    }
    Ok(())
}

pub fn prepare(record: &SessionRecord, session_dir: &Path, meetings_root: &Path, utc_offset_secs: i64) -> Result<Plan, ExportError> {
    let track = |t: &crate::session::TrackInfo| session_dir.join(&t.file);
    let length = record.tracks.iter().map(|t| frame_count(&track(t))).max().unwrap_or(0);
    if length == 0 {
        return Err(ExportError::NothingRecorded);
    }
    // Both sides end together, and the FLAC copies of every track have the same length.
    for t in &record.tracks {
        pad_to(&track(t), length)?;
    }
    let folder = unique_folder(meetings_root, record, utc_offset_secs);
    std::fs::create_dir_all(folder.join(TRACKS_FOLDER))?;
    let work = session_dir.join(WORK_FOLDER);
    let _ = std::fs::remove_dir_all(&work);
    std::fs::create_dir_all(&work)?;

    let mics: Vec<PathBuf> = record.tracks.iter().filter(|t| t.kind == TrackKind::Mic).map(track).collect();
    let computer: Option<PathBuf> = record.tracks.iter().find(|t| t.kind == TrackKind::Computer).map(track);
    // Several microphones become one track by gain sharing; each is kept on its own.
    let mic_side: Option<PathBuf> = if mics.len() > 1 {
        let mixed = work.join("mic-mix.raw");
        mix_mics(&mics, &mixed, length)?;
        Some(mixed)
    } else {
        mics.first().cloned()
    };
    let (mic_side, computer) = (mic_side.as_deref(), computer.as_deref());

    let mut jobs = Vec::new();
    let aac = |input: PathBuf, name: &str, channels: u32, bitrate: u32| Job { input, output: folder.join(name), channels, codec: Codec::Aac, bitrate };
    match record.format {
        Format::Separate => {
            let (m, c) = (work.join("mic.stem"), work.join("computer.stem"));
            write_stem([mic_side, None], &m, length, 1, false)?;
            write_stem([computer, None], &c, length, 1, false)?;
            jobs.push(aac(m, "mic.m4a", 1, 64_000));
            jobs.push(aac(c, "computer.m4a", 1, 96_000));
            if mics.len() > 1 {
                for (n, p) in mics.iter().enumerate() {
                    jobs.push(Job { input: p.clone(), output: folder.join(format!("mic-{}.flac", n + 1)), channels: 1, codec: Codec::Flac, bitrate: 0 });
                }
            }
        }
        Format::Stereo => {
            let a = work.join("audio.stem");
            write_stem([mic_side, computer], &a, length, 2, false)?;
            jobs.push(aac(a, "audio.m4a", 2, 96_000));
        }
        Format::Mono => {
            let a = work.join("audio.stem");
            write_stem([mic_side, computer], &a, length, 1, true)?;
            jobs.push(aac(a, "audio.m4a", 1, 64_000));
        }
    }
    for (n, p) in mics.iter().enumerate() {
        jobs.push(Job { input: p.clone(), output: folder.join(TRACKS_FOLDER).join(format!("mic-{}.flac", n + 1)), channels: 1, codec: Codec::Flac, bitrate: 0 });
    }
    if let Some(c) = computer {
        jobs.push(Job { input: c.to_owned(), output: folder.join(TRACKS_FOLDER).join("computer.flac"), channels: 1, codec: Codec::Flac, bitrate: 0 });
    }

    let mut m = Manifest::new(&record.title, record.started_at);
    m.duration_secs = (length / RATE as usize) as i64;
    m.format = record.format;
    m.language = record.language.clone();
    manifest::write(&folder, &m)?;
    Ok(Plan { folder, work_dir: work, jobs })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::tests::make;
    use crate::testutil::Scratch;

    fn stem(path: &Path) -> Vec<i16> {
        RawTrackReader::open(path).read(frame_count(path))
    }

    fn rms(v: &[i16]) -> f64 {
        (v.iter().map(|s| (f64::from(*s) / 32768.0).powi(2)).sum::<f64>() / v.len() as f64).sqrt()
    }

    fn outputs(plan: &Plan) -> Vec<String> {
        let mut v: Vec<String> = plan.jobs.iter().map(|j| j.output.strip_prefix(&plan.folder).unwrap().to_string_lossy().into_owned()).collect();
        v.sort();
        v
    }

    #[test]
    fn mono_meeting_plans_one_aac_and_hidden_flac_copies_with_a_manifest() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 3, 1, 1);
        let plan = prepare(&rec, &dir, &s.dir("m"), -3 * 3600).unwrap();
        assert_eq!(plan.folder.file_name().unwrap().to_str().unwrap(), "202609211113 Weekly- sync");
        assert_eq!(outputs(&plan), vec![".tracks/computer.flac", ".tracks/mic-1.flac", "audio.m4a"]);
        // The encoder writes into this hidden folder, so it must exist when the plan is returned.
        assert!(plan.folder.join(TRACKS_FOLDER).is_dir());
        let m = Manifest::from_json(&serde_json::from_slice(&std::fs::read(plan.folder.join("Weekly- sync.meeting-recorder")).unwrap()).unwrap()).unwrap();
        assert_eq!((m.duration_secs, m.format, m.language.as_str()), (3, Format::Mono, "pt"));
        // The shorter computer track was padded, so every FLAC source has the same length.
        for j in plan.jobs.iter().filter(|j| j.codec == Codec::Flac) {
            assert_eq!(frame_count(&j.input), 3 * RATE as usize);
        }
        assert_eq!(stem(&plan.jobs[0].input).len(), 3 * RATE as usize);
    }

    #[test]
    fn stereo_puts_mic_left_and_computer_right_in_one_stem() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Stereo, 2, 1, 1);
        let plan = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        let job = &plan.jobs[0];
        assert_eq!((job.channels, job.output.file_name().unwrap().to_str().unwrap()), (2, "audio.m4a"));
        let v = stem(&job.input);
        assert_eq!(v.len(), 2 * 2 * RATE as usize);
        // The computer track (second source) has its last second padded: the right channel ends in silence.
        assert!(v[v.len() - 2000..].iter().skip(1).step_by(2).all(|s| *s == 0));
        assert!(v[v.len() - 2000..].iter().step_by(2).any(|s| *s != 0));
    }

    #[test]
    fn separate_with_two_mics_keeps_each_mic_as_flac() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Separate, 2, 2, 1);
        let plan = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        assert_eq!(
            outputs(&plan),
            vec![".tracks/computer.flac", ".tracks/mic-1.flac", ".tracks/mic-2.flac", "computer.m4a", "mic-1.flac", "mic-2.flac", "mic.m4a"]
        );
    }

    #[test]
    fn both_sides_are_levelled_to_the_same_speech_loudness() {
        let s = Scratch::new();
        let root = s.dir("s");
        let (rec, dir) = make(&root, Format::Separate, 3, 1, 1);
        // A quiet mic and a loud computer track, the same speech-like tone at different levels.
        let tone = |amp: f64| -> Vec<i16> { (0..3 * RATE as usize).map(|k| (amp * (k as f64 * 0.05).sin()) as i16).collect() };
        std::fs::write(dir.join("mic-1.raw"), tone(1500.0).iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<u8>>()).unwrap();
        std::fs::write(dir.join("computer.raw"), tone(12000.0).iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<u8>>()).unwrap();
        let plan = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        let mic = rms(&stem(&plan.jobs[0].input));
        let comp = rms(&stem(&plan.jobs[1].input));
        assert!((mic / comp - 1.0).abs() < 0.1, "mic {mic} computer {comp}");
    }

    #[test]
    fn a_recording_with_no_audio_is_refused() {
        let s = Scratch::new();
        let rec = SessionRecord {
            id: "e".into(),
            title: "x".into(),
            started_at: 0,
            format: Format::Mono,
            language: "auto".into(),
            tracks: vec![crate::session::TrackInfo { kind: TrackKind::Mic, file: "mic-1.raw".into(), device_name: "m".into() }],
            pid: 1,
        };
        let dir = crate::session::create(&s.dir("s"), &rec).unwrap();
        assert!(matches!(prepare(&rec, &dir, &s.dir("m"), 0), Err(ExportError::NothingRecorded)));
    }

    #[test]
    fn two_meetings_in_the_same_minute_do_not_collide() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 1, 1, 1);
        let m = s.dir("m");
        let a = prepare(&rec, &dir, &m, 0).unwrap();
        let b = prepare(&rec, &dir, &m, 0).unwrap();
        assert_ne!(a.folder, b.folder);
    }
}
