//! Chapters: an optional enrichment the user's coding agent makes after the transcript is done
//! (the original's `chapters.rs`). They are kept in the meeting's manifest and also written into
//! `transcript.md` as a `## Chapters` list, so a copied transcript carries them along.

use crate::agent::{self, Agent};
use crate::manifest::{self, Chapter};
use crate::transcript::{self, Doc};
use serde_json::Value;
use std::path::Path;

/// Shorter meetings do not need chapters.
pub const MIN_DURATION_SECS: i64 = 3 * 60;
const MAX_CHAPTERS: usize = 20;
const MAX_TITLE_CHARS: usize = 80;

pub fn eligible(duration_secs: i64) -> bool {
    duration_secs >= MIN_DURATION_SECS
}

const PROMPT: &str = "You get the transcript of a meeting, one line per turn, as \
[time] Speaker: text. Divide it into chapters for someone who wants to jump straight \
to the part they need.

Rules:
- One chapter for every 5 to 10 minutes or so, following the topics: at least 2, at most 12.
- The first chapter starts at the first line.
- Every chapter starts at the time of an existing line, copied exactly.
- Titles are 2 to 6 words, specific to what is discussed, in the language of the \
transcript, without numbering or quotes.

Reply with only a JSON array and nothing else, like:
[{\"start\": \"00:00\", \"title\": \"Opening and agenda\"}]";

/// Asks `agent` for chapters of the transcript in `markdown`.
pub fn generate(agent: &Agent, markdown: &str) -> Result<Vec<Chapter>, String> {
    let doc = Doc::parse(markdown);
    if doc.segments.is_empty() {
        return Err("The transcript has no lines to divide".into());
    }
    let answer = agent::run(agent, PROMPT, &doc.plain())?;
    let starts: Vec<i64> = doc.segments.iter().map(|s| s.start_ms).collect();
    let chapters = parse(&answer, &starts);
    if chapters.is_empty() {
        return Err("The agent's answer had no usable chapters".into());
    }
    Ok(chapters)
}

/// Makes the chapters of the meeting in `dir` with `agent` and saves them in the manifest and the
/// transcript. Blocking; the caller runs it off the main thread.
pub fn make(dir: &Path, agent: &Agent, utc_offset_secs: i64) -> Result<Vec<Chapter>, String> {
    let (dir, m) = manifest::open(dir, utc_offset_secs).ok_or("Cannot open the meeting")?;
    if !eligible(m.duration_secs) {
        return Err("Meetings shorter than 3 minutes get no chapters".into());
    }
    let text = std::fs::read_to_string(dir.join(transcript::FILE)).map_err(|_| "The meeting has no transcript yet".to_owned())?;
    let chapters = generate(agent, &text)?;
    // The agent takes minutes; the user may have renamed the meeting or edited the transcript meanwhile,
    // so the list goes into what is on disk now.
    let (dir, mut m) = manifest::open(&dir, utc_offset_secs).ok_or("The meeting was moved while the chapters were made")?;
    let current = std::fs::read_to_string(dir.join(transcript::FILE)).unwrap_or(text);
    m.chapters = chapters.clone();
    m.chapters_by = Some(agent.id.to_owned());
    manifest::write(&dir, &m).map_err(|e| e.to_string())?;
    std::fs::write(dir.join(transcript::FILE), transcript::apply_chapters(&current, &chapters)).map_err(|e| e.to_string())?;
    Ok(chapters)
}

/// Reads the agent's JSON, wherever it sits in the answer, and makes it safe: every start on an
/// existing line, sorted, one chapter per line, the first at the start, titles short and on one line.
pub fn parse(answer: &str, starts: &[i64]) -> Vec<Chapter> {
    let (Some(open), Some(close)) = (answer.find('['), answer.rfind(']')) else { return Vec::new() };
    if close < open {
        return Vec::new();
    }
    let Ok(Value::Array(items)) = serde_json::from_str::<Value>(&answer[open..=close]) else { return Vec::new() };
    let Some(&first) = starts.first() else { return Vec::new() };
    let mut chapters: Vec<Chapter> = items
        .iter()
        .filter_map(|item| {
            let start = transcript::parse_clock(item["start"].as_str()?.trim())?;
            let title: String = item["title"]
                .as_str()?
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
                .trim_matches(|c: char| c == '"' || c == '\'' || c == '*' || c == '#')
                .trim()
                .chars()
                .take(MAX_TITLE_CHARS)
                .collect();
            if title.is_empty() {
                return None;
            }
            let snapped = *starts.iter().min_by_key(|s| (*s - start).abs())?;
            Some(Chapter { start_ms: snapped, title })
        })
        .collect();
    chapters.sort_by_key(|c| c.start_ms);
    chapters.dedup_by_key(|c| c.start_ms);
    chapters.truncate(MAX_CHAPTERS);
    if let Some(opening) = chapters.first_mut() {
        opening.start_ms = first;
    }
    chapters
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::Scratch;
    use std::os::unix::fs::PermissionsExt;

    fn ch(start_ms: i64, title: &str) -> Chapter {
        Chapter { start_ms, title: title.into() }
    }

    #[test]
    fn parses_fenced_json_and_snaps_to_lines() {
        let starts = [2_000, 65_000, 190_000, 400_000];
        let answer = "Sure!\n```json\n[{\"start\": \"03:08\", \"title\": \" **Pricing** \"},\
                      {\"start\": \"00:00\", \"title\": \"Opening\"},\
                      {\"start\": \"03:10\", \"title\": \"Duplicate\"},\
                      {\"start\": \"xx\", \"title\": \"Broken\"}]\n```";
        assert_eq!(parse(answer, &starts), vec![ch(2_000, "Opening"), ch(190_000, "Pricing")]);
    }

    #[test]
    fn the_opening_chapter_starts_at_the_first_line_and_more_than_twenty_are_cut() {
        let starts: Vec<i64> = (0..40).map(|i| 5_000 + i * 1_000).collect();
        let items: Vec<String> = (0..40).map(|i| format!("{{\"start\": \"00:{:02}\", \"title\": \"T{i}\"}}", 5 + i)).collect();
        let chapters = parse(&format!("[{}]", items.join(",")), &starts);
        assert_eq!(chapters.len(), MAX_CHAPTERS);
        assert_eq!(chapters[0].start_ms, 5_000);
    }

    #[test]
    fn a_title_is_cut_to_eighty_characters_on_one_line() {
        let long = "ä".repeat(100);
        let chapters = parse(&format!("[{{\"start\": \"00:00\", \"title\": \"a\\n{long}\"}}]"), &[0]);
        assert_eq!(chapters[0].title.chars().count(), MAX_TITLE_CHARS);
        assert!(chapters[0].title.starts_with("a ä"));
    }

    #[test]
    fn an_answer_that_is_not_a_list_gives_no_chapters() {
        assert!(parse("I cannot help with that.", &[0]).is_empty());
        assert!(parse("[not json]", &[0]).is_empty());
        assert!(parse("] [", &[0]).is_empty());
    }

    #[test]
    fn meetings_under_three_minutes_get_none() {
        assert!(!eligible(179));
        assert!(eligible(180));
    }

    const TRANSCRIPT: &str = "# Weekly\n\n- **Duration:** 04:00\n\n## Transcript\n\n**[00:00] You:** Hello.\n\n**[01:05] Remote:** Prices next.\n\n**[03:10] You:** Bye.\n\n";

    fn fake_agent(dir: &Path, reply: &str) -> Agent {
        let path = dir.join("claude");
        std::fs::write(&path, format!("#!/bin/sh\ncat >/dev/null\ncat <<'EOF'\n{reply}\nEOF\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        Agent { id: "claude", name: "Claude Code", program: path }
    }

    fn meeting(s: &Scratch, secs: i64) -> std::path::PathBuf {
        let dir = s.dir("202609241400 Weekly");
        let mut m = manifest::Manifest::new("Weekly", 1_790_000_000);
        m.duration_secs = secs;
        manifest::write(&dir, &m).unwrap();
        std::fs::write(dir.join(transcript::FILE), TRANSCRIPT).unwrap();
        dir
    }

    #[test]
    fn making_chapters_writes_the_manifest_and_the_transcript_list() {
        let s = Scratch::new();
        let dir = meeting(&s, 240);
        let agent = fake_agent(s.path(), "[{\"start\":\"00:00\",\"title\":\"Hello\"},{\"start\":\"01:05\",\"title\":\"Prices\"}]");
        let made = make(&dir, &agent, 0).unwrap();
        assert_eq!(made, vec![ch(0, "Hello"), ch(65_000, "Prices")]);
        let (_, m) = manifest::open(&dir, 0).unwrap();
        assert_eq!((m.chapters, m.chapters_by.as_deref()), (made, Some("claude")));
        let text = std::fs::read_to_string(dir.join(transcript::FILE)).unwrap();
        assert!(text.contains("## Chapters\n\n- [00:00] Hello\n- [01:05] Prices\n\n## Transcript"));
        assert_eq!(Doc::parse(&text).segments.len(), 3);
    }

    #[test]
    fn a_short_meeting_is_not_sent_to_the_agent() {
        let s = Scratch::new();
        let dir = meeting(&s, 120);
        let agent = fake_agent(s.path(), "[]");
        assert_eq!(make(&dir, &agent, 0).unwrap_err(), "Meetings shorter than 3 minutes get no chapters");
    }

    #[test]
    fn an_answer_without_chapters_leaves_the_meeting_as_it_was() {
        let s = Scratch::new();
        let dir = meeting(&s, 240);
        let agent = fake_agent(s.path(), "Sorry, no.");
        assert_eq!(make(&dir, &agent, 0).unwrap_err(), "The agent's answer had no usable chapters");
        assert_eq!(std::fs::read_to_string(dir.join(transcript::FILE)).unwrap(), TRANSCRIPT);
    }
}
