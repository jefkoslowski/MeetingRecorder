//! What a finished transcription leaves in a meeting folder: `transcript.md` and the manifest's language,
//! speakers, labels and model. Port of the original's end of `transcribe` in its window code.

use crate::manifest::{self, Manifest, DEFAULT_REMOTE, DEFAULT_YOU};
use crate::transcribe::{self, side_of, Transcript};
use std::path::Path;

impl Manifest {
    /// The labels the transcription gives the speakers, in the order of `speakers`: as kept in the meeting, or
    /// for an older meeting You and Remote (Remote 1, Remote 2, ... with several voices on the computer audio)
    /// for a recording and Speaker N for an import.
    pub fn default_labels(&self) -> Vec<String> {
        if self.labels.len() == self.speakers.len() && !self.labels.is_empty() {
            self.labels.clone()
        } else if self.imported.is_some() {
            (1..=self.speakers.len().max(1)).map(|i| format!("Speaker {i}")).collect()
        } else if self.speakers.len() > 2 {
            std::iter::once(DEFAULT_YOU.to_owned()).chain((1..self.speakers.len()).map(|i| format!("{DEFAULT_REMOTE} {i}"))).collect()
        } else {
            vec![DEFAULT_YOU.to_owned(), DEFAULT_REMOTE.to_owned()]
        }
    }
}

/// Splits `**[01:23] You:** text` into its time, speaker and text.
pub fn parse_segment(line: &str) -> Option<(&str, &str, &str)> {
    let rest = line.strip_prefix("**[")?;
    let (time, rest) = rest.split_once("] ")?;
    let (speaker, text) = rest.split_once(":** ")?;
    Some((time, speaker, text.trim()))
}

/// The speakers of a transcript, in the order they first speak.
pub fn speakers_in(markdown: &str) -> Vec<String> {
    let mut found: Vec<String> = Vec::new();
    for line in markdown.lines() {
        if let Some((_, speaker, _)) = parse_segment(line) {
            if !found.iter().any(|f| f == speaker) {
                found.push(speaker.to_owned());
            }
        }
    }
    found
}

/// Renames a speaker in transcript Markdown: `**[01:23] Old:**` becomes `**[01:23] New:**`.
pub fn relabel(markdown: &str, from: &str, to: &str) -> String {
    if from == to {
        return markdown.to_owned();
    }
    markdown
        .lines()
        .map(|line| match line.strip_prefix("**[").and_then(|rest| rest.split_once("] ")) {
            Some((time, rest)) if rest.starts_with(&format!("{from}:** ")) => format!("**[{time}] {to}{}", &rest[from.len()..]),
            _ => line.to_owned(),
        })
        .collect::<Vec<_>>()
        .join("\n")
        + if markdown.ends_with('\n') { "\n" } else { "" }
}

/// Renames several speakers at once, safe when names swap places: every old name goes through a placeholder first.
pub fn relabel_all(markdown: &str, renames: &[(String, String)]) -> String {
    let mut text = markdown.to_owned();
    for (i, (from, _)) in renames.iter().enumerate() {
        text = relabel(&text, from, &format!("\u{1}{i}\u{1}"));
    }
    for (i, (_, to)) in renames.iter().enumerate() {
        text = relabel(&text, &format!("\u{1}{i}\u{1}"), to);
    }
    text
}

/// Writes `transcript.md` into `dir` and updates the manifest of the meeting there. `manifest` is the meeting as
/// it was (from `manifest::open`); `date` is the local `YYYY-MM-DD HH:MM` of the start; `model` names the engine
/// and model that transcribed (`large-v3-turbo`, `apple-speech-analyzer`, `parakeet-tdt-0.6b-v3`).
pub fn apply(dir: &Path, manifest: &mut Manifest, date: &str, transcript: &Transcript, model: &str) -> std::io::Result<()> {
    let mut markdown = transcribe::to_markdown(&manifest.title, date, transcript);
    if manifest.imported.is_some() {
        // An import finds its own number of speakers; keep names already given and number the rest.
        let found = speakers_in(&markdown);
        let mut names = manifest.speakers.clone();
        names.resize_with(found.len(), String::new);
        for (i, name) in names.iter_mut().enumerate() {
            if name.is_empty() {
                *name = format!("Speaker {}", i + 1);
            }
        }
        manifest.speakers = names;
    } else {
        // A recording: You, or You 1, You 2, ... when several people share the mic, then Remote or Remote 1, Remote 2, ...
        // Keep the names already given to a label; a new one gets a default.
        let mut labels: Vec<String> = speakers_in(&markdown).into_iter().filter(|l| side_of(l).is_some()).collect();
        labels.sort_by_key(|l| {
            let (side, n) = side_of(l).unwrap_or(("", 0));
            (side != DEFAULT_YOU, n)
        });
        if !labels.is_empty() {
            let known: std::collections::HashMap<String, String> = manifest.default_labels().into_iter().zip(manifest.speakers.iter().cloned()).collect();
            let names = labels
                .iter()
                .map(|label| {
                    if let Some(name) = known.get(label) {
                        return name.clone();
                    }
                    // One voice where there were several: the name of the first.
                    if let Some(name) = known.get(&format!("{label} 1")) {
                        return name.clone();
                    }
                    match side_of(label) {
                        // The first voice on the mic is you.
                        Some((side, 1)) => known.get(side).cloned().unwrap_or_else(|| label.clone()),
                        Some((side, n)) if side == DEFAULT_YOU => format!("Room {n}"),
                        _ => label.clone(),
                    }
                })
                .collect();
            manifest.labels = labels;
            manifest.speakers = names;
        }
    }
    // The transcription labels speakers You/Remote or Speaker N; use the names of this meeting.
    let renames: Vec<(String, String)> = manifest.default_labels().into_iter().zip(manifest.speakers.iter().cloned()).filter(|(label, name)| label != name).collect();
    markdown = relabel_all(&markdown, &renames);
    manifest.language = if transcript.language == "unknown" { manifest.language.clone() } else { transcript.language.clone() };
    manifest.model = Some(model.to_owned());
    // Chapters of a previous transcript would point at lines that are gone.
    manifest.chapters.clear();
    manifest.chapters_by = None;
    std::fs::write(dir.join("transcript.md"), markdown)?;
    manifest::write(dir, manifest)?;
    Ok(())
}

/// The audio of a meeting to transcribe.
#[derive(Debug, Clone, PartialEq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Sources {
    /// A recording: the mic and the computer audio each on its own.
    Call { mic: Option<std::path::PathBuf>, computer: Option<std::path::PathBuf> },
    /// An imported file: one track, whose voices are told apart by the speaker model.
    Single { file: std::path::PathBuf },
}

/// Finds the audio of the meeting in `dir`: the hidden per-side copies a recording keeps (`.tracks`), the separate
/// files of the Separate format, or else the one mixed file (`audio.m4a`, `audio.ogg`), which is also what an import has.
pub fn sources(dir: &Path, manifest: &Manifest) -> Option<Sources> {
    let first = |names: &[&str]| names.iter().map(|n| dir.join(n)).find(|p| p.is_file());
    if manifest.imported.is_none() {
        let mic = first(&[".tracks/mic.m4a", "mic.m4a", "mic.ogg"]);
        let computer = first(&[".tracks/computer.m4a", "computer.m4a", "computer.ogg"]);
        if mic.is_some() || computer.is_some() {
            return Some(Sources::Call { mic, computer });
        }
    }
    first(&["audio.m4a", "audio.ogg", "audio.opus"]).map(|file| Sources::Single { file })
}

/// Creates the folder and manifest of an imported file, under a free name (`title`, then `title 2`, ...): the audio is
/// added by the app, the transcript after. Returns the folder.
pub fn create_import(root: &Path, title: &str, started_at: i64, utc_offset_secs: i64, file_name: &str, language: &str, speakers: Option<usize>, duration_secs: i64) -> std::io::Result<std::path::PathBuf> {
    let mut dir = root.join(crate::naming::folder_name(started_at, utc_offset_secs, title));
    let mut n = 2;
    while dir.exists() {
        dir = root.join(crate::naming::folder_name(started_at, utc_offset_secs, &format!("{title} {n}")));
        n += 1;
    }
    std::fs::create_dir_all(&dir)?;
    let mut manifest = Manifest::new(if n == 2 { title.to_owned() } else { format!("{title} {}", n - 1) }.as_str(), started_at);
    manifest.duration_secs = duration_secs;
    manifest.language = language.to_owned();
    manifest.speakers = Vec::new();
    manifest.imported = Some(file_name.to_owned());
    manifest.speaker_count = speakers;
    manifest::write(&dir, &manifest)?;
    Ok(dir)
}
