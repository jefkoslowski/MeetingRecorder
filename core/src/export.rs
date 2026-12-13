//! The export plan: everything between the raw tracks and the encoder. It pads the tracks to one
//! length, mixes several microphones by gain sharing, levels each side to the same speech loudness,
//! writes the levelled 16-bit stems, builds the meeting folder and its manifest under a hidden
//! staging name, and returns the encoding jobs. The Swift app encodes the jobs (AAC and FLAC need
//! Apple's encoders), then calls `finish`, which renames the staging folder to the meeting's name,
//! so a save that is interrupted leaves no half-written meeting, only the session to be saved again.

use crate::format::{Format, CHUNK_FRAMES, RATE};
use crate::gain_share::GainSharer;
use crate::manifest::{self, Manifest};
use crate::naming;
use crate::notes;
use crate::session::{SessionRecord, TrackKind};
use crate::speech_level::{self, Analyzer};
use crate::track::{frame_count, RawTrackReader, RawTrackWriter};
use crate::webcam;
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
    /// The meeting folder's final name; it does not exist until `finish`.
    pub folder: PathBuf,
    /// Where the jobs write: a hidden sibling of `folder`.
    pub staging: PathBuf,
    pub work_dir: PathBuf,
    pub jobs: Vec<Job>,
    /// How the swift side makes `webcam.mp4` in the staging folder, when a camera was recorded.
    pub webcam: Option<webcam::Plan>,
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
    let plan = plan(record, session_dir, meetings_root, utc_offset_secs);
    if plan.is_err() {
        discard_staging(meetings_root, &record.id);
    }
    plan
}

fn staging_path(meetings_root: &Path, id: &str) -> PathBuf {
    meetings_root.join(format!(".{id}.part"))
}

/// Removes what an interrupted or failed save left under its hidden name.
pub fn discard_staging(meetings_root: &Path, id: &str) {
    let _ = std::fs::remove_dir_all(staging_path(meetings_root, id));
}

fn plan(record: &SessionRecord, session_dir: &Path, meetings_root: &Path, utc_offset_secs: i64) -> Result<Plan, ExportError> {
    let track = |t: &crate::session::TrackInfo| session_dir.join(&t.file);
    let length = record.tracks.iter().map(|t| frame_count(&track(t))).max().unwrap_or(0);
    if length == 0 {
        return Err(ExportError::NothingRecorded);
    }
    // Both sides end together, and the FLAC copies of every track have the same length.
    for t in &record.tracks {
        pad_to(&track(t), length)?;
    }
    let wanted = unique_folder(meetings_root, record, utc_offset_secs);
    let staging = staging_path(meetings_root, &record.id);
    discard_staging(meetings_root, &record.id);
    std::fs::create_dir_all(staging.join(TRACKS_FOLDER))?;
    let work = session_dir.join(WORK_FOLDER);
    let _ = std::fs::remove_dir_all(&work);
    std::fs::create_dir_all(&work)?;

    let mics: Vec<&crate::session::TrackInfo> = record.tracks.iter().filter(|t| t.kind == TrackKind::Mic).collect();
    let mic_paths: Vec<PathBuf> = mics.iter().map(|t| track(t)).collect();
    let computer: Option<PathBuf> = record.tracks.iter().find(|t| t.kind == TrackKind::Computer).map(track);
    // Several microphones become one track by gain sharing; each is kept on its own.
    let mic_side: Option<PathBuf> = if mic_paths.len() > 1 {
        let mixed = work.join("mic-mix.raw");
        mix_mics(&mic_paths, &mixed, length)?;
        Some(mixed)
    } else {
        mic_paths.first().cloned()
    };
    let (mic_side, computer) = (mic_side.as_deref(), computer.as_deref());

    // Each side levelled on its own, mono: the visible Separate files and the hidden `.tracks` copies come from these.
    let (mic_stem, computer_stem) = (work.join("mic.stem"), work.join("computer.stem"));
    write_stem([mic_side, None], &mic_stem, length, 1, false)?;
    write_stem([computer, None], &computer_stem, length, 1, false)?;

    let mut jobs = Vec::new();
    let out = |name: &str| staging.join(name);
    let aac = |input: &Path, output: PathBuf, channels: u32, bitrate: u32| Job { input: input.to_owned(), output, channels, codec: Codec::Aac, bitrate };
    match record.format {
        Format::Separate => {
            jobs.push(aac(&mic_stem, out("mic.m4a"), 1, 64_000));
            jobs.push(aac(&computer_stem, out("computer.m4a"), 1, 96_000));
            if mics.len() > 1 {
                std::fs::create_dir_all(staging.join("mics"))?;
                for (n, (info, p)) in mics.iter().zip(&mic_paths).enumerate() {
                    let name = format!("{} {}.flac", n + 1, naming::safe_name(&info.device_name));
                    jobs.push(Job { input: p.clone(), output: staging.join("mics").join(name), channels: 1, codec: Codec::Flac, bitrate: 0 });
                }
            }
        }
        Format::Stereo => {
            let a = work.join("audio.stem");
            write_stem([mic_side, computer], &a, length, 2, false)?;
            jobs.push(aac(&a, out("audio.m4a"), 2, 96_000));
        }
        Format::Mono => {
            let a = work.join("audio.stem");
            write_stem([mic_side, computer], &a, length, 1, true)?;
            jobs.push(aac(&a, out("audio.m4a"), 1, 64_000));
        }
    }
    if mic_side.is_some() {
        jobs.push(aac(&mic_stem, staging.join(TRACKS_FOLDER).join("mic.m4a"), 1, 64_000));
    }
    if computer.is_some() {
        jobs.push(aac(&computer_stem, staging.join(TRACKS_FOLDER).join("computer.m4a"), 1, 64_000));
    }

    let mut m = Manifest::new(&record.title, record.started_at);
    m.duration_secs = (length / RATE as usize) as i64;
    m.format = record.format;
    m.language = record.language.clone();
    if let Some(you) = record.you_name.as_deref().map(str::trim).filter(|n| !n.is_empty()) {
        m.speakers[0] = you.to_owned();
    }
    manifest::write(&staging, &m)?;
    // The notes that were open as the recording stopped, kept with the meeting.
    let notes = session_dir.join(notes::NOTES_FILE);
    if notes.is_file() {
        std::fs::copy(&notes, staging.join(notes::NOTES_FILE))?;
    }
    let webcam = webcam::plan(session_dir, &staging, length as f64 / RATE as f64);
    Ok(Plan { folder: wanted, staging, work_dir: work, jobs, webcam })
}

/// Renames the encoded staging folder to the meeting's name (another number is added when that
/// name was taken meanwhile) and returns the final path.
pub fn finish(staging: &Path, wanted: &Path) -> std::io::Result<PathBuf> {
    let parent = wanted.parent().unwrap_or(Path::new("."));
    let base = wanted.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let mut target = wanted.to_owned();
    let mut n = 2;
    while target.exists() {
        target = parent.join(format!("{base} {n}"));
        n += 1;
    }
    std::fs::rename(staging, &target)?;
    Ok(target)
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
        let mut v: Vec<String> = plan.jobs.iter().map(|j| j.output.strip_prefix(&plan.staging).unwrap().to_string_lossy().into_owned()).collect();
        v.sort();
        v
    }

    #[test]
    fn mono_meeting_plans_one_aac_and_hidden_aac_copies_with_a_manifest() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 3, 1, 1);
        let plan = prepare(&rec, &dir, &s.dir("m"), -3 * 3600).unwrap();
        assert_eq!(plan.folder.file_name().unwrap().to_str().unwrap(), "202609211113 Weekly- sync");
        assert_eq!(outputs(&plan), vec![".tracks/computer.m4a", ".tracks/mic.m4a", "audio.m4a"]);
        // The encoder writes into the hidden staging folder, which must exist when the plan is returned.
        assert!(plan.staging.join(TRACKS_FOLDER).is_dir() && !plan.folder.exists());
        let m = Manifest::from_json(&serde_json::from_slice(&std::fs::read(plan.staging.join("Weekly- sync.meeting-recorder")).unwrap()).unwrap()).unwrap();
        assert_eq!((m.duration_secs, m.format, m.language.as_str()), (3, Format::Mono, "pt"));
        // The shorter computer track was padded, so both hidden copies and the mix have the same length.
        for j in &plan.jobs {
            assert_eq!(frame_count(&j.input), 3 * RATE as usize, "{:?}", j.output);
        }
    }

    #[test]
    fn finishing_renames_the_staging_folder_and_never_overwrites() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 1, 1, 1);
        let m = s.dir("m");
        let a = prepare(&rec, &dir, &m, 0).unwrap();
        // A folder with the wanted name appears while the audio is still being encoded.
        std::fs::create_dir(&a.folder).unwrap();
        let first = finish(&a.staging, &a.folder).unwrap();
        assert_ne!(first, a.folder);
        let b = prepare(&rec, &dir, &m, 0).unwrap();
        let second = finish(&b.staging, &b.folder).unwrap();
        assert_ne!(first, second);
        assert!(first.join(".tracks").is_dir() && second.join(".tracks").is_dir());
        assert!(!a.staging.exists() && !b.staging.exists());
    }

    #[test]
    fn an_interrupted_save_leaves_only_a_hidden_staging_folder() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 1, 1, 1);
        let m = s.dir("m");
        let plan = prepare(&rec, &dir, &m, 0).unwrap();
        let visible: Vec<_> = std::fs::read_dir(&m).unwrap().flatten().filter(|e| !e.file_name().to_string_lossy().starts_with('.')).collect();
        assert!(visible.is_empty(), "{visible:?}");
        // What a Separate attempt had already written must not end up in the re-offered save.
        std::fs::create_dir_all(plan.staging.join("mics")).unwrap();
        std::fs::write(plan.staging.join("mics/1 Mic.flac"), b"stale").unwrap();
        let again = prepare(&rec, &dir, &m, 0).unwrap();
        assert_eq!(again.staging, plan.staging);
        assert!(!again.staging.join("mics").exists());
    }

    #[test]
    fn discarding_a_session_removes_its_staging_folder() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 1, 1, 1);
        let m = s.dir("m");
        let plan = prepare(&rec, &dir, &m, 0).unwrap();
        discard_staging(&m, &rec.id);
        assert!(!plan.staging.exists());
    }

    #[test]
    fn a_failed_prepare_leaves_no_staging_folder() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 1, 1, 1);
        let m = s.dir("m");
        // A file where the work folder must go fails the plan after the staging folder was created.
        std::fs::write(dir.join(WORK_FOLDER), b"").unwrap();
        assert!(prepare(&rec, &dir, &m, 0).is_err());
        assert!(!m.join(format!(".{}.part", rec.id)).exists());
    }

    #[test]
    fn stereo_puts_mic_left_and_computer_right_in_one_stem() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Stereo, 2, 1, 1);
        let plan = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        let job = plan.jobs.iter().find(|j| j.output.ends_with("audio.m4a")).unwrap();
        assert_eq!(job.channels, 2);
        let v = stem(&job.input);
        assert_eq!(v.len(), 2 * 2 * RATE as usize);
        // The computer track (second source) has its last second padded: the right channel ends in silence.
        assert!(v[v.len() - 2000..].iter().skip(1).step_by(2).all(|s| *s == 0));
        assert!(v[v.len() - 2000..].iter().step_by(2).any(|s| *s != 0));
    }

    #[test]
    fn separate_with_two_mics_keeps_each_mic_as_flac_under_mics_named_after_the_device() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Separate, 2, 2, 1);
        let plan = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        assert_eq!(
            outputs(&plan),
            vec![".tracks/computer.m4a", ".tracks/mic.m4a", "computer.m4a", "mic.m4a", "mics/1 Mic 1.flac", "mics/2 Mic 2.flac"]
        );
        assert!(plan.staging.join("mics").is_dir());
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
        let level = |name: &str| rms(&stem(&plan.jobs.iter().find(|j| j.output.ends_with(name)).unwrap().input));
        let (mic, comp) = (level("mic.m4a"), level("computer.m4a"));
        assert!((mic / comp - 1.0).abs() < 0.1, "mic {mic} computer {comp}");
    }

    #[test]
    fn the_remembered_name_becomes_the_first_speaker_of_a_new_meeting() {
        let s = Scratch::new();
        let (mut rec, dir) = make(&s.dir("s"), Format::Separate, 2, 1, 7);
        rec.you_name = Some(" Jef ".into());
        let plan = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        let (_, m) = crate::manifest::open(&plan.staging, 0).unwrap();
        assert_eq!(m.speakers, ["Jef", "Remote"]);
    }

    #[test]
    fn notes_open_at_the_stop_are_kept_in_the_meeting_and_a_recording_without_them_has_none() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 2, 1, 8);
        let plain = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        assert!(!plain.staging.join("notes.md").exists() && plain.webcam.is_none());
        std::fs::write(dir.join("notes.md"), "Primeiro.\n\nSegundo.").unwrap();
        let plan = prepare(&rec, &dir, &s.dir("m2"), 0).unwrap();
        assert_eq!(std::fs::read_to_string(plan.staging.join("notes.md")).unwrap(), "Primeiro.\n\nSegundo.");
    }

    #[test]
    fn a_recorded_camera_is_planned_into_the_staging_folder_as_long_as_the_audio() {
        let s = Scratch::new();
        let (rec, dir) = make(&s.dir("s"), Format::Mono, 3, 1, 9);
        std::fs::write(dir.join("webcam-000.mp4"), b"x").unwrap();
        webcam::add_part(&dir, webcam::Part { file: "webcam-000.mp4".into(), start: 1.0, end: 2.0 }).unwrap();
        let plan = prepare(&rec, &dir, &s.dir("m"), 0).unwrap();
        let camera = plan.webcam.unwrap();
        assert_eq!((camera.total, camera.joined_up), (3.0, false));
        assert_eq!(camera.out, plan.staging.join("webcam.mp4"));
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
            you_name: None,
        };
        let dir = crate::session::create(&s.dir("s"), &rec).unwrap();
        assert!(matches!(prepare(&rec, &dir, &s.dir("m"), 0), Err(ExportError::NothingRecorded)));
    }
}
