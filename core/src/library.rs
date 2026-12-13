//! The meeting library: every meeting folder under the meetings root is the source of truth. This
//! module reads them, tells the player which files to play, renames a meeting or a speaker and plans
//! a trimmed copy (the original's `trim.rs`; Swift cuts the audio and video with Apple's encoders).

use crate::export;
use crate::format::Format;
use crate::manifest::{self, Manifest, DEFAULT_REMOTE, DEFAULT_YOU};
use crate::naming;
use crate::transcript;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

pub const NOTES_FILE: &str = "notes.md";
pub const WEBCAM_FILE: &str = "webcam.mp4";
const MICS_FOLDER: &str = "mics";

/// One row of the sidebar.
pub fn scan(root: &Path, utc_offset_secs: i64) -> Vec<Value> {
    let mut found: Vec<(i64, String, Value)> = std::fs::read_dir(root)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.path().is_dir() && !e.file_name().to_string_lossy().starts_with('.'))
        .filter_map(|e| {
            let (dir, m) = manifest::open(&e.path(), utc_offset_secs)?;
            let (y, mo, d, ..) = naming::civil(m.started_at, utc_offset_secs);
            let folder = dir.file_name()?.to_string_lossy().into_owned();
            let row = json!({
                "path": dir.to_string_lossy(),
                "folder": folder,
                "title": m.title,
                "started_at": m.started_at,
                "duration_secs": m.duration_secs,
                "day": format!("{y:04}-{mo:02}-{d:02}"),
                "imported": m.imported.is_some(),
                "has_transcript": dir.join(transcript::FILE).is_file(),
            });
            Some((m.started_at, folder, row))
        })
        .collect();
    found.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)));
    found.into_iter().map(|(_, _, row)| row).collect()
}

/// What the player and the waveform read from a meeting folder (paths relative to it).
#[derive(Debug, PartialEq)]
pub struct Layout {
    /// Files played together, mixed on the fly: the microphone and the Mac's audio of a separate-files meeting, else the one mixed file.
    pub play: Vec<String>,
    pub mic: Option<String>,
    pub computer: Option<String>,
    /// The single mixed file, drawn as one lane when the meeting has no per-side files.
    pub mix: Option<String>,
    pub video: Option<String>,
}

pub fn layout(dir: &Path, format: Format) -> Layout {
    let first = |names: &[&str]| names.iter().find(|n| dir.join(n).is_file()).map(|n| (*n).to_owned());
    let mic = first(&["mic.m4a", ".tracks/mic.m4a"]);
    let computer = first(&["computer.m4a", ".tracks/computer.m4a"]);
    let mix = first(&["audio.m4a"]);
    let play = if format == Format::Separate && dir.join("mic.m4a").is_file() && dir.join("computer.m4a").is_file() {
        vec!["mic.m4a".to_owned(), "computer.m4a".to_owned()]
    } else if let Some(m) = &mix {
        vec![m.clone()]
    } else {
        mic.iter().chain(computer.iter()).cloned().collect()
    };
    Layout { play, mic, computer, mix, video: first(&[WEBCAM_FILE]) }
}

impl Layout {
    pub fn to_json(&self) -> Value {
        json!({ "play": self.play, "mic": self.mic, "computer": self.computer, "mix": self.mix, "video": self.video })
    }
}

/// Each microphone kept on its own (`mics/1 Name.flac`), relative to the meeting folder, by number.
pub fn mic_files(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir.join(MICS_FOLDER))
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.ends_with(".flac"))
        .collect();
    names.sort_by_key(|n| (n.split(' ').next().and_then(|x| x.parse::<u32>().ok()).unwrap_or(u32::MAX), n.clone()));
    names.into_iter().map(|n| format!("{MICS_FOLDER}/{n}")).collect()
}

/// The labels the transcription gave `speakers`, in order: as kept in the manifest, else You and
/// Remote (Remote 1, Remote 2 with several voices) for a recording and Speaker N for an import.
pub fn default_labels(m: &Manifest) -> Vec<String> {
    if m.labels.len() == m.speakers.len() && !m.labels.is_empty() {
        m.labels.clone()
    } else if m.imported.is_some() {
        (1..=m.speakers.len().max(1)).map(|i| format!("Speaker {i}")).collect()
    } else if m.speakers.len() > 2 {
        std::iter::once(DEFAULT_YOU.to_owned()).chain((1..m.speakers.len()).map(|i| format!("{DEFAULT_REMOTE} {i}"))).collect()
    } else {
        vec![DEFAULT_YOU.to_owned(), DEFAULT_REMOTE.to_owned()]
    }
}

fn read(dir: &Path, utc_offset_secs: i64) -> Result<Manifest, String> {
    manifest::open(dir, utc_offset_secs).map(|(_, m)| m).ok_or_else(|| "Cannot open the meeting".to_owned())
}

fn read_transcript(dir: &Path) -> Option<String> {
    std::fs::read_to_string(dir.join(transcript::FILE)).ok()
}

/// Renames the meeting: its folder (the timestamp stays), its manifest file, its manifest title and
/// the transcript's heading. Returns the new folder; an existing folder of that name is an error.
pub fn rename(dir: &Path, new_title: &str, utc_offset_secs: i64) -> Result<PathBuf, String> {
    let title = new_title.trim();
    if title.is_empty() {
        return Err("A meeting needs a name".into());
    }
    let mut m = read(dir, utc_offset_secs)?;
    let old_name = dir.file_name().and_then(|n| n.to_str()).ok_or("The meeting has no folder name")?;
    let stamp = old_name.split_once(' ').map(|(s, _)| s).filter(|s| s.len() == 12 && s.bytes().all(|b| b.is_ascii_digit()));
    let new_name = match stamp {
        Some(stamp) => format!("{stamp} {}", naming::safe_name(title)),
        None => naming::folder_name(m.started_at, utc_offset_secs, title),
    };
    let target = dir.with_file_name(&new_name);
    if new_name != old_name {
        if target.exists() {
            return Err(format!("A meeting called “{new_name}” already exists"));
        }
        std::fs::rename(dir, &target).map_err(|e| e.to_string())?;
    }
    m.title = title.to_owned();
    manifest::write(&target, &m).map_err(|e| e.to_string())?;
    if let Some(text) = read_transcript(&target) {
        std::fs::write(target.join(transcript::FILE), transcript::set_title(&text, title)).map_err(|e| e.to_string())?;
    }
    Ok(target)
}

/// Names speaker `index`. An empty name returns it to its label. The turns in the transcript follow
/// unless another speaker shares the old name: those turns cannot be told apart and stay with it.
pub fn set_speaker(dir: &Path, index: usize, name: &str, utc_offset_secs: i64) -> Result<(), String> {
    let mut m = read(dir, utc_offset_secs)?;
    let labels = default_labels(&m);
    let old = m.speakers.get(index).ok_or("No such speaker")?.clone();
    let new = Some(name.trim()).filter(|n| !n.is_empty()).map(str::to_owned).unwrap_or_else(|| labels.get(index).cloned().unwrap_or(old.clone()));
    let shared = m.speakers.iter().enumerate().any(|(i, s)| i != index && *s == old);
    m.speakers[index] = new.clone();
    manifest::write(dir, &m).map_err(|e| e.to_string())?;
    if !shared {
        if let Some(text) = read_transcript(dir) {
            std::fs::write(dir.join(transcript::FILE), transcript::relabel(&text, &old, &new)).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

pub fn set_language(dir: &Path, language: &str, utc_offset_secs: i64) -> Result<(), String> {
    let mut m = read(dir, utc_offset_secs)?;
    m.language = language.to_owned();
    manifest::write(dir, &m).map(|_| ()).map_err(|e| e.to_string())
}

/// A trimmed copy being built. Swift cuts each of `files` from the meeting into `staging`, then
/// `export::finish(staging, folder)` gives it its name; on failure the staging folder is removed.
#[derive(Debug)]
pub struct TrimPlan {
    pub staging: PathBuf,
    pub folder: PathBuf,
    /// Relative to the meeting folder and to the staging folder.
    pub files: Vec<String>,
    pub start_us: i64,
    pub duration_us: i64,
}

const CUTTABLE: [&str; 6] = ["audio.m4a", "mic.m4a", "computer.m4a", ".tracks/mic.m4a", ".tracks/computer.m4a", WEBCAM_FILE];

/// Plans a copy of `start_us..until_us` called `title` in the same library, never touching the
/// original. The transcript, chapters, notes and manifest are written now; the media come after.
pub fn trim_prepare(dir: &Path, start_us: i64, until_us: i64, title: &str, utc_offset_secs: i64) -> Result<TrimPlan, String> {
    if start_us < 0 || until_us <= start_us {
        return Err("Select a part of the recording first".into());
    }
    let mut m = read(dir, utc_offset_secs)?;
    let parent = dir.parent().ok_or("The meeting has no library folder")?;
    let mut files: Vec<String> = CUTTABLE.iter().filter(|f| dir.join(f).is_file()).map(|f| (*f).to_owned()).collect();
    files.extend(mic_files(dir));
    if files.is_empty() {
        return Err("No recording files found".into());
    }
    m.title = title.to_owned();
    m.started_at += start_us / 1_000_000;
    m.duration_secs = (until_us - start_us) / 1_000_000;
    m.chapters = transcript::trim_chapters(std::mem::take(&mut m.chapters), start_us / 1000, until_us / 1000);
    let folder = parent.join(naming::folder_name(m.started_at, utc_offset_secs, title));

    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let staging = parent.join(format!(".trim-{}-{nanos}", std::process::id()));
    std::fs::create_dir(&staging).map_err(|e| e.to_string())?;
    let written = (|| -> std::io::Result<()> {
        if let Some(text) = read_transcript(dir) {
            let cut = transcript::trim(&text, title, start_us / 1000, until_us / 1000);
            std::fs::write(staging.join(transcript::FILE), transcript::apply_chapters(&cut, &m.chapters))?;
        }
        if dir.join(NOTES_FILE).is_file() {
            std::fs::copy(dir.join(NOTES_FILE), staging.join(NOTES_FILE))?;
        }
        manifest::write(&staging, &m)?;
        Ok(())
    })();
    if let Err(e) = written {
        let _ = std::fs::remove_dir_all(&staging);
        return Err(e.to_string());
    }
    Ok(TrimPlan { staging, folder, files, start_us, duration_us: until_us - start_us })
}

/// A meeting made from an audio file: a hidden staging folder in `root` holding the manifest, and the
/// folder name it takes once Swift has written `audio.m4a` into it (`export::finish` renames it).
/// `file_name` is kept in the manifest as the import's origin and, without its extension, is the title.
pub fn import_prepare(root: &Path, file_name: &str, now: i64, duration_secs: i64, utc_offset_secs: i64) -> Result<TrimPlan, String> {
    let stem = Path::new(file_name).file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let title = Some(stem.trim()).filter(|t| !t.is_empty()).unwrap_or("Imported audio").to_owned();
    let mut m = Manifest::new(&title, now);
    m.duration_secs = duration_secs;
    m.imported = Some(file_name.to_owned());
    m.speakers = vec!["Speaker 1".to_owned()];
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let staging = root.join(format!(".import-{}-{nanos}", std::process::id()));
    std::fs::create_dir_all(&staging).map_err(|e| e.to_string())?;
    if let Err(e) = manifest::write(&staging, &m) {
        let _ = std::fs::remove_dir_all(&staging);
        return Err(e.to_string());
    }
    Ok(TrimPlan { staging, folder: root.join(naming::folder_name(now, utc_offset_secs, &title)), files: vec!["audio.m4a".into()], start_us: 0, duration_us: duration_secs * 1_000_000 })
}

/// Gives a finished staging folder its name.
pub fn trim_finish(plan: &TrimPlan) -> Result<PathBuf, String> {
    export::finish(&plan.staging, &plan.folder).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::Scratch;

    const TRANSCRIPT: &str = "# Weekly\n\n- **Duration:** 00:30\n\n## Transcript\n\n**[00:02] You:** Gone\n\n**[00:12] Remote:** Next\n\n**[00:25] You:** After\n\n";

    fn meeting(root: &Path, folder: &str, title: &str, started_at: i64, with_transcript: bool) -> PathBuf {
        let dir = root.join(folder);
        std::fs::create_dir_all(&dir).unwrap();
        let mut m = Manifest::new(title, started_at);
        m.duration_secs = 30;
        m.format = Format::Separate;
        manifest::write(&dir, &m).unwrap();
        for f in ["mic.m4a", "computer.m4a", "audio.m4a"] {
            std::fs::write(dir.join(f), b"x").unwrap();
        }
        if with_transcript {
            std::fs::write(dir.join(transcript::FILE), TRANSCRIPT).unwrap();
        }
        dir
    }

    #[test]
    fn the_library_lists_meeting_folders_newest_first_and_skips_the_rest() {
        let s = Scratch::new();
        let offset = -3 * 3600;
        let older = naming::unix_from_civil(2026, 9, 23, 10, 0, offset);
        let newer = naming::unix_from_civil(2026, 9, 24, 14, 0, offset);
        meeting(s.path(), "202609231000 Old", "Old", older, false);
        meeting(s.path(), "202609241400 Weekly", "Weekly", newer, true);
        s.dir(".trim-1");
        s.dir("not a meeting");
        std::fs::write(s.path().join("stray.txt"), "x").unwrap();
        let rows = scan(s.path(), offset);
        let titles: Vec<&str> = rows.iter().map(|r| r["title"].as_str().unwrap()).collect();
        assert_eq!(titles, ["Weekly", "Old"]);
        assert_eq!((rows[0]["day"].as_str().unwrap(), rows[0]["has_transcript"].as_bool().unwrap()), ("2026-09-24", true));
        assert!(!rows[1]["has_transcript"].as_bool().unwrap());
    }

    #[test]
    fn a_folder_without_a_manifest_is_read_from_its_name() {
        let s = Scratch::new();
        s.dir("202609291404 Call");
        let rows = scan(s.path(), 0);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0]["title"], "Call");
        assert_eq!(rows[0]["day"], "2026-09-29");
    }

    #[test]
    fn separate_files_play_together_and_one_file_plays_alone() {
        let s = Scratch::new();
        let dir = meeting(s.path(), "202609241400 W", "W", 0, false);
        assert_eq!(layout(&dir, Format::Separate).play, ["mic.m4a", "computer.m4a"]);
        assert_eq!(layout(&dir, Format::Stereo).play, ["audio.m4a"]);
        let lone = s.dir("lone");
        std::fs::create_dir_all(lone.join(".tracks")).unwrap();
        std::fs::write(lone.join(".tracks/mic.m4a"), b"x").unwrap();
        std::fs::write(lone.join("audio.m4a"), b"x").unwrap();
        let l = layout(&lone, Format::Mono);
        assert_eq!((l.play, l.mic, l.computer), (vec!["audio.m4a".to_owned()], Some(".tracks/mic.m4a".to_owned()), None));
    }

    #[test]
    fn renaming_moves_the_folder_manifest_and_heading_and_keeps_the_stamp() {
        let s = Scratch::new();
        let dir = meeting(s.path(), "202609241400 Weekly", "Weekly", 1_800_000_000, true);
        let new = rename(&dir, "Planning: Q4", 0).unwrap();
        assert_eq!(new.file_name().unwrap(), "202609241400 Planning- Q4");
        assert!(!dir.exists());
        let (_, m) = manifest::open(&new, 0).unwrap();
        assert_eq!(m.title, "Planning: Q4");
        assert!(manifest::find(&new).unwrap().ends_with("Planning- Q4.meeting-recorder"));
        assert!(std::fs::read_to_string(new.join("transcript.md")).unwrap().starts_with("# Planning: Q4\n"));
    }

    #[test]
    fn renaming_onto_a_taken_name_changes_nothing() {
        let s = Scratch::new();
        let dir = meeting(s.path(), "202609241400 Weekly", "Weekly", 0, true);
        meeting(s.path(), "202609241400 Other", "Other", 0, false);
        assert!(rename(&dir, "Other", 0).unwrap_err().contains("already exists"));
        assert!(rename(&dir, "  ", 0).is_err());
        assert_eq!(manifest::open(&dir, 0).unwrap().1.title, "Weekly");
    }

    #[test]
    fn naming_a_speaker_relabels_the_transcript_and_an_empty_name_restores_the_label() {
        let s = Scratch::new();
        let dir = meeting(s.path(), "202609241400 Weekly", "Weekly", 0, true);
        set_speaker(&dir, 0, "  Jef ", 0).unwrap();
        let text = std::fs::read_to_string(dir.join("transcript.md")).unwrap();
        assert!(text.contains("**[00:02] Jef:** Gone") && text.contains("**[00:12] Remote:** Next"));
        assert_eq!(manifest::open(&dir, 0).unwrap().1.speakers, ["Jef", "Remote"]);
        set_speaker(&dir, 0, "", 0).unwrap();
        assert!(std::fs::read_to_string(dir.join("transcript.md")).unwrap().contains("**[00:02] You:** Gone"));
    }

    #[test]
    fn two_speakers_given_one_name_are_one_person() {
        let s = Scratch::new();
        let dir = meeting(s.path(), "202609241400 Weekly", "Weekly", 0, true);
        set_speaker(&dir, 1, "You", 0).unwrap();
        let text = std::fs::read_to_string(dir.join("transcript.md")).unwrap();
        assert!(!text.contains("Remote:**") && text.contains("**[00:12] You:** Next"));
        let m = manifest::open(&dir, 0).unwrap().1;
        assert_eq!(m.people(), ["You"]);
        // The merged turns cannot be told apart, so naming one of them leaves the transcript alone.
        set_speaker(&dir, 0, "Jef", 0).unwrap();
        let text = std::fs::read_to_string(dir.join("transcript.md")).unwrap();
        assert!(text.contains("**[00:02] You:** Gone"));
        assert_eq!(manifest::open(&dir, 0).unwrap().1.speakers, ["Jef", "You"]);
    }

    #[test]
    fn a_trimmed_copy_has_its_own_transcript_and_manifest_and_leaves_the_original_alone() {
        let s = Scratch::new();
        let started = naming::unix_from_civil(2026, 9, 24, 14, 0, 0);
        let dir = meeting(s.path(), "202609241400 Weekly", "Weekly", started, true);
        std::fs::write(dir.join("notes.md"), "my notes").unwrap();
        let before = std::fs::read_to_string(dir.join("transcript.md")).unwrap();
        let plan = trim_prepare(&dir, 10_000_000, 20_000_000, "Weekly (selected)", 0).unwrap();
        assert_eq!(plan.files, ["audio.m4a", "mic.m4a", "computer.m4a"]);
        assert_eq!(plan.folder.file_name().unwrap(), "202609241400 Weekly (selected)");
        let text = std::fs::read_to_string(plan.staging.join("transcript.md")).unwrap();
        assert!(text.starts_with("# Weekly (selected)\n") && text.contains("**[00:02] Remote:** Next") && text.contains("- **Duration:** 00:10"));
        // The turn that was running when the copy starts opens it.
        assert!(text.contains("**[00:00] You:** Gone") && !text.contains("After"));
        assert_eq!(std::fs::read_to_string(plan.staging.join("notes.md")).unwrap(), "my notes");
        let (_, m) = manifest::open(&plan.staging, 0).unwrap();
        assert_eq!((m.title.as_str(), m.started_at, m.duration_secs), ("Weekly (selected)", started + 10, 10));
        let done = trim_finish(&plan).unwrap();
        assert_eq!(done, plan.folder);
        assert_eq!(std::fs::read_to_string(dir.join("transcript.md")).unwrap(), before);
        assert_eq!(manifest::open(&dir, 0).unwrap().1.duration_secs, 30);
    }

    #[test]
    fn a_second_copy_with_the_same_name_gets_a_number() {
        let s = Scratch::new();
        let dir = meeting(s.path(), "202609241400 Weekly", "Weekly", 0, false);
        let first = trim_prepare(&dir, 0, 5_000_000, "Cut", 0).unwrap();
        let second = trim_prepare(&dir, 0, 5_000_000, "Cut", 0).unwrap();
        let (a, b) = (trim_finish(&first).unwrap(), trim_finish(&second).unwrap());
        assert_eq!((a.file_name().unwrap().to_str().unwrap().ends_with("Cut"), b.file_name().unwrap().to_str().unwrap().ends_with("Cut 2")), (true, true));
    }

    #[test]
    fn an_empty_or_backwards_range_or_a_meeting_without_media_makes_no_copy() {
        let s = Scratch::new();
        let dir = meeting(s.path(), "202609241400 Weekly", "Weekly", 0, false);
        assert!(trim_prepare(&dir, 5, 5, "T", 0).unwrap_err().contains("Select a part"));
        assert!(trim_prepare(&dir, -1, 5, "T", 0).is_err());
        let bare = s.dir("202609241401 Bare");
        assert!(trim_prepare(&bare, 0, 1_000_000, "T", 0).is_err());
        let hidden: Vec<_> = std::fs::read_dir(s.path()).unwrap().flatten().filter(|e| e.file_name().to_string_lossy().starts_with(".trim")).collect();
        assert!(hidden.is_empty());
    }

    #[test]
    fn an_imported_file_becomes_a_staged_meeting_named_after_it() {
        let s = Scratch::new();
        let plan = import_prepare(s.path(), "Quarterly call.mp3", naming::unix_from_civil(2026, 9, 24, 14, 5, 0), 600, 0).unwrap();
        assert_eq!(plan.folder, s.path().join("202609241405 Quarterly call"));
        assert!(plan.staging.file_name().unwrap().to_string_lossy().starts_with('.'), "hidden until it is complete, so the library does not list it");
        std::fs::write(plan.staging.join("audio.m4a"), b"").unwrap();
        let done = export::finish(&plan.staging, &plan.folder).unwrap();
        let (_, m) = manifest::open(&done, 0).unwrap();
        assert_eq!((m.title.as_str(), m.imported.as_deref(), m.duration_secs), ("Quarterly call", Some("Quarterly call.mp3"), 600));
        assert_eq!(default_labels(&m), vec!["Speaker 1"]);
        assert_eq!(layout(&done, m.format).play, vec!["audio.m4a"]);
    }
}
