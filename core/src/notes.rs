//! Meeting notes (the original's `notes.rs`): which paragraph is lit and where the next and previous
//! paragraph start. The panel itself, an AppKit text view, is in the Swift app.
//!
//! A paragraph is a run of lines that are not blank. The core counts in chars as the original does;
//! the Swift side counts in UTF-16 units, so the functions the app calls convert both ways.

use serde::Serialize;

/// The notes in a meeting folder, when they were open as it was recorded.
pub use crate::library::NOTES_FILE;

/// The paragraphs of `text` as (start, end) in chars: runs of lines that are not blank, from the
/// first char of the first line to the end of the last.
pub fn paragraphs(text: &str) -> Vec<(usize, usize)> {
    let mut found = Vec::new();
    let mut open: Option<(usize, usize)> = None;
    let mut offset = 0;
    for line in text.split('\n') {
        let length = line.chars().count();
        if line.trim().is_empty() {
            found.extend(open.take());
        } else {
            let start = open.map_or(offset, |(start, _)| start);
            open = Some((start, offset + length));
        }
        offset += length + 1;
    }
    found.extend(open);
    found
}

/// The paragraph at char `offset`: the one it is in, else the next one, else the last.
pub fn paragraph_at(paragraphs: &[(usize, usize)], offset: usize) -> Option<usize> {
    paragraphs.iter().position(|&(_, end)| offset <= end).or_else(|| paragraphs.len().checked_sub(1))
}

/// The paragraph the cursor moves to: the next or the previous one, the same one at either end.
pub fn jump_target(paragraphs: &[(usize, usize)], cursor: usize, forward: bool) -> Option<usize> {
    let index = paragraph_at(paragraphs, cursor)?;
    Some(if forward { (index + 1).min(paragraphs.len() - 1) } else { index.saturating_sub(1) })
}

/// Chars to UTF-16 units: the offset of char `n` of `text`, counting past the end as the end.
fn utf16_offset(text: &str, n: usize) -> usize {
    text.chars().take(n).map(char::len_utf16).sum()
}

/// UTF-16 units to chars: the char that holds unit `n`; a unit in the middle of a surrogate pair counts as its char.
fn char_offset(text: &str, n: usize) -> usize {
    let mut units = 0;
    for (chars, c) in text.chars().enumerate() {
        if units + c.len_utf16() > n {
            return chars;
        }
        units += c.len_utf16();
    }
    text.chars().count()
}

#[derive(Debug, PartialEq, Serialize)]
pub struct Lit {
    /// Every paragraph as (start, end) in UTF-16 units.
    pub paragraphs: Vec<(usize, usize)>,
    /// The paragraph with the cursor, None when the notes have none.
    pub lit: Option<usize>,
}

/// The paragraphs of `text` and the one with the cursor at UTF-16 offset `cursor`.
pub fn lit(text: &str, cursor: usize) -> Lit {
    let found = paragraphs(text);
    let lit = paragraph_at(&found, char_offset(text, cursor));
    let paragraphs = found.into_iter().map(|(s, e)| (utf16_offset(text, s), utf16_offset(text, e))).collect();
    Lit { paragraphs, lit }
}

/// Where the cursor goes to reach the next or previous paragraph: its start, in UTF-16 units.
pub fn jump(text: &str, cursor: usize, forward: bool) -> Option<usize> {
    let found = paragraphs(text);
    let target = jump_target(&found, char_offset(text, cursor), forward)?;
    Some(utf16_offset(text, found[target].0))
}

#[cfg(test)]
mod tests {
    use super::*;

    // The original's own tests (notes.rs), kept as the owner of what a paragraph is.
    #[test]
    fn paragraphs_are_runs_of_lines_between_blank_ones() {
        let script = "Het veld is weg.\nEven uitleggen waarom.\n\n  \nVroeger wél.\n";
        let found = paragraphs(script);
        assert_eq!(found, vec![(0, 39), (44, 56)]);
        let chars: Vec<char> = script.chars().collect();
        let text = |(start, end): (usize, usize)| chars[start..end].iter().collect::<String>();
        assert_eq!(text(found[0]), "Het veld is weg.\nEven uitleggen waarom.");
        assert_eq!(text(found[1]), "Vroeger wél.");
        assert!(paragraphs("\n \n").is_empty());
    }

    #[test]
    fn the_cursor_in_a_blank_line_belongs_to_the_next_paragraph() {
        let found = paragraphs("Een.\n\nTwee.\n\nDrie.");
        assert_eq!(paragraph_at(&found, 0), Some(0));
        assert_eq!(paragraph_at(&found, 4), Some(0));
        assert_eq!(paragraph_at(&found, 5), Some(1));
        assert_eq!(paragraph_at(&found, 99), Some(2));
        assert_eq!(paragraph_at(&[], 3), None);
    }

    #[test]
    fn next_and_previous_stop_at_the_ends() {
        let text = "Um.\n\nDois.\n\nTrês.";
        assert_eq!(jump(text, 0, true), Some(5));
        assert_eq!(jump(text, 5, true), Some(12));
        assert_eq!(jump(text, 12, true), Some(12));
        assert_eq!(jump(text, 12, false), Some(5));
        assert_eq!(jump(text, 0, false), Some(0));
        assert_eq!(jump("\n\n", 0, true), None);
    }

    #[test]
    fn offsets_are_in_utf16_units_for_text_with_emoji() {
        // The emoji is one char and two UTF-16 units; "Dois." starts at char 6, unit 7.
        let text = "Um 🎙.\n\nDois.";
        let state = lit(text, 8);
        assert_eq!(state.paragraphs, vec![(0, 6), (8, 13)]);
        assert_eq!(state.lit, Some(1));
        assert_eq!(jump(text, 0, true), Some(8));
        // A cursor between the two halves of the emoji is still in its paragraph.
        assert_eq!(lit(text, 4).lit, Some(0));
    }
}
