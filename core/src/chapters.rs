//! Chapters: made on this Mac by a small language model after the transcript is done. The core cuts the
//! transcript into consecutive parts, asks the model for one short title per part through a `Titler`, and
//! keeps the deterministic work (cleaning, merging, the cap) for itself, because asking a model to merge or
//! to place chapters piled them at the start. Chapters are kept in the meeting's manifest and written into
//! `transcript.md` as a `## Chapters` list, so a copied transcript carries them along.
//!
//! The core has no network code and no model code: the app hands in a `Titler` that runs the model it
//! downloaded, and nothing in this module can reach outside the Mac.

use crate::manifest::{self, Chapter};
use crate::transcript::{self, Doc, Segment};
use std::path::Path;

/// Shorter meetings do not need chapters.
pub const MIN_DURATION_SECS: i64 = 3 * 60;
pub const MAX_CHAPTERS: usize = 12;
const MAX_TITLE_CHARS: usize = 80;
const MAX_TITLE_WORDS: usize = 6;
/// A part covers at least this long, and `duration / MAX_CHAPTERS` for a long meeting.
const MIN_PART_MS: i64 = 5 * 60 * 1000;
/// UTF-8 bytes per token assumed when counting a part against the model's budget. Portuguese and English run near
/// 4 bytes a token and Chinese, Japanese and Cyrillic text near 3 and 4, so 3 keeps a part under the budget with room
/// to spare for the scripts Whisper also writes; the budget is the model's context, which a longer part would overflow.
const BYTES_PER_TOKEN: usize = 3;

/// The model the app downloads for chapters, pinned by revision and SHA-256 like the speech models: the file is
/// parsed by native code, so a download that differs is thrown away.
pub mod model {
    use serde::Serialize;

    #[derive(Debug, Clone, PartialEq, Serialize)]
    pub struct Model {
        /// Names the model in the manifest's `chapters_by`.
        pub name: &'static str,
        pub file: &'static str,
        pub url: &'static str,
        pub size_bytes: u64,
        pub sha256: &'static str,
        pub license: &'static str,
        /// The context the app opens it with: a part's text, the instruction and the title all fit.
        pub context_tokens: u32,
    }

    pub const QWEN: Model = Model {
        name: "Qwen3.5-2B",
        file: "Qwen3.5-2B-Q4_K_M.gguf",
        url: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/Qwen3.5-2B-Q4_K_M.gguf",
        size_bytes: 1_280_835_840,
        sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
        license: "Apache-2.0",
        context_tokens: 8192,
    };

    /// Room in the context for the instruction, the chat markers and the title.
    pub const RESERVED_TOKENS: u32 = 400;

    impl Model {
        /// The most transcript tokens one part may hold.
        pub fn part_budget_tokens(&self) -> u32 {
            self.context_tokens - RESERVED_TOKENS
        }
    }
}

/// Turns a prompt into the model's answer. The app implements it with the model that runs on this Mac.
pub trait Titler {
    /// `Err` is a model that cannot run; an answer with no usable words is `Ok`.
    fn answer(&mut self, prompt: &str) -> Result<String, String>;
}

pub fn eligible(duration_secs: i64) -> bool {
    duration_secs >= MIN_DURATION_SECS
}

const INSTRUCTION: &str = "Give a title of 2 to 6 words for this part of a meeting transcript. Write the title in the \
language of the transcript. Reply with only the title, no quotes, no markdown.";

/// The prompt for one part, in the pinned model's chat format with its thinking switched off (an empty think block).
/// The transcript is whatever was said in the meeting, so it sits between markers and the model has no tools to misuse.
fn prompt_for(text: &str) -> String {
    format!("<|im_start|>user\n{INSTRUCTION}\n\n<transcript>\n{text}\n</transcript><|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n")
}

/// One consecutive run of transcript lines that gets one title.
#[derive(Debug, PartialEq)]
struct Part {
    start_ms: i64,
    text: String,
}

/// Cuts the lines into consecutive parts of `max(5 min, duration / 12)`, and into more when a part's text would
/// pass `budget_tokens`. A part starts at its first line.
fn split(segments: &[Segment], duration_ms: i64, budget_tokens: usize) -> Vec<Part> {
    let part_ms = (duration_ms / MAX_CHAPTERS as i64).max(MIN_PART_MS);
    let max_bytes = budget_tokens.max(1) * BYTES_PER_TOKEN;
    let mut parts: Vec<Part> = Vec::new();
    for segment in segments {
        // Without the speaker: a title is about what was said, and the model copied names into its titles.
        let line = format!("{}\n", segment.text);
        let full = |p: &Part| segment.start_ms - p.start_ms >= part_ms || p.text.len() + line.len() > max_bytes;
        if parts.last().is_none_or(full) {
            parts.push(Part { start_ms: segment.start_ms, text: String::new() });
        }
        let part = parts.last_mut().expect("a part was just pushed");
        // One line longer than the budget is cut, so the model never gets more than its context holds.
        let mut room = max_bytes.saturating_sub(part.text.len());
        for c in line.chars() {
            if c.len_utf8() > room {
                break;
            }
            room -= c.len_utf8();
            part.text.push(c);
        }
    }
    parts
}

const DANGLING: [&str; 29] = [
    "to", "of", "and", "the", "a", "an", "in", "on", "for", "with", "at", "by", "or", "de", "da", "do", "das", "dos", "e", "o", "em", "no", "na", "para", "com", "por", "que", "um", "uma",
];

/// A model's answer as a title: the first line, markdown and numbering stripped, at most 6 words and 80 characters.
/// `None` when nothing usable is left.
pub fn clean_title(answer: &str) -> Option<String> {
    let line = answer.lines().map(str::trim).find(|l| !l.is_empty())?;
    let line = line.trim_start_matches(|c: char| matches!(c, '#' | '>' | '-' | '•' | '*' | '+' | ' '));
    // "1. Title" and "1) Title"
    let digits = line.chars().take_while(char::is_ascii_digit).count();
    let line = match line[digits..].chars().next() {
        Some('.' | ')') if digits > 0 => &line[digits + 1..],
        _ => line,
    };
    let plain: String = line.chars().filter(|c| !matches!(c, '*' | '_' | '`' | '#' | '"' | '“' | '”')).collect();
    let plain = plain.trim();
    let plain = ["Title:", "Título:", "Titulo:"].iter().find_map(|p| plain.strip_prefix(p)).unwrap_or(plain);
    let all: Vec<&str> = plain.split_whitespace().collect();
    let words = &all[..all.len().min(MAX_TITLE_WORDS)];
    // Only a title cut at 6 words can end on a word that needs the next one; "Sign in" is whole.
    let keep = if all.len() > MAX_TITLE_WORDS {
        words.len() - words.iter().rev().take_while(|w| DANGLING.contains(&transcript::fold(w).as_str())).count().min(words.len() - 1)
    } else {
        words.len()
    };
    let title: String = words[..keep].join(" ").trim_matches(|c: char| c.is_ascii_punctuation() && c != ')').trim().chars().take(MAX_TITLE_CHARS).collect();
    let title = title.trim().to_owned();
    (title.chars().any(char::is_alphanumeric)).then_some(title)
}

/// Titles for the parts, then the deterministic clean-up: a part with no title and a part with the same title as
/// the one before join the previous chapter, a short last part joins the one before it, and more than
/// `MAX_CHAPTERS` chapters merge the shortest into its predecessor.
fn chapters_from(parts: &[Part], titles: Vec<Option<String>>, end_ms: i64) -> Vec<Chapter> {
    let part_ms = (end_ms / MAX_CHAPTERS as i64).max(MIN_PART_MS);
    let first_title = titles.iter().flatten().next().cloned();
    let mut chapters: Vec<Chapter> = Vec::new();
    for (part, title) in parts.iter().zip(titles) {
        let same = |c: &Chapter| title.as_ref().is_none_or(|t| transcript::fold(t) == transcript::fold(&c.title));
        if chapters.last().is_some_and(same) {
            continue;
        }
        // Only the first part can have neither a title nor a chapter before it.
        let Some(title) = title.or_else(|| first_title.clone()) else { continue };
        chapters.push(Chapter { start_ms: part.start_ms, title });
    }
    if chapters.len() > 1 && end_ms - chapters[chapters.len() - 1].start_ms < part_ms / 2 {
        chapters.pop();
    }
    while chapters.len() > MAX_CHAPTERS {
        let length = |i: usize| chapters.get(i + 1).map_or(end_ms, |n| n.start_ms) - chapters[i].start_ms;
        let shortest = (1..chapters.len()).min_by_key(|&i| length(i)).expect("more than one chapter");
        chapters.remove(shortest);
    }
    chapters
}

/// The chapters of the transcript in `markdown`, one model call per part. `duration_ms` is the meeting's length;
/// `budget_tokens` is how much transcript the model takes at once.
pub fn generate(titler: &mut dyn Titler, markdown: &str, duration_ms: i64, budget_tokens: usize) -> Result<Vec<Chapter>, String> {
    let doc = Doc::parse(markdown);
    let Some(last) = doc.segments.last() else { return Err("The transcript has no lines to divide".into()) };
    let end_ms = duration_ms.max(last.start_ms);
    let parts = split(&doc.segments, end_ms, budget_tokens);
    let mut titles = Vec::with_capacity(parts.len());
    for part in &parts {
        titles.push(clean_title(&titler.answer(&prompt_for(&part.text))?));
    }
    let chapters = chapters_from(&parts, titles, end_ms);
    if chapters.is_empty() {
        return Err("The model's answers had no usable titles".into());
    }
    Ok(chapters)
}

/// Makes the chapters of the meeting in `dir` and saves them in the manifest and the transcript; `chapters_by`
/// names `model`. Blocking; the caller runs it off the main thread.
pub fn make(dir: &Path, titler: &mut dyn Titler, model: &str, budget_tokens: usize, utc_offset_secs: i64) -> Result<Vec<Chapter>, String> {
    let (dir, m) = manifest::open(dir, utc_offset_secs).ok_or("Cannot open the meeting")?;
    if !eligible(m.duration_secs) {
        return Err("Meetings shorter than 3 minutes get no chapters".into());
    }
    let text = std::fs::read_to_string(dir.join(transcript::FILE)).map_err(|_| "The meeting has no transcript yet".to_owned())?;
    let chapters = generate(titler, &text, m.duration_secs * 1000, budget_tokens)?;
    // The model takes a while; the user may have renamed the meeting or edited the transcript meanwhile,
    // so the list goes into what is on disk now.
    let (dir, mut m) = manifest::open(&dir, utc_offset_secs).ok_or("The meeting was moved while the chapters were made")?;
    let current = std::fs::read_to_string(dir.join(transcript::FILE)).unwrap_or(text);
    m.chapters = chapters.clone();
    m.chapters_by = Some(model.to_owned());
    manifest::write(&dir, &m).map_err(|e| e.to_string())?;
    std::fs::write(dir.join(transcript::FILE), transcript::apply_chapters(&current, &chapters)).map_err(|e| e.to_string())?;
    Ok(chapters)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::Scratch;

    fn ch(start_ms: i64, title: &str) -> Chapter {
        Chapter { start_ms, title: title.into() }
    }

    /// Lines from a real hearing (Brazilian Senate, committee on artificial intelligence, 26 Oct 2023) and a
    /// real press conference (Federal Reserve, 18 Sep 2024).
    const SENATE: [&str; 3] = [
        "Declaro aberta a 11ª Reunião da Comissão Temporária Interna sobre Inteligência Artificial no Brasil.",
        "A regulação baseada em risco exige que o desenvolvedor avalie o impacto antes de colocar o sistema no mercado.",
        "Precisamos garantir a supervisão humana nas decisões automatizadas que afetam direitos fundamentais.",
    ];
    const FED: [&str; 3] = [
        "Good afternoon. My colleagues and I remain squarely focused on achieving our dual mandate.",
        "The labor market has cooled from its formerly overheated state, and inflation has eased substantially.",
        "We decided to reduce our policy rate by one-half percentage point, to a range of 4.75 to 5 percent.",
    ];

    /// A meeting with a line every 30 seconds.
    fn transcript(minutes: i64, lines: &[&str]) -> String {
        let mut text = format!("# Hearing\n\n- **Duration:** {minutes}:00\n\n## Transcript\n\n");
        for i in 0..minutes * 2 {
            let who = if i % 2 == 0 { "Chair" } else { "Guest" };
            text += &format!("**[{}] {who}:** {}\n\n", transcript::clock(i * 30_000), lines[i as usize % lines.len()]);
        }
        text
    }

    /// Answers the n-th call with `titles[n]`, and records every prompt.
    struct Scripted {
        titles: Vec<&'static str>,
        prompts: Vec<String>,
    }

    impl Scripted {
        fn new(titles: &[&'static str]) -> Scripted {
            Scripted { titles: titles.to_vec(), prompts: Vec::new() }
        }
    }

    impl Titler for Scripted {
        fn answer(&mut self, prompt: &str) -> Result<String, String> {
            self.prompts.push(prompt.to_owned());
            Ok(self.titles.get(self.prompts.len() - 1).copied().unwrap_or("Closing remarks").to_owned())
        }
    }

    const MANY: [&str; 12] =
        ["Opening", "Risk rules", "Human oversight", "Data protection", "Elections", "Labor", "Health", "Education", "Courts", "Security", "Funding", "Questions"];

    #[test]
    fn an_hour_is_cut_into_twelve_parts_of_five_minutes_and_each_chapter_starts_at_its_first_line() {
        let mut titler = Scripted::new(&MANY);
        let chapters = generate(&mut titler, &transcript(60, &SENATE), 60 * 60_000, 6000).unwrap();
        assert_eq!(titler.prompts.len(), 12);
        let starts: Vec<i64> = chapters.iter().map(|c| c.start_ms).collect();
        assert_eq!(starts, (0..12).map(|i| i * 300_000).collect::<Vec<_>>());
        assert_eq!(chapters[1], ch(300_000, "Risk rules"));
    }

    #[test]
    fn a_two_hour_meeting_gets_parts_of_ten_minutes() {
        let mut titler = Scripted::new(&MANY);
        generate(&mut titler, &transcript(120, &FED), 120 * 60_000, 6000).unwrap();
        assert_eq!(titler.prompts.len(), 12);
    }

    #[test]
    fn a_short_meeting_still_gets_parts_of_five_minutes() {
        let mut titler = Scripted::new(&MANY);
        let chapters = generate(&mut titler, &transcript(12, &FED), 12 * 60_000, 6000).unwrap();
        // 0-5, 5-10 and a last part of 2 minutes, which is shorter than half a part and joins the one before.
        assert_eq!(titler.prompts.len(), 3);
        assert_eq!(chapters, vec![ch(0, "Opening"), ch(300_000, "Risk rules")]);
    }

    #[test]
    fn a_part_over_the_token_budget_is_split_and_the_prompt_never_passes_it() {
        let mut titler = Scripted::new(&MANY);
        let budget = 300;
        generate(&mut titler, &transcript(10, &SENATE), 10 * 60_000, budget).unwrap();
        assert!(titler.prompts.len() > 2, "ten minutes of text does not fit in 2 parts of 300 tokens");
        for prompt in &titler.prompts {
            let body = prompt.split("<transcript>\n").nth(1).unwrap().split("\n</transcript>").next().unwrap();
            assert!(body.len() <= budget * BYTES_PER_TOKEN, "{} bytes", body.len());
        }
    }

    #[test]
    fn text_in_scripts_with_many_bytes_a_token_is_still_split_inside_the_budget() {
        // Lines of Japanese and Russian, as Whisper writes them; 3 bytes a character, so a part of 20 lines is far over 300 tokens.
        let jp = "連邦準備制度は今日、政策金利を0.5パーセントポイント引き下げることを決定しました。";
        let ru = "Мы решили снизить ставку политики на половину процентного пункта до диапазона от 4,75 до 5 процентов.";
        for line in [jp, ru] {
            let mut titler = Scripted::new(&MANY);
            let budget = 300;
            generate(&mut titler, &transcript(10, &[line]), 10 * 60_000, budget).unwrap();
            for prompt in &titler.prompts {
                let body = prompt.split("<transcript>\n").nth(1).unwrap().split("\n</transcript>").next().unwrap();
                assert!(body.len() <= budget * BYTES_PER_TOKEN, "{} bytes", body.len());
            }
            assert!(titler.prompts.len() > 2);
        }
    }

    #[test]
    fn one_line_longer_than_the_budget_is_cut_not_sent_whole() {
        let long = format!("**[00:00] Chair:** {}\n\n", "palavra ".repeat(2000));
        let markdown = format!("# T\n\n## Transcript\n\n{long}");
        let mut titler = Scripted::new(&["Discurso"]);
        generate(&mut titler, &markdown, 4 * 60_000, 100).unwrap();
        assert!(titler.prompts[0].len() < 100 * BYTES_PER_TOKEN + 500);
    }

    #[test]
    fn neighbours_with_the_same_title_become_one_chapter_even_when_the_case_differs() {
        let mut titler = Scripted::new(&["Risk rules", "risk rules", "Human oversight", "Human oversight.", "Elections"]);
        let chapters = generate(&mut titler, &transcript(25, &SENATE), 25 * 60_000, 6000).unwrap();
        assert_eq!(chapters, vec![ch(0, "Risk rules"), ch(600_000, "Human oversight"), ch(1_200_000, "Elections")]);
    }

    #[test]
    fn a_part_the_model_could_not_title_joins_the_chapter_before_it() {
        let mut titler = Scripted::new(&["Opening", "", "Elections", "***"]);
        let chapters = generate(&mut titler, &transcript(20, &FED), 20 * 60_000, 6000).unwrap();
        assert_eq!(chapters, vec![ch(0, "Opening"), ch(600_000, "Elections")]);
    }

    #[test]
    fn a_first_part_without_a_title_takes_the_next_title_and_still_starts_at_the_first_line() {
        let mut titler = Scripted::new(&["", "Elections", "Labor", "Health"]);
        let chapters = generate(&mut titler, &transcript(20, &FED), 20 * 60_000, 6000).unwrap();
        assert_eq!(chapters[0], ch(0, "Elections"));
    }

    #[test]
    fn answers_with_no_title_at_all_make_no_chapters() {
        let mut titler = Scripted::new(&["", "...", "**", ""]);
        assert_eq!(generate(&mut titler, &transcript(20, &FED), 20 * 60_000, 6000).unwrap_err(), "The model's answers had no usable titles");
    }

    #[test]
    fn a_meeting_cut_into_more_than_twelve_parts_keeps_the_twelve_longest_chapters() {
        // 30 minutes at a 100-token budget makes dozens of parts with distinct titles.
        let titles: Vec<&'static str> = ["a1", "b2", "c3", "d4", "e5", "f6", "g7", "h8", "i9", "j10", "k11", "l12", "m13", "n14", "o15", "p16", "q17", "r18", "s19", "t20", "u21", "v22", "w23", "x24"].to_vec();
        let mut titler = Scripted::new(&titles);
        let chapters = generate(&mut titler, &transcript(30, &SENATE), 30 * 60_000, 40).unwrap();
        assert!(titler.prompts.len() > 12);
        assert_eq!(chapters.len(), MAX_CHAPTERS);
        assert_eq!(chapters[0].start_ms, 0);
        assert!(chapters.windows(2).all(|w| w[0].start_ms < w[1].start_ms));
    }

    #[test]
    fn titles_lose_markdown_numbering_and_extra_lines() {
        assert_eq!(clean_title("**Risk-based regulation**").as_deref(), Some("Risk-based regulation"));
        assert_eq!(clean_title("## 2. Supervisão humana nas decisões\nMais texto").as_deref(), Some("Supervisão humana nas decisões"));
        assert_eq!(clean_title("\n  \"Inflation and jobs\"  ").as_deref(), Some("Inflation and jobs"));
        assert_eq!(clean_title("Title: `Labor market` _outlook_.").as_deref(), Some("Labor market outlook"));
        assert_eq!(clean_title("- Fed cut rates by half a point today").as_deref(), Some("Fed cut rates by half"));
        assert_eq!(clean_title("***"), None);
        assert_eq!(clean_title("  \n "), None);
    }

    #[test]
    fn a_title_cut_at_six_words_does_not_end_on_a_word_that_needs_the_next_one() {
        assert_eq!(clean_title("Labor market conditions remain close to maximum").as_deref(), Some("Labor market conditions remain close"));
        assert_eq!(clean_title("Supervisão humana nas decisões automatizadas de risco").as_deref(), Some("Supervisão humana nas decisões automatizadas"));
        // A short title is whole, whatever its last word.
        assert_eq!(clean_title("Sign in").as_deref(), Some("Sign in"));
        assert_eq!(clean_title("Moving on").as_deref(), Some("Moving on"));
        assert_eq!(clean_title("Reunião de").as_deref(), Some("Reunião de"));
    }

    #[test]
    fn the_prompt_carries_what_was_said_without_the_speaker_names() {
        let mut titler = Scripted::new(&["Opening"]);
        generate(&mut titler, &transcript(10, &FED), 10 * 60_000, 6000).unwrap();
        assert!(titler.prompts[0].contains("Good afternoon. My colleagues"));
        assert!(!titler.prompts[0].contains("Chair:") && !titler.prompts[0].contains("Guest:"));
    }

    #[test]
    fn a_title_is_at_most_eighty_characters() {
        let long = "ä".repeat(100);
        assert_eq!(clean_title(&long).unwrap().chars().count(), MAX_TITLE_CHARS);
    }

    fn meeting(s: &Scratch, secs: i64) -> std::path::PathBuf {
        let dir = s.dir("202609241400 Weekly");
        let mut m = manifest::Manifest::new("Weekly", 1_790_000_000);
        m.duration_secs = secs;
        manifest::write(&dir, &m).unwrap();
        let body = transcript(secs / 60, &FED);
        std::fs::write(dir.join(transcript::FILE), body.replace("# Hearing\n", "# Weekly\n")).unwrap();
        dir
    }

    #[test]
    fn making_chapters_writes_the_manifest_and_the_transcript_list_and_names_the_model() {
        let s = Scratch::new();
        let dir = meeting(&s, 600);
        let mut titler = Scripted::new(&["Opening", "Rate decision"]);
        let made = make(&dir, &mut titler, model::QWEN.name, 6000, 0).unwrap();
        assert_eq!(made, vec![ch(0, "Opening"), ch(300_000, "Rate decision")]);
        let (_, m) = manifest::open(&dir, 0).unwrap();
        assert_eq!((m.chapters, m.chapters_by.as_deref()), (made, Some("Qwen3.5-2B")));
        let text = std::fs::read_to_string(dir.join(transcript::FILE)).unwrap();
        assert!(text.contains("## Chapters\n\n- [00:00] Opening\n- [05:00] Rate decision\n\n## Transcript"));
        assert_eq!(Doc::parse(&text).segments.len(), 20);
    }

    #[test]
    fn a_short_meeting_is_not_sent_to_the_model() {
        let s = Scratch::new();
        let dir = meeting(&s, 120);
        let mut titler = Scripted::new(&[]);
        assert_eq!(make(&dir, &mut titler, "m", 6000, 0).unwrap_err(), "Meetings shorter than 3 minutes get no chapters");
        assert!(titler.prompts.is_empty());
    }

    #[test]
    fn a_model_that_cannot_run_leaves_the_meeting_as_it_was() {
        struct Broken;
        impl Titler for Broken {
            fn answer(&mut self, _: &str) -> Result<String, String> {
                Err("The model could not be loaded".into())
            }
        }
        let s = Scratch::new();
        let dir = meeting(&s, 600);
        let before = std::fs::read_to_string(dir.join(transcript::FILE)).unwrap();
        assert_eq!(make(&dir, &mut Broken, "m", 6000, 0).unwrap_err(), "The model could not be loaded");
        assert_eq!(std::fs::read_to_string(dir.join(transcript::FILE)).unwrap(), before);
        assert!(manifest::open(&dir, 0).unwrap().1.chapters.is_empty());
    }

    #[test]
    fn meetings_under_three_minutes_get_none() {
        assert!(!eligible(179));
        assert!(eligible(180));
    }

    #[test]
    fn the_pinned_model_is_a_hugging_face_file_at_a_fixed_revision() {
        let m = &model::QWEN;
        assert!(m.url.contains("/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/"));
        assert!(m.url.ends_with(m.file));
        assert!(m.sha256.len() == 64 && m.sha256.chars().all(|c| c.is_ascii_hexdigit()));
        // A part plus the instruction and the answer must fit the context the app opens.
        assert!(m.part_budget_tokens() + 300 <= m.context_tokens);
    }

    #[test]
    fn the_prompt_has_the_transcript_between_markers_and_the_thinking_switched_off() {
        let p = prompt_for("Chair: hello");
        assert!(p.starts_with("<|im_start|>user\n"));
        assert!(p.contains("<transcript>\nChair: hello\n</transcript>"));
        assert!(p.ends_with("<|im_start|>assistant\n<think>\n\n</think>\n\n"));
    }
}
