//! The `.meeting-recorder` file: version 1 of the original recorder's manifest, written with the
//! same serde_json pretty printer (keys sorted, two-space indent), so either app reads and diffs
//! the other's files.

use crate::format::Format;
use crate::naming;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

pub const EXTENSION: &str = "meeting-recorder";
pub const APP_NAME: &str = "meeting-recorder";
pub const DEFAULT_YOU: &str = "You";
pub const DEFAULT_REMOTE: &str = "Remote";

#[derive(Clone, Debug, PartialEq)]
pub struct Chapter {
    pub start_ms: i64,
    pub title: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Manifest {
    pub title: String,
    pub started_at: i64,
    pub duration_secs: i64,
    pub format: Format,
    /// A language code, or "auto".
    pub language: String,
    pub speakers: Vec<String>,
    pub labels: Vec<String>,
    pub imported: Option<String>,
    pub speaker_count: Option<usize>,
    pub model: Option<String>,
    pub chapters: Vec<Chapter>,
    pub chapters_by: Option<String>,
}

impl Manifest {
    pub fn new(title: &str, started_at: i64) -> Manifest {
        Manifest {
            title: title.to_owned(),
            started_at,
            duration_secs: 0,
            format: Format::Mono,
            language: "auto".to_owned(),
            speakers: vec![DEFAULT_YOU.to_owned(), DEFAULT_REMOTE.to_owned()],
            labels: Vec::new(),
            imported: None,
            speaker_count: None,
            model: None,
            chapters: Vec::new(),
            chapters_by: None,
        }
    }

    pub fn to_json(&self) -> Value {
        json!({
            "app": APP_NAME,
            "version": 1,
            "title": self.title,
            "started_at": self.started_at,
            "duration_secs": self.duration_secs,
            "format": self.format.key(),
            "language": self.language,
            "speakers": self.speakers,
            "labels": self.labels,
            "imported": self.imported,
            "speaker_count": self.speaker_count,
            "model": self.model,
            "chapters": self.chapters.iter()
                .map(|c| json!({ "start_ms": c.start_ms, "title": c.title }))
                .collect::<Vec<_>>(),
            "chapters_by": self.chapters_by,
        })
    }

    pub fn to_text(&self) -> String {
        serde_json::to_string_pretty(&self.to_json()).unwrap_or_default() + "\n"
    }

    pub fn from_json(value: &Value) -> Option<Manifest> {
        let name = |v: &Value, fallback: &str| -> String {
            v.as_str().map(str::trim).filter(|n| !n.is_empty()).unwrap_or(fallback).to_owned()
        };
        let speakers = match &value["speakers"] {
            // Before imports existed, a recording kept {"you", "remote"}.
            Value::Object(_) => vec![name(&value["speakers"]["you"], DEFAULT_YOU), name(&value["speakers"]["remote"], DEFAULT_REMOTE)],
            Value::Array(list) => list.iter().enumerate().map(|(i, v)| name(v, &format!("Speaker {}", i + 1))).collect(),
            _ => vec![DEFAULT_YOU.to_owned(), DEFAULT_REMOTE.to_owned()],
        };
        Some(Manifest {
            title: value["title"].as_str()?.to_owned(),
            started_at: value["started_at"].as_i64()?,
            duration_secs: value["duration_secs"].as_i64().unwrap_or(0),
            format: Format::from_key(value["format"].as_str().unwrap_or("mono")),
            language: value["language"].as_str().unwrap_or("auto").to_owned(),
            speakers,
            labels: value["labels"]
                .as_array()
                .map(|l| l.iter().filter_map(|v| v.as_str().map(str::to_owned)).collect())
                .unwrap_or_default(),
            imported: value["imported"].as_str().map(str::to_owned),
            speaker_count: value["speaker_count"].as_u64().map(|n| n as usize),
            model: value["model"].as_str().map(str::to_owned),
            chapters: value["chapters"]
                .as_array()
                .map(|l| {
                    l.iter()
                        .filter_map(|c| Some(Chapter { start_ms: c["start_ms"].as_i64()?, title: c["title"].as_str()?.to_owned() }))
                        .collect()
                })
                .unwrap_or_default(),
            chapters_by: value["chapters_by"].as_str().map(str::to_owned),
        })
    }

    /// The people in the meeting, each once, in the order of `speakers`.
    pub fn people(&self) -> Vec<String> {
        let mut people: Vec<String> = Vec::new();
        for s in &self.speakers {
            if !people.contains(s) {
                people.push(s.clone());
            }
        }
        people
    }
}

pub fn path_for(dir: &Path, title: &str) -> PathBuf {
    dir.join(format!("{}.{EXTENSION}", naming::safe_name(title)))
}

/// Finds the manifest in a meeting folder, whatever its name.
pub fn find(dir: &Path) -> Option<PathBuf> {
    std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .map(|e| e.path())
        .find(|p| p.extension().is_some_and(|e| e == EXTENSION) && p.is_file())
}

/// Writes the manifest into `dir`, replacing one under another name (after a rename).
pub fn write(dir: &Path, manifest: &Manifest) -> std::io::Result<PathBuf> {
    let target = path_for(dir, &manifest.title);
    if let Some(old) = find(dir) {
        if old != target {
            let _ = std::fs::remove_file(old);
        }
    }
    std::fs::write(&target, manifest.to_text())?;
    Ok(target)
}

/// Reads a meeting from a manifest file or its folder. A folder without a manifest is read from
/// its `YYYYMMDDHHMM name` and files, in the local time given by the UTC offset.
pub fn open(path: &Path, utc_offset_secs: i64) -> Option<(PathBuf, Manifest)> {
    let (dir, file) = if path.is_dir() { (path.to_path_buf(), find(path)) } else { (path.parent()?.to_path_buf(), Some(path.to_path_buf())) };
    let from_file = file
        .and_then(|f| std::fs::read_to_string(f).ok())
        .and_then(|t| serde_json::from_str::<Value>(&t).ok())
        .and_then(|v| Manifest::from_json(&v));
    let manifest = from_file.or_else(|| from_folder(&dir, utc_offset_secs))?;
    Some((dir, manifest))
}

fn from_folder(dir: &Path, utc_offset_secs: i64) -> Option<Manifest> {
    let name = dir.file_name()?.to_str()?;
    let (stamp, title) = name.split_once(' ')?;
    if stamp.len() != 12 || !stamp.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let num = |r: std::ops::Range<usize>| stamp[r].parse::<i64>().ok();
    let started = naming::unix_from_civil(num(0..4)?, num(4..6)? as u32, num(6..8)? as u32, num(8..10)? as u32, num(10..12)? as u32, utc_offset_secs);
    let separate = dir.join("mic.m4a").exists() || dir.join("mic.ogg").exists();
    let mut m = Manifest::new(title, started);
    m.format = if separate { Format::Separate } else { Format::Mono };
    Some(m)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::Scratch;

    /// serde_json's output for the original's `to_json` without `preserve_order`: keys sorted.
    const ORIGINAL: &str = r#"{
  "app": "meeting-recorder",
  "chapters": [],
  "chapters_by": null,
  "duration_secs": 61,
  "format": "stereo",
  "imported": null,
  "labels": [],
  "language": "pt",
  "model": null,
  "speaker_count": null,
  "speakers": [
    "You",
    "Remote"
  ],
  "started_at": 1790000000,
  "title": "Weekly",
  "version": 1
}
"#;

    #[test]
    fn writes_the_originals_version_1_bytes() {
        let mut m = Manifest::new("Weekly", 1_790_000_000);
        m.duration_secs = 61;
        m.format = Format::Stereo;
        m.language = "pt".into();
        assert_eq!(m.to_text(), ORIGINAL);
    }

    #[test]
    fn reads_what_it_writes() {
        let mut m = Manifest::new("A/B", 5);
        m.format = Format::Separate;
        m.speakers = vec!["Ana".into(), "Bob".into()];
        m.labels = vec!["You".into(), "Remote".into()];
        m.chapters = vec![Chapter { start_ms: 1000, title: "Intro".into() }];
        m.chapters_by = Some("claude".into());
        let back = Manifest::from_json(&serde_json::from_str(&m.to_text()).unwrap()).unwrap();
        assert_eq!(back, m);
    }

    #[test]
    fn legacy_speaker_object_is_read() {
        let v: Value = serde_json::from_str(r#"{"title":"Old","started_at":1,"speakers":{"you":" Jan ","remote":""}}"#).unwrap();
        let m = Manifest::from_json(&v).unwrap();
        assert_eq!(m.speakers, vec!["Jan", "Remote"]);
        assert_eq!(m.format, Format::Mono);
        assert_eq!(m.language, "auto");
    }

    #[test]
    fn missing_title_is_rejected() {
        assert!(Manifest::from_json(&serde_json::from_str(r#"{"started_at":1}"#).unwrap()).is_none());
    }

    #[test]
    fn same_named_speakers_are_one_person() {
        let mut m = Manifest::new("x", 0);
        m.speakers = vec!["Jankees".into(), "Jankees".into(), "Denise".into()];
        assert_eq!(m.people(), vec!["Jankees", "Denise"]);
    }

    #[test]
    fn folder_without_manifest_is_read_from_its_name() {
        let s = Scratch::new();
        let dir = s.dir("202609241400 Weekly sync");
        std::fs::write(dir.join("mic.m4a"), b"").unwrap();
        let (_, m) = open(&dir, 0).unwrap();
        assert_eq!(m.title, "Weekly sync");
        assert_eq!(m.format, Format::Separate);
        assert_eq!(m.started_at, naming::unix_from_civil(2026, 9, 24, 14, 0, 0));
    }

    #[test]
    fn renaming_replaces_the_old_manifest_file() {
        let s = Scratch::new();
        let dir = s.dir("m");
        let mut m = Manifest::new("One", 1);
        write(&dir, &m).unwrap();
        m.title = "Two".into();
        write(&dir, &m).unwrap();
        let names: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
        assert_eq!(names, vec!["Two.meeting-recorder"]);
    }
}
