//! `transcript.md` as the original recorder writes it: a header, an optional `## Chapters` list and
//! `**[mm:ss] Speaker:** text` turns. The file stays the source of truth, so every edit here is a
//! function from Markdown text to Markdown text; the app keeps the previous text for undo.

use serde::Serialize;

pub const FILE: &str = "transcript.md";
const CHAPTERS_HEADING: &str = "## Chapters\n";
const TURN_SEPARATOR: &str = ":** ";

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Segment {
    pub start_ms: i64,
    pub speaker: String,
    /// Continuation lines of a turn stay in the text, separated by `\n`.
    pub text: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Doc {
    /// Everything before the first turn: title, date, duration, language, chapters, `## Transcript`.
    pub head: String,
    pub segments: Vec<Segment>,
}

/// `mm:ss`, or `h:mm:ss` from one hour on, from milliseconds (whole seconds, rounded down).
pub fn clock(ms: i64) -> String {
    let secs = ms / 1000;
    let (h, m, s) = (secs / 3600, secs / 60 % 60, secs % 60);
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m:02}:{s:02}")
    }
}

pub(crate) fn parse_clock(text: &str) -> Option<i64> {
    let mut total = 0i64;
    for part in text.split(':') {
        total = total.checked_mul(60)?.checked_add(part.parse::<i64>().ok().filter(|n| *n >= 0)?)?;
    }
    total.checked_mul(1000)
}

/// `**[time] Speaker:** text` as (time text, milliseconds, speaker, first line of text).
fn turn_line(line: &str) -> Option<(&str, i64, &str, &str)> {
    let rest = line.strip_prefix("**[")?;
    let (time, rest) = rest.split_once("] ")?;
    let ms = parse_clock(time)?;
    let (speaker, text) = rest.split_once(TURN_SEPARATOR)?;
    Some((time, ms, speaker, text))
}

impl Doc {
    pub fn parse(markdown: &str) -> Doc {
        let mut head = String::new();
        let mut segments: Vec<Segment> = Vec::new();
        for line in markdown.lines() {
            if let Some((_, start_ms, speaker, text)) = turn_line(line) {
                segments.push(Segment { start_ms, speaker: speaker.to_owned(), text: text.to_owned() });
            } else if let Some(last) = segments.last_mut() {
                if line.trim().is_empty() {
                    continue;
                }
                last.text.push('\n');
                last.text.push_str(line);
            } else {
                head.push_str(line);
                head.push('\n');
            }
        }
        Doc { head, segments }
    }

    pub fn render(&self) -> String {
        let mut out = self.head.clone();
        for s in &self.segments {
            out += &format!("**[{}] {}:** {}\n\n", clock(s.start_ms), s.speaker, s.text);
        }
        out
    }

    /// One `time speaker: text` line per turn, for Spotlight and for plain-text copies.
    pub fn plain(&self) -> String {
        self.segments.iter().map(|s| format!("[{}] {}: {}\n", clock(s.start_ms), s.speaker, s.text)).collect()
    }

    pub fn title(&self) -> Option<&str> {
        self.head.lines().find_map(|l| l.strip_prefix("# "))
    }
}

/// Collapses blank lines, which would end the turn when the file is read back.
fn one_block(text: &str) -> String {
    text.lines().map(str::trim_end).filter(|l| !l.trim().is_empty()).collect::<Vec<_>>().join("\n")
}

pub fn set_text(markdown: &str, index: usize, text: &str) -> Option<String> {
    let mut doc = Doc::parse(markdown);
    let segment = doc.segments.get_mut(index)?;
    segment.text = one_block(text);
    Some(doc.render())
}

/// Gives a turn to the person after its speaker in `people`, wrapping around; a speaker who is not
/// in the list passes to the first one.
pub fn give_to_next(markdown: &str, index: usize, people: &[String]) -> Option<String> {
    let mut doc = Doc::parse(markdown);
    let segment = doc.segments.get_mut(index)?;
    let next = match people.iter().position(|p| *p == segment.speaker) {
        Some(i) => people.get((i + 1) % people.len())?,
        None => people.first()?,
    };
    segment.speaker = next.clone();
    Some(doc.render())
}

pub fn delete(markdown: &str, index: usize) -> Option<String> {
    let mut doc = Doc::parse(markdown);
    if index >= doc.segments.len() {
        return None;
    }
    doc.segments.remove(index);
    Some(doc.render())
}

/// Replaces the first `# ` heading, or adds one on top.
pub fn set_title(markdown: &str, title: &str) -> String {
    let mut done = false;
    let mut out = String::new();
    for line in markdown.lines() {
        if !done && line.starts_with("# ") {
            out += &format!("# {title}\n");
            done = true;
        } else {
            out += line;
            out.push('\n');
        }
    }
    if done {
        out
    } else {
        format!("# {title}\n\n{out}")
    }
}

/// Renames a speaker: `**[01:23] Old:**` becomes `**[01:23] New:**`. Only the label of a turn changes.
pub fn relabel(markdown: &str, from: &str, to: &str) -> String {
    if from == to {
        return markdown.to_owned();
    }
    let prefix = format!("{from}{TURN_SEPARATOR}");
    let mut out = markdown
        .lines()
        .map(|line| match line.strip_prefix("**[").and_then(|rest| rest.split_once("] ")) {
            Some((time, rest)) if rest.starts_with(&prefix) => format!("**[{time}] {to}{}", &rest[from.len()..]),
            _ => line.to_owned(),
        })
        .collect::<Vec<_>>()
        .join("\n");
    if markdown.ends_with('\n') {
        out.push('\n');
    }
    out
}

/// Several renames at once, safe when names swap places.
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

/// Lower case with the common Latin accents removed, so "reuniao" finds "reunião".
pub fn fold(text: &str) -> String {
    text.chars()
        .flat_map(|c| c.to_lowercase())
        .map(|c| match c {
            'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' | 'ā' => 'a',
            'ç' | 'ć' | 'č' => 'c',
            'è' | 'é' | 'ê' | 'ë' | 'ē' | 'ě' => 'e',
            'ì' | 'í' | 'î' | 'ï' | 'ī' => 'i',
            'ñ' | 'ń' => 'n',
            'ò' | 'ó' | 'ô' | 'õ' | 'ö' | 'ø' | 'ō' => 'o',
            'ù' | 'ú' | 'û' | 'ü' | 'ū' => 'u',
            'ý' | 'ÿ' => 'y',
            'ß' => 's',
            other => other,
        })
        .collect()
}

/// The turns whose text or speaker contains `query`, ignoring case and accents. An empty query matches nothing.
pub fn find(segments: &[Segment], query: &str) -> Vec<usize> {
    let needle = fold(query.trim());
    if needle.is_empty() {
        return Vec::new();
    }
    segments
        .iter()
        .enumerate()
        .filter(|(_, s)| fold(&s.text).contains(&needle) || fold(&s.speaker).contains(&needle))
        .map(|(i, _)| i)
        .collect()
}

/// The match after (or before) `current`, wrapping around; the first match at or after `from_line`
/// when nothing is current yet.
pub fn step_match(matches: &[usize], current: Option<usize>, forward: bool, from_line: usize) -> Option<usize> {
    if matches.is_empty() {
        return None;
    }
    match current.and_then(|c| matches.iter().position(|m| *m == c)) {
        Some(p) if forward => Some(matches[(p + 1) % matches.len()]),
        Some(p) => Some(matches[(p + matches.len() - 1) % matches.len()]),
        None if forward => Some(*matches.iter().find(|m| **m >= from_line).unwrap_or(&matches[0])),
        None => Some(*matches.iter().rev().find(|m| **m <= from_line).unwrap_or(&matches[matches.len() - 1])),
    }
}

/// The turn playing at `position_ms`: the last one that started at or before it. `None` before the first.
pub fn segment_at(starts_ms: &[i64], position_ms: i64) -> Option<usize> {
    starts_ms.partition_point(|s| *s <= position_ms).checked_sub(1)
}

/// Puts a `## Chapters` list before `## Transcript`, replacing an older one; no chapters removes it.
pub fn apply_chapters(markdown: &str, chapters: &[crate::manifest::Chapter]) -> String {
    let without = remove_chapters(markdown);
    if chapters.is_empty() {
        return without;
    }
    let mut section = String::from(CHAPTERS_HEADING);
    section.push('\n');
    for c in chapters {
        section += &format!("- [{}] {}\n", clock(c.start_ms), c.title);
    }
    section.push('\n');
    match without.find("## Transcript") {
        Some(at) => format!("{}{section}{}", &without[..at], &without[at..]),
        None => format!("{without}\n{section}"),
    }
}

fn remove_chapters(markdown: &str) -> String {
    let Some(start) = markdown.find(CHAPTERS_HEADING) else { return markdown.to_owned() };
    let body = start + CHAPTERS_HEADING.len();
    let end = markdown[body..].find("\n## ").map(|i| body + i + 1).unwrap_or(markdown.len());
    format!("{}{}", &markdown[..start], &markdown[end..])
}

/// A time in the copy: whole seconds, as the transcript writes its lines, so a chapter still starts on
/// the line it started on.
pub fn shift(ms: i64, start_ms: i64) -> i64 {
    (ms - start_ms).max(0) / 1000 * 1000
}

pub fn trim_chapters(chapters: Vec<crate::manifest::Chapter>, start_ms: i64, until_ms: i64) -> Vec<crate::manifest::Chapter> {
    let opening = chapters.iter().rposition(|c| c.start_ms <= start_ms);
    chapters
        .into_iter()
        .enumerate()
        .filter(|(i, c)| Some(*i) == opening || (c.start_ms > start_ms && c.start_ms < until_ms))
        .map(|(_, mut c)| {
            c.start_ms = shift(c.start_ms, start_ms);
            c
        })
        .collect()
}

/// The transcript of a copy cut to `start_ms..until_ms`, with its own title and duration. The turn that
/// runs across the start opens it at 00:00; later turns move along; the turn that starts at the end is out.
pub fn trim(text: &str, title: &str, start_ms: i64, until_ms: i64) -> String {
    let mut kept = String::new();
    let mut running: Option<String> = None;
    let mut keep = true;
    let mut titled = false;
    for line in text.lines() {
        if let Some((time, ms, _, _)) = turn_line(line) {
            let rebased = |line: &str| {
                let shifted = clock(shift(ms, start_ms));
                line.replacen(&format!("**[{time}]"), &format!("**[{shifted}]"), 1) + "\n"
            };
            if ms < start_ms {
                running = Some(rebased(line));
                keep = false;
                continue;
            } else if ms < until_ms {
                if let Some(turn) = running.take() {
                    if ms > start_ms {
                        kept.push_str(&turn);
                    }
                }
                kept.push_str(&rebased(line));
                keep = true;
                continue;
            }
            if let Some(turn) = running.take() {
                kept.push_str(&turn);
            }
            keep = false;
            continue;
        }
        if let Some(turn) = running.as_mut() {
            turn.push_str(line);
            turn.push('\n');
        } else if line.starts_with("# ") && !titled {
            kept.push_str(&format!("# {title}\n"));
            titled = true;
        } else if line.starts_with("- **Duration:** ") {
            kept.push_str(&format!("- **Duration:** {}\n", clock(until_ms - start_ms)));
        } else if keep {
            kept.push_str(line);
            kept.push('\n');
        }
    }
    if let Some(turn) = running {
        kept.push_str(&turn);
    }
    kept
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::manifest::Chapter as Ch;

    /// The shape `to_markdown` writes in the original's transcribe.rs.
    const MD: &str = "# Weekly sync\n\n- **Date:** 2026-09-24 14:00\n- **Duration:** 01:05\n- **Language:** Portuguese\n\n## Transcript\n\n**[00:01] You:** Bom dia, pessoal.\n\n**[00:07] Remote:** Bom dia.\nA segunda linha da fala.\n\n**[01:02] You:** Vamos começar a reunião?\n\n";

    fn people() -> Vec<String> {
        vec!["You".into(), "Remote".into()]
    }

    #[test]
    fn what_the_original_writes_reads_back_the_same() {
        let doc = Doc::parse(MD);
        assert_eq!(doc.segments.len(), 3);
        assert_eq!(doc.segments[1], Segment { start_ms: 7_000, speaker: "Remote".into(), text: "Bom dia.\nA segunda linha da fala.".into() });
        assert_eq!(doc.title(), Some("Weekly sync"));
        assert_eq!(doc.render(), MD);
    }

    #[test]
    fn an_hour_long_time_reads_as_hours() {
        let doc = Doc::parse("## Transcript\n\n**[1:02:03] You:** Late.\n\n");
        assert_eq!(doc.segments[0].start_ms, 3_723_000);
        assert_eq!(clock(3_723_000), "1:02:03");
    }

    #[test]
    fn a_speaker_name_with_a_colon_in_the_text_is_not_split_twice() {
        let doc = Doc::parse("**[00:03] Remote:** You: said hi.\n");
        assert_eq!((doc.segments[0].speaker.as_str(), doc.segments[0].text.as_str()), ("Remote", "You: said hi."));
    }

    #[test]
    fn editing_one_turn_leaves_the_rest_byte_for_byte() {
        let out = set_text(MD, 2, "Vamos começar?").unwrap();
        assert_eq!(out, MD.replace("Vamos começar a reunião?", "Vamos começar?"));
        assert_eq!(set_text(MD, 9, "x"), None);
    }

    #[test]
    fn a_blank_line_typed_into_a_turn_does_not_split_it() {
        let out = set_text(MD, 0, "Um.\n\nDois.").unwrap();
        let doc = Doc::parse(&out);
        assert_eq!(doc.segments.len(), 3);
        assert_eq!(doc.segments[0].text, "Um.\nDois.");
    }

    #[test]
    fn giving_a_turn_to_the_next_speaker_wraps_around() {
        let one = give_to_next(MD, 0, &people()).unwrap();
        assert!(one.contains("**[00:01] Remote:** Bom dia, pessoal."));
        let wrapped = give_to_next(MD, 1, &people()).unwrap();
        assert!(wrapped.contains("**[00:07] You:** Bom dia.\nA segunda"));
        let stranger = give_to_next("**[00:00] Ana:** Oi.\n", 0, &people()).unwrap();
        assert!(stranger.contains("**[00:00] You:** Oi."));
    }

    #[test]
    fn deleting_a_turn_removes_its_continuation_too() {
        let out = delete(MD, 1).unwrap();
        assert!(!out.contains("segunda linha") && out.contains("Vamos começar") && out.contains("Bom dia, pessoal"));
    }

    #[test]
    fn the_title_heading_is_replaced_or_added() {
        assert!(set_title(MD, "Planning").starts_with("# Planning\n\n- **Date:**"));
        assert!(set_title("## Transcript\n", "T").starts_with("# T\n\n## Transcript"));
    }

    #[test]
    fn relabel_changes_only_speaker_labels() {
        let md = "**[00:01] You:** Hi.\n\n**[00:03] Remote:** You: said hi.\n";
        let out = relabel(md, "You", "Jankees");
        assert!(out.contains("**[00:01] Jankees:** Hi.") && out.contains("**[00:03] Remote:** You: said hi.") && out.ends_with('\n'));
    }

    #[test]
    fn swapping_two_names_goes_through_a_placeholder() {
        let md = "**[00:01] You:** Hi.\n\n**[00:03] Remote:** Hello.\n";
        let out = relabel_all(md, &[("You".into(), "Remote".into()), ("Remote".into(), "You".into())]);
        assert!(out.contains("**[00:01] Remote:** Hi.") && out.contains("**[00:03] You:** Hello."));
    }

    #[test]
    fn find_ignores_case_and_accents() {
        let doc = Doc::parse(MD);
        assert_eq!(find(&doc.segments, "REUNIAO"), vec![2]);
        assert_eq!(find(&doc.segments, "bom dia"), vec![0, 1]);
        assert_eq!(find(&doc.segments, "  "), Vec::<usize>::new());
    }

    #[test]
    fn stepping_through_matches_wraps_both_ways() {
        let m = [2, 5, 9];
        assert_eq!(step_match(&m, Some(9), true, 0), Some(2));
        assert_eq!(step_match(&m, Some(2), false, 0), Some(9));
        assert_eq!(step_match(&m, Some(5), true, 0), Some(9));
        assert_eq!(step_match(&m, None, true, 6), Some(9));
        assert_eq!(step_match(&m, None, false, 6), Some(5));
        assert_eq!(step_match(&[], None, true, 0), None);
    }

    #[test]
    fn the_playing_turn_is_the_last_one_started() {
        let starts = [1_000, 7_000, 62_000];
        assert_eq!(segment_at(&starts, 500), None);
        assert_eq!(segment_at(&starts, 1_000), Some(0));
        assert_eq!(segment_at(&starts, 61_999), Some(1));
        assert_eq!(segment_at(&starts, 9_999_999), Some(2));
    }

    #[test]
    fn the_chapters_list_goes_before_the_transcript_and_is_replaced() {
        let one = vec![Ch { start_ms: 0, title: "Opening".into() }, Ch { start_ms: 62_000, title: "Plan".into() }];
        let out = apply_chapters(MD, &one);
        assert!(out.contains("## Chapters\n\n- [00:00] Opening\n- [01:02] Plan\n\n## Transcript"));
        let again = apply_chapters(&out, &one[..1]);
        assert!(again.contains("- [00:00] Opening\n\n## Transcript") && !again.contains("Plan"));
        assert_eq!(apply_chapters(&out, &[]), MD);
    }

    #[test]
    fn range_rebases_timestamps_and_excludes_both_ends() {
        let text = "## Transcript\n\n**[00:05] You:** Before\n**[00:10] You:** Selected\n**[00:20] You:** After\n";
        let result = trim(text, "T", 10_000, 20_000);
        assert!(result.contains("**[00:00] You:** Selected") && !result.contains("Before") && !result.contains("After"));
    }

    #[test]
    fn trims_entries_at_or_after_the_cut_with_their_continuations() {
        let text = "- **Duration:** 3:00:00\n\n## Transcript\n\n**[59:58] You:** Keep\ncontinued\n\n**[1:00:00] Remote:** Remove\ncontinued too\n";
        let result = trim(text, "T", 0, 3_600_000);
        assert!(result.contains("- **Duration:** 1:00:00") && result.contains("Keep\ncontinued"));
        assert!(!result.contains("Remove") && !result.contains("continued too"));
    }

    #[test]
    fn the_turn_running_across_the_start_opens_the_copy() {
        let text = "# Weekly\n\n## Transcript\n\n**[00:02] You:** Gone\n\n**[00:05] Remote:** Running\ncontinued\n\n**[00:12] You:** Next\n\n**[00:30] You:** After\n";
        let result = trim(text, "Weekly (selected)", 10_000, 20_000);
        assert!(result.starts_with("# Weekly (selected)\n"));
        assert!(result.contains("**[00:00] Remote:** Running\ncontinued\n\n**[00:02] You:** Next"));
        assert!(!result.contains("Gone") && !result.contains("After"));
    }

    #[test]
    fn a_turn_running_across_the_whole_cut_is_all_of_it() {
        let result = trim("## Transcript\n\n**[00:05] You:** Long\n\n**[00:30] You:** After\n", "T", 10_000, 20_000);
        assert!(result.contains("**[00:00] You:** Long") && !result.contains("After"));
    }

    #[test]
    fn chapters_stay_on_the_line_they_start_on() {
        let c = |start_ms: i64, title: &str| Ch { start_ms, title: title.into() };
        let kept = trim_chapters(vec![c(0, "Intro"), c(10_000, "Plan"), c(30_000, "Wrap")], 1_350, 20_000);
        assert_eq!(kept, vec![c(0, "Intro"), c(8_000, "Plan")]);
        assert!(trim("## Transcript\n\n**[00:10] You:** Plan\n", "T", 1_350, 20_000).contains("**[00:08] You:** Plan"));
    }

    #[test]
    fn a_chapter_starting_at_the_cut_replaces_the_one_before() {
        let c = |start_ms: i64, title: &str| Ch { start_ms, title: title.into() };
        assert_eq!(trim_chapters(vec![c(0, "Intro"), c(10_000, "Plan")], 10_000, 20_000), vec![c(0, "Plan")]);
    }
}
