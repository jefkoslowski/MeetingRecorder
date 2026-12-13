//! What the app writes next to the raw tracks of a recording in progress so that, after a crash,
//! the next launch can still turn them into a meeting.

use crate::format::{Format, RATE};
use crate::track::frame_count;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub const RECORD_FILE: &str = "session.json";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TrackKind {
    Mic,
    Computer,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct TrackInfo {
    pub kind: TrackKind,
    /// The raw file name inside the session folder.
    pub file: String,
    pub device_name: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SessionRecord {
    pub id: String,
    pub title: String,
    /// Unix seconds.
    pub started_at: i64,
    pub format: Format,
    pub language: String,
    pub tracks: Vec<TrackInfo>,
    /// The process that owns the session; a session whose process is gone is orphaned.
    pub pid: i32,
    /// What the user wants their own side called, remembered between meetings; the default when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub you_name: Option<String>,
}

pub fn directory(root: &Path, id: &str) -> PathBuf {
    root.join(id)
}

pub fn create(root: &Path, record: &SessionRecord) -> std::io::Result<PathBuf> {
    let dir = directory(root, &record.id);
    std::fs::create_dir_all(&dir)?;
    let tmp = dir.join(format!("{RECORD_FILE}.part"));
    std::fs::write(&tmp, serde_json::to_vec_pretty(record)?)?;
    std::fs::rename(tmp, dir.join(RECORD_FILE))?;
    Ok(dir)
}

pub fn remove(root: &Path, id: &str) {
    let _ = std::fs::remove_dir_all(directory(root, id));
}

/// Sessions left behind by a process that is no longer running, oldest first.
pub fn orphans(root: &Path, is_alive: impl Fn(i32) -> bool) -> Vec<SessionRecord> {
    let mut found: Vec<SessionRecord> = std::fs::read_dir(root)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| serde_json::from_slice::<SessionRecord>(&std::fs::read(e.path().join(RECORD_FILE)).ok()?).ok())
        .filter(|r| !is_alive(r.pid))
        .collect();
    found.sort_by_key(|r| r.started_at);
    found
}

pub fn process_alive(pid: i32) -> bool {
    // Signal 0 only checks that the process exists; EPERM means it exists but is not ours.
    unsafe { libc::kill(pid, 0) == 0 || *libc::__error() == libc::EPERM }
}

/// Seconds recorded: the longest track.
pub fn duration_secs(root: &Path, record: &SessionRecord) -> usize {
    let dir = directory(root, &record.id);
    record.tracks.iter().map(|t| frame_count(&dir.join(&t.file))).max().unwrap_or(0) / RATE as usize
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::testutil::Scratch;
    use crate::track::RawTrackWriter;

    /// A session with `seconds` of a tone per track; the computer track is one second shorter.
    pub fn make(root: &Path, format: Format, seconds: usize, mics: usize, pid: i32) -> (SessionRecord, PathBuf) {
        let mut tracks: Vec<TrackInfo> =
            (1..=mics).map(|n| TrackInfo { kind: TrackKind::Mic, file: format!("mic-{n}.raw"), device_name: format!("Mic {n}") }).collect();
        tracks.push(TrackInfo { kind: TrackKind::Computer, file: "computer.raw".into(), device_name: "Mac".into() });
        let rec = SessionRecord {
            id: format!("s{pid}-{mics}-{seconds}-{}", root.display().to_string().len()),
            title: "Weekly: sync".into(),
            started_at: 1_790_000_000,
            format,
            language: "pt".into(),
            tracks,
            pid,
            you_name: None,
        };
        let dir = create(root, &rec).unwrap();
        for (i, t) in rec.tracks.iter().enumerate() {
            let n = (if t.kind == TrackKind::Computer { seconds - 1 } else { seconds }) * RATE as usize;
            let samples: Vec<i16> = (0..n).map(|k| (3000.0 * (k as f64 * 0.057 * (i + 1) as f64).sin()) as i16).collect();
            RawTrackWriter::open(&dir.join(&t.file)).unwrap().append(&samples).unwrap();
        }
        (rec, dir)
    }

    #[test]
    fn a_crashed_session_is_offered_after_restart_but_a_live_one_is_not() {
        let s = Scratch::new();
        let (dead, _) = make(s.path(), Format::Mono, 2, 1, 111);
        make(s.path(), Format::Mono, 2, 1, 222);
        let found = orphans(s.path(), |pid| pid == 222);
        assert_eq!(found.iter().map(|r| r.id.clone()).collect::<Vec<_>>(), vec![dead.id.clone()]);
        assert_eq!(duration_secs(s.path(), &dead), 2);
    }

    #[test]
    fn removing_a_session_leaves_no_orphan() {
        let s = Scratch::new();
        let (rec, _) = make(s.path(), Format::Mono, 2, 1, 5);
        remove(s.path(), &rec.id);
        assert!(orphans(s.path(), |_| false).is_empty());
    }

    #[test]
    fn this_process_is_alive_and_an_unused_pid_is_not() {
        assert!(process_alive(std::process::id() as i32));
        assert!(!process_alive(i32::MAX - 1));
    }
}
