//! Transcription after the meeting, the part that is not a speech model: which stretches of each track
//! have sound, who spoke them, which lines are echo or hallucination, paragraphs and `transcript.md`.
//! Port of the original recorder's transcribe.rs. The speech engines (whisper.cpp, Apple's SpeechAnalyzer,
//! Parakeet) and the speaker model run in Swift; they get the audio of a side from a `Job` and hand back
//! words with times, and the job turns those into the lines of the transcript.
//!
//! Each side of a call goes through the engine on its own, over the stretches with sound only (glued with
//! short pauses), because engines invent text in long silences and follow one voice at a time. The side of
//! a line is its track; your mic's echo of the other side is dropped by a level check, by a voice that only
//! speaks while the computer plays, and by repeated words.

use crate::diarize::{self, Turn};
use crate::languages;
use crate::manifest::{DEFAULT_REMOTE, DEFAULT_YOU};
use serde::{Deserialize, Serialize};

pub const WHISPER_RATE: usize = 16_000;

/// A finished line of the transcript.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Segment {
    pub start_ms: i64,
    pub end_ms: i64,
    pub speaker: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Transcript {
    pub segments: Vec<Segment>,
    /// The language used or detected, as a code.
    pub language: String,
    pub duration_secs: i64,
}

/// A word with its times in the glued buffer of a side, and how sure the engine was that its segment held
/// speech at all (0 for engines that give no such figure).
#[derive(Debug, Clone, Deserialize)]
pub struct Word {
    pub text: String,
    pub start_ms: i64,
    pub end_ms: i64,
    #[serde(default)]
    pub no_speech: f32,
    /// Index of the engine's own segment the word came from.
    #[serde(default)]
    pub segment: usize,
}

fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt()
}

fn ms_to_sample(ms: i64) -> usize {
    ms.max(0) as usize * WHISPER_RATE / 1000
}

fn sample_to_ms(sample: usize) -> i64 {
    (sample * 1000 / WHISPER_RATE) as i64
}

/// Below about -50 dBFS there is no speech to find, only hallucinations.
fn is_silent(samples: &[f32]) -> bool {
    samples.iter().fold(0.0f32, |m, s| m.max(s.abs())) < 0.003
}

/// How loud a track is while something is said: the 95th percentile of its
/// 30 ms frame levels, so pauses do not drag it down.
fn active_level(samples: &[f32]) -> f32 {
    let mut levels: Vec<f32> = samples.chunks(WHISPER_RATE * 30 / 1000).map(rms).collect();
    if levels.is_empty() {
        return 0.0;
    }
    levels.sort_by(f32::total_cmp);
    levels[levels.len() * 95 / 100]
}

/// Leaves everything below 0.8 alone and bends what is above it towards 1.0.
fn soft_clip(x: f32) -> f32 {
    const KNEE: f32 = 0.8;
    if x.abs() <= KNEE {
        x
    } else {
        x.signum() * (KNEE + (1.0 - KNEE) * ((x.abs() - KNEE) / (1.0 - KNEE)).tanh())
    }
}

/// Mixes the two tracks for whisper. Each is brought to a similar speaking
/// level first, so a quiet mic is not drowned by loud computer audio; a track
/// that is only noise is left as it is rather than boosted.
fn mix(mic: &[f32], computer: &[f32]) -> Vec<f32> {
    const TARGET: f32 = 0.1;
    let gain = |track: &[f32]| {
        let level = active_level(track);
        if is_silent(track) || level < 0.003 {
            1.0
        } else {
            (TARGET / level).clamp(0.25, 8.0)
        }
    };
    let (mic_gain, computer_gain) = (gain(mic), gain(computer));
    (0..mic.len().max(computer.len()))
        .map(|i| {
            let m = mic.get(i).copied().unwrap_or(0.0) * mic_gain;
            let c = computer.get(i).copied().unwrap_or(0.0) * computer_gain;
            soft_clip(m + c)
        })
        .collect()
}

/// Who speaks when: one side of a recording (its own track, so its own
/// speaker, split further when several voices share it), or the voices found
/// in a single imported file.
/// Who speaks when: one side of a recording (its own track, so its own
/// speaker, split further when several voices share it), or the voices found
/// in a single imported file.
#[derive(Clone)]
enum Speakers {
    /// Everything on this track is `label`; with turns, `label 1`, `label 2`, ...
    Side(&'static str, Vec<Turn>),
    Turns(Vec<Turn>),
}

impl Speakers {
    fn speaker(&self, start_ms: i64, end_ms: i64) -> String {
        match self {
            Speakers::Side(label, turns) if turns.is_empty() => (*label).to_owned(),
            Speakers::Side(label, turns) => format!(
                "{label} {}",
                diarize::speaker_at(turns, start_ms, end_ms) + 1
            ),
            Speakers::Turns(turns) => {
                format!(
                    "Speaker {}",
                    diarize::speaker_at(turns, start_ms, end_ms) + 1
                )
            }
        }
    }

    /// Where `speaker` starts talking near `around_ms`, if that can be told
    /// more precisely than whisper's word times.
    fn takeover_ms(&self, speaker: &str, around_ms: i64) -> Option<i64> {
        let (turns, prefix) = match self {
            Speakers::Side(label, turns) => (turns, format!("{label} ")),
            Speakers::Turns(turns) => (turns, "Speaker ".to_owned()),
        };
        let index = speaker.strip_prefix(&prefix)?.parse::<usize>().ok()?;
        diarize::turn_start_near(turns, index.checked_sub(1)?, around_ms)
    }

    /// With diarization a whisper segment can hold two voices without a
    /// sentence end between them, so a line is also cut at a pause where the
    /// speaker changes. Never inside a run of words: a sentence stays whole.
    fn cuts_at_pauses(&self) -> bool {
        match self {
            Speakers::Side(_, turns) => !turns.is_empty(),
            Speakers::Turns(_) => true,
        }
    }
}

/// A stretch with sound in it, in samples of the mix.
#[derive(Debug, Clone, Copy)]
struct Region {
    /// Where the region starts, including some padding before the sound.
    start: usize,
    /// Where the sound itself starts.
    onset: usize,
    end: usize,
}

const FRAME: usize = WHISPER_RATE * 30 / 1000;

/// Frames of `track` with sound in them: above four times its own noise
/// floor. The other side, imports and the echo check keep this fixed bar;
/// only your mic gets `adaptive_frames` (#27).
fn active_frames(track: &[f32], frames: usize) -> Vec<bool> {
    let energies: Vec<f32> = track.chunks(FRAME).map(rms).collect();
    let mut active = vec![false; frames];
    if energies.is_empty() {
        return active;
    }
    let mut sorted = energies.clone();
    sorted.sort_by(f32::total_cmp);
    let floor = sorted[sorted.len() / 10];
    let threshold = (floor * 4.0).max(0.002);
    for (i, energy) in energies.iter().enumerate().take(frames) {
        if *energy >= threshold {
            active[i] = true;
        }
    }
    active
}

/// Frames of `track` with sound in them: above its own noise floor by a
/// third of the way up to its speech level, between 3 dB and 12 dB (four
/// times). A clean track keeps the 12 dB; on a noisy mic, where speech stands
/// only 10 to 15 dB over the floor, a fixed 12 dB dropped most of the speech
/// (#27; the bench's `noisy-mic`).
fn adaptive_frames(track: &[f32], frames: usize) -> Vec<bool> {
    let energies: Vec<f32> = track.chunks(FRAME).map(rms).collect();
    let mut active = vec![false; frames];
    if energies.is_empty() {
        return active;
    }
    let mut sorted = energies.clone();
    sorted.sort_by(f32::total_cmp);
    let floor = sorted[sorted.len() / 10];
    let speech = sorted[(sorted.len() * 95 / 100).min(sorted.len() - 1)];
    let gap_db = 20.0 * (speech.max(1e-9) / floor.max(1e-9)).log10();
    let margin_db = (gap_db / 3.0).clamp(3.0, 12.0);
    let threshold = (floor * 10f32.powf(margin_db / 20.0)).max(0.002);
    for (i, energy) in energies.iter().enumerate().take(frames) {
        if *energy >= threshold {
            active[i] = true;
        }
    }
    active
}

/// Finds the parts with sound in them, by frame energy against the noise floor.
/// Generous padding keeps word edges intact.
fn speech_regions(tracks: &[&[f32]], len: usize) -> Vec<Region> {
    let frames = len.div_ceil(FRAME);
    // Each track gets its own threshold: steady sound on one side (music, a
    // fan, a noisy line) must not hide the speech on the other side.
    let mut active = vec![false; frames];
    for track in tracks {
        for (a, on) in active.iter_mut().zip(active_frames(track, frames)) {
            *a |= on;
        }
    }
    regions_from(&active, len)
}

/// The parts of the (levelled) mic with your own voice in them. Through
/// speakers the other side leaks into the mic, delayed a little and always
/// quieter than on its own track. A mic frame only counts when it is at least
/// half as loud as the loudest computer audio around it (echo trails behind),
/// and only in runs of a few frames, so the gaps between their words do not
/// let the echo through either.
fn own_speech_regions(mic: &[f32], computer: &[f32]) -> Vec<Region> {
    const AROUND: usize = 3;
    const RUN: usize = 3;
    let frames = mic.len().div_ceil(FRAME);
    let level = |t: &[f32]| -> Vec<f32> {
        (0..frames)
            .map(|i| rms(&t[(i * FRAME).min(t.len())..((i + 1) * FRAME).min(t.len())]))
            .collect()
    };
    let (own, other) = (level(mic), level(computer));
    let mut active = adaptive_frames(mic, frames);
    for (i, a) in active.iter_mut().enumerate() {
        let loudest = other[i.saturating_sub(AROUND)..(i + AROUND + 1).min(frames)]
            .iter()
            .fold(0.0f32, |m, v| m.max(*v));
        if own[i] * 2.0 < loudest {
            *a = false;
        }
    }
    // Drop runs shorter than RUN frames.
    let mut i = 0;
    while i < frames {
        if !active[i] {
            i += 1;
            continue;
        }
        let start = i;
        while i < frames && active[i] {
            i += 1;
        }
        if i - start < RUN {
            active[start..i].iter_mut().for_each(|a| *a = false);
        }
    }
    regions_from(&active, mic.len())
}

fn regions_from(active: &[bool], len: usize) -> Vec<Region> {
    const PAD: usize = WHISPER_RATE * 300 / 1000;
    const MERGE_GAP: usize = WHISPER_RATE * 800 / 1000;
    let mut regions: Vec<Region> = Vec::new();
    for (i, _) in active.iter().enumerate().filter(|(_, a)| **a) {
        let onset = i * FRAME;
        let start = onset.saturating_sub(PAD);
        let end = ((i + 1) * FRAME + PAD).min(len);
        match regions.last_mut() {
            Some(last) if start <= last.end + MERGE_GAP => last.end = last.end.max(end),
            _ => regions.push(Region { start, onset, end }),
        }
    }
    regions
}

/// The regions glued together with a pause in between, and where each one
/// starts in the glued buffer. Whisper invents text in long silences and
/// places timestamps badly after them, so it only gets the parts with sound;
/// the map puts every timestamp back on the real timeline.
struct Glued {
    samples: Vec<f32>,
    /// (offset in `samples`, region)
    map: Vec<(usize, Region)>,
}

impl Glued {
    fn new(mix: &[f32], regions: &[Region]) -> Self {
        // Long enough for whisper to start a new segment at every join.
        const GAP: usize = WHISPER_RATE * 700 / 1000;
        let total = regions.iter().map(|r| r.end - r.start).sum::<usize>()
            + regions.len().saturating_sub(1) * GAP;
        let mut samples = Vec::with_capacity(total);
        let mut map = Vec::with_capacity(regions.len());
        for region in regions {
            if !samples.is_empty() {
                samples.extend(std::iter::repeat_n(0.0, GAP));
            }
            map.push((samples.len(), *region));
            samples.extend_from_slice(&mix[region.start..region.end]);
        }
        Glued { samples, map }
    }

    /// A time in the glued buffer as (ms on the real timeline, region index).
    fn locate(&self, glued_ms: i64) -> (i64, usize) {
        locate(&self.map, glued_ms)
    }
}

fn locate(map: &[(usize, Region)], glued_ms: i64) -> (i64, usize) {
    let at = ms_to_sample(glued_ms);
    let index = map
        .iter()
        .rposition(|(offset, _)| *offset <= at)
        .unwrap_or(0);
    let Some((offset, region)) = map.get(index).copied() else {
        return (glued_ms, 0);
    };
    let sample = region.start + (at - offset.min(at)).min(region.end - region.start);
    (sample_to_ms(sample), index)
}

// ---------------------------------------------------------------------------
// Model
/// The sentences of both sides in the order they were said, joined into
/// paragraphs per speaker. A sentence of yours that repeats what the other
/// side said at the same moment is their voice leaking into your mic, and goes.
fn interleave(mut sentences: Vec<Segment>) -> Vec<Segment> {
    let is_local = |speaker: &str| {
        side_of(speaker).is_some_and(|(side, _)| side == DEFAULT_YOU)
    };
    sentences.sort_by_key(|s| s.start_ms);
    let words = |text: &str| -> Vec<String> {
        text.split_whitespace()
            .map(|w| {
                w.trim_matches(|c: char| !c.is_alphanumeric())
                    .to_lowercase()
            })
            .filter(|w| !w.is_empty())
            .collect()
    };
    let trigrams = |w: &[String]| -> Vec<String> { w.windows(3).map(|t| t.join(" ")).collect() };
    let is_echo = |mine: &Segment| {
        let own_words = words(&mine.text);
        let near: Vec<Vec<String>> = sentences
            .iter()
            .filter(|s| {
                !is_local(&s.speaker)
                    && s.start_ms < mine.end_ms + 2000
                    && mine.start_ms < s.end_ms + 2000
            })
            .map(|s| words(&s.text))
            .collect();
        let own = trigrams(&own_words);
        if own.is_empty() {
            // A few words: an echo when they come back word for word.
            return !own_words.is_empty()
                && near.iter().any(|theirs| {
                    theirs
                        .windows(own_words.len())
                        .any(|w| w == own_words.as_slice())
                });
        }
        let theirs: std::collections::HashSet<String> =
            near.iter().flat_map(|w| trigrams(w)).collect();
        own.iter().filter(|t| theirs.contains(*t)).count() * 2 >= own.len()
    };
    let keep: Vec<bool> = sentences
        .iter()
        .map(|s| !is_local(&s.speaker) || !is_echo(s))
        .collect();
    let mut out: Vec<Segment> = Vec::new();
    for (sentence, keep) in sentences.into_iter().zip(keep) {
        if !keep {
            continue;
        }
        match out.last_mut() {
            Some(last)
                if last.speaker == sentence.speaker
                    && (sentence.start_ms - last.end_ms < PARAGRAPH_PAUSE_MS
                        || !ends_sentence(&last.text))
                    && sentence.end_ms - last.start_ms < PARAGRAPH_MAX_MS =>
            {
                last.text.push(' ');
                last.text.push_str(&sentence.text);
                last.end_ms = last.end_ms.max(sentence.end_ms);
            }
            _ => out.push(sentence),
        }
    }
    out
}

/// Splits the voices found on the mic into real ones and echo. Through
/// speakers the other side reaches the mic, and when it is loud enough to pass
/// `own_speech_regions` the diarization hears it as one more person in the
/// room. Such a voice only speaks while the computer audio does: a voice with
/// most of its speech (60% or more) over computer audio is echo, as long as
/// another voice on the mic mostly speaks on its own (under 40%), so that a
/// call over steady music never loses you. Returns the turns of the real
/// voices, renumbered (empty when one is left), and all turns with speaker 0
/// for a real voice and 1 for echo (empty when there is no echo).
fn split_echo(
    turns: Vec<Turn>,
    computer_active: &[bool],
) -> (Vec<Turn>, Vec<Turn>) {
    let mut spoken = std::collections::BTreeMap::<usize, (i64, i64)>::new();
    for turn in &turns {
        let first = ms_to_sample(turn.start_ms) / FRAME;
        let last = ms_to_sample(turn.end_ms).div_ceil(FRAME);
        let (all, over) = spoken.entry(turn.speaker).or_default();
        for frame in first..last {
            *all += 1;
            *over += i64::from(computer_active.get(frame).copied().unwrap_or(false));
        }
    }
    let share = |speaker: &usize| {
        spoken
            .get(speaker)
            .map_or(0.0, |(all, over)| *over as f64 / (*all).max(1) as f64)
    };
    let is_echo = |t: &Turn| share(&t.speaker) >= 0.6;
    if !spoken.keys().any(|s| share(s) < 0.4) || !turns.iter().any(is_echo) {
        return (turns, Vec::new());
    }
    let mask: Vec<Turn> = turns
        .iter()
        .map(|t| Turn {
            speaker: usize::from(is_echo(t)),
            ..t.clone()
        })
        .collect();
    let real: Vec<Turn> = turns.into_iter().filter(|t| !is_echo(t)).collect();
    let mut order: Vec<usize> = Vec::new();
    let real: Vec<Turn> = real
        .into_iter()
        .map(|t| {
            let speaker = order
                .iter()
                .position(|s| *s == t.speaker)
                .unwrap_or_else(|| {
                    order.push(t.speaker);
                    order.len() - 1
                });
            Turn { speaker, ..t }
        })
        .collect();
    (if order.len() < 2 { Vec::new() } else { real }, mask)
}

/// Whether a line falls where the fixed bar of `active_frames` found sound
/// too, so the lowered bar did not add it.
fn loud_enough(loud: &[bool], start_ms: i64, end_ms: i64) -> bool {
    let (first, last) = (
        ms_to_sample(start_ms) / FRAME,
        ms_to_sample(end_ms).div_ceil(FRAME),
    );
    loud.get(first..last.min(loud.len()))
        .is_some_and(|f| f.iter().any(|a| *a))
}

/// Whether a line of yours falls where the speaker model heard a voice on
/// your mic. On a mic with no speech the silence gate lets some noise
/// through, and whisper makes lines up from it; there the speaker model
/// hears no voice. Kept when the model couldn't tell (None), with a second
/// of slack at either end.
fn voice_heard(heard: Option<&[Turn]>, start_ms: i64, end_ms: i64) -> bool {
    const SLACK: i64 = 1000;
    heard.is_none_or(|turns| {
        turns
            .iter()
            .any(|t| t.start_ms < end_ms + SLACK && t.end_ms > start_ms - SLACK)
    })
}


/// A pause longer than this starts a new paragraph, even for the same speaker.
const PARAGRAPH_PAUSE_MS: i64 = 3000;
/// Very long turns are still split, so a line stays a useful place to jump to.
const PARAGRAPH_MAX_MS: i64 = 90_000;

/// Groups the words into the lines of the transcript: a new line where the
/// speaker changes, where a sentence ends on another speaker, and at every
/// stretch of silence. Timestamps are put back on the real timeline.
fn phrases(
    words: &[Word],
    glued: &Glued,
    speakers: &Speakers,
    mixed: &[f32],
    paragraphs: bool,
) -> Vec<Segment> {
    struct Phrase {
        words: Vec<String>,
        start_ms: i64,
        end_ms: i64,
        region: usize,
        no_speech: f32,
        segment: usize,
    }

    // A stock phrase is only suspicious when whisper heard nothing else around it.
    let mut per_segment = std::collections::HashMap::<usize, usize>::new();
    for word in words {
        *per_segment.entry(word.segment).or_default() += 1;
    }

    // First cut at sentence ends and region changes, so each piece has one voice.
    let mut pieces: Vec<Phrase> = Vec::new();
    for word in words {
        let (start, region) = glued.locate(word.start_ms);
        let (end, _) = glued.locate(word.end_ms.max(word.start_ms));
        let sentence_ended = pieces
            .last()
            .is_some_and(|p| p.words.last().is_some_and(|w| ends_sentence(w)));
        let turn_at_pause = speakers.cuts_at_pauses()
            && pieces.last().is_some_and(|p| {
                start - p.end_ms >= 250
                    && speakers.speaker(p.start_ms, p.end_ms)
                        != speakers.speaker(start, end.max(start))
            });
        match pieces.last_mut() {
            Some(p)
                if p.region == region
                    && p.segment == word.segment
                    && !sentence_ended
                    && !turn_at_pause =>
            {
                p.words.push(word.text.clone());
                p.end_ms = end.max(p.end_ms);
                p.no_speech = p.no_speech.max(word.no_speech);
            }
            _ => pieces.push(Phrase {
                words: vec![word.text.clone()],
                start_ms: start,
                end_ms: end.max(start),
                region,
                no_speech: word.no_speech,
                segment: word.segment,
            }),
        }
    }

    // The first words of a stretch of sound begin where the sound does; whisper
    // tends to put them at the start of the padding instead.
    let mut previous_region = usize::MAX;
    for piece in &mut pieces {
        if let Some((_, region)) = glued.map.get(piece.region).filter(|_| piece.region != previous_region) {
            let onset = sample_to_ms(region.onset);
            if (piece.start_ms - onset).abs() < 1500 {
                let shift = onset - piece.start_ms;
                piece.start_ms = onset;
                piece.end_ms += shift.max(0);
            }
        }
        previous_region = piece.region;
        // Token times can collapse to nothing; about 250 ms a word is a floor.
        let floor = piece.start_ms + 250 * piece.words.len() as i64;
        piece.end_ms = piece.end_ms.max(floor);
    }

    // A sentence is never split between speakers: a piece that stops without
    // a sentence end is joined to the next one when that follows within a
    // short pause, and the speaker is then chosen for the sentence as a whole.
    let mut sentences: Vec<Phrase> = Vec::new();
    for piece in pieces {
        match sentences.last_mut() {
            Some(previous)
                if !ends_sentence(previous.words.last().map_or("", String::as_str))
                    && piece.start_ms - previous.end_ms < 3000 =>
            {
                previous.words.extend(piece.words);
                previous.end_ms = piece.end_ms.max(previous.end_ms);
                previous.no_speech = previous.no_speech.max(piece.no_speech);
            }
            _ => sentences.push(piece),
        }
    }
    let pieces = sentences;

    // Who said it, then glue neighbours by the same speaker back together.
    let mut segments: Vec<Segment> = Vec::new();
    for piece in pieces {
        let text = piece.words.join(" ");
        let whole = per_segment.get(&piece.segment) == Some(&piece.words.len());
        if is_noise_marker(&text) || is_hallucination(&text, &piece, whole, mixed) {
            continue;
        }
        // The whole piece goes to the speaker it overlaps most.
        let speaker = speakers.speaker(piece.start_ms, piece.end_ms);
        // A new speaker starts where their voice takes over, not where whisper
        // guessed; keep the order of lines intact.
        let mut piece = piece;
        let changed = segments.last().is_none_or(|last| last.speaker != speaker);
        if let Some(start) = speakers.takeover_ms(&speaker, piece.start_ms).filter(|_| changed) {
            let floor = segments.last().map_or(0, |last| last.start_ms + 1);
            piece.start_ms = start.max(floor);
            piece.end_ms = piece.end_ms.max(piece.start_ms + 1);
        }
        // One paragraph per turn: short pauses ("So... Okay. Then...") stay
        // together, a long pause or a very long turn starts a new paragraph.
        match segments.last_mut() {
            Some(last)
                if paragraphs
                    && last.speaker == speaker
                    && (piece.start_ms - last.end_ms < PARAGRAPH_PAUSE_MS
                        || !ends_sentence(&last.text))
                    && piece.end_ms - last.start_ms < PARAGRAPH_MAX_MS =>
            {
                last.text.push(' ');
                last.text.push_str(&text);
                last.end_ms = piece.end_ms;
            }
            _ => segments.push(Segment {
                start_ms: piece.start_ms,
                end_ms: piece.end_ms,
                speaker,
                text,
            }),
        }
    }

    fn is_hallucination(text: &str, piece: &Phrase, whole: bool, mixed: &[f32]) -> bool {
        let span = &mixed[ms_to_sample(piece.start_ms).min(mixed.len())
            ..ms_to_sample(piece.end_ms).min(mixed.len())];
        let level = rms(span);
        if level < 0.004 || piece.no_speech > 0.85 {
            return true; // whisper talking over silence
        }
        // The things whisper says when it hears nothing, from its subtitle diet.
        whole && is_stock_phrase(text) && (piece.no_speech > 0.3 || level < 0.02)
    }

    segments
}

/// Whether `text` ends a sentence: a full stop, question or exclamation mark,
/// possibly followed by a closing quote or bracket.
fn ends_sentence(text: &str) -> bool {
    text.trim_end()
        .trim_end_matches(['"', '\'', ')', '\u{201d}', '\u{2019}'])
        .ends_with(['.', '?', '!', '\u{2026}'])
}

/// "Thank you.", "Bye.", "Thanks for watching!" and friends: what whisper
/// produces for silence or noise, learned from subtitles.
fn is_stock_phrase(text: &str) -> bool {
    const STOCK: &[&str] = &[
        "thank you",
        "thank you very much",
        "thanks",
        "thanks for watching",
        "thank you for watching",
        "bye",
        "bye bye",
        "you",
        "okay",
        "so",
        "subtitles by the amaraorg community",
        "subtitles by",
        "please subscribe",
        "dank je",
        "dank je wel",
        "bedankt",
        "bedankt voor het kijken",
        "ondertiteling",
        "ondertiteld door",
        "tot de volgende keer",
        "vielen dank",
        "untertitel im auftrag des zdf",
        "merci",
    ];
    let normalized: String = text
        .to_lowercase()
        .chars()
        .filter(|c| c.is_alphanumeric() || c.is_whitespace())
        .collect();
    let normalized = normalized.split_whitespace().collect::<Vec<_>>().join(" ");
    STOCK.contains(&normalized.as_str()) || normalized.starts_with("subtitles by")
}

/// "[BLANK_AUDIO]", "(music)", "*applause*" and friends.
fn is_noise_marker(text: &str) -> bool {
    let t = text.trim();
    let wrapped = |open: char, close: char| t.starts_with(open) && t.ends_with(close);
    wrapped('[', ']')
        || wrapped('(', ')')
        || wrapped('*', '*')
        || t.chars().all(|c| !c.is_alphanumeric())
}

// ---------------------------------------------------------------------------
// Output

/// The side of a recording a label belongs to, and its number on that side: ("You", 2) for "You 2",
/// ("Remote", 0) for plain "Remote".
pub fn side_of(label: &str) -> Option<(&'static str, usize)> {
    for side in [DEFAULT_YOU, DEFAULT_REMOTE] {
        if label == side {
            return Some((side, 0));
        }
        if let Some(n) = label.strip_prefix(side).and_then(|rest| rest.strip_prefix(' ')).and_then(|n| n.parse::<usize>().ok()) {
            return Some((side, n));
        }
    }
    None
}

/// Which side of the meeting a `Side` of a job is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SideKind {
    You,
    Remote,
    /// An imported file: one track, voices told apart by the speaker model only.
    Imported,
}

pub struct Side {
    pub kind: SideKind,
    track: Vec<f32>,
    /// The untouched imported track, which the speaker model hears instead of the levelled one.
    raw: Option<Vec<f32>>,
    regions: Vec<Region>,
    speakers: Speakers,
    glued: Glued,
    /// Turns of the mic with speaker 0 for a real voice and 1 for echo; empty when there is no echo.
    echo: Vec<Turn>,
}

impl Side {
    fn new(kind: SideKind, track: Vec<f32>, regions: Vec<Region>, raw: Option<Vec<f32>>) -> Side {
        let glued = Glued::new(&track, &regions);
        let speakers = match kind {
            SideKind::You => Speakers::Side(DEFAULT_YOU, Vec::new()),
            SideKind::Remote => Speakers::Side(DEFAULT_REMOTE, Vec::new()),
            SideKind::Imported => Speakers::Turns(Vec::new()),
        };
        Side { kind, track, raw, regions, speakers, glued, echo: Vec::new() }
    }

    fn sound(&self) -> usize {
        self.regions.iter().map(|r| r.end - r.start).sum()
    }
}

/// One transcription in progress, from the loaded tracks to the lines of the transcript.
pub struct Job {
    pub sides: Vec<Side>,
    /// Frames of the mic that pass the fixed bar, which the lowered bar of `own_speech_regions` must not add to.
    loud: Vec<bool>,
    computer_active: Vec<bool>,
    /// Where the speaker model heard any voice on the mic; None when it could not tell.
    heard: Option<Vec<Turn>>,
    duration_secs: i64,
    lines: Vec<Segment>,
}

impl Job {
    /// A recording of a call: the mic and the computer audio, 16 kHz mono each.
    pub fn call(mic: &[f32], computer: &[f32]) -> Job {
        let duration_secs = (mic.len().max(computer.len()) / WHISPER_RATE) as i64;
        let mut job = Job { sides: Vec::new(), loud: Vec::new(), computer_active: Vec::new(), heard: None, duration_secs, lines: Vec::new() };
        if is_silent(mic) && is_silent(computer) {
            return job;
        }
        // Each side is levelled on its own: a quiet mic is not drowned by loud computer audio.
        let (mic, computer) = (mix(mic, &[]), mix(computer, &[]));
        let mic_regions = own_speech_regions(&mic, &computer);
        let computer_regions = speech_regions(&[&computer], computer.len());
        if mic_regions.is_empty() && computer_regions.is_empty() {
            return job;
        }
        job.loud = active_frames(&mic, mic.len().div_ceil(FRAME));
        job.computer_active = active_frames(&computer, computer.len().div_ceil(FRAME));
        job.sides.push(Side::new(SideKind::You, mic, mic_regions, None));
        job.sides.push(Side::new(SideKind::Remote, computer, computer_regions, None));
        job
    }

    /// One imported file, 16 kHz mono.
    pub fn imported(track: &[f32]) -> Job {
        let duration_secs = (track.len() / WHISPER_RATE) as i64;
        let mut job = Job { sides: Vec::new(), loud: Vec::new(), computer_active: Vec::new(), heard: None, duration_secs, lines: Vec::new() };
        if is_silent(track) {
            return job;
        }
        let level = mix(track, &[]);
        let regions = speech_regions(&[track], level.len());
        if regions.is_empty() {
            return job;
        }
        job.sides.push(Side::new(SideKind::Imported, level, regions, Some(track.to_vec())));
        job
    }

    /// Nothing to transcribe: silence, or no stretch with sound in it.
    pub fn is_empty(&self) -> bool {
        self.sides.iter().all(|s| s.regions.is_empty())
    }

    pub fn duration_secs(&self) -> i64 {
        self.duration_secs
    }

    /// The sides that have sound, the one with the most first: with "auto" its language counts for both.
    pub fn order(&self) -> Vec<usize> {
        let mut order: Vec<usize> = (0..self.sides.len()).filter(|i| !self.sides[*i].regions.is_empty()).collect();
        order.sort_by_key(|i| std::cmp::Reverse(self.sides[*i].sound()));
        order
    }

    /// The share of all sound that is on each side, in the order of `sides`.
    pub fn shares(&self) -> Vec<f64> {
        let total = self.sides.iter().map(Side::sound).sum::<usize>().max(1) as f64;
        self.sides.iter().map(|s| s.sound() as f64 / total).collect()
    }

    /// Sample count of what the speaker model hears on `side`, without allocating a copy.
    pub fn voice_audio_len(&self, side: usize) -> usize {
        let s = &self.sides[side];
        match s.kind {
            SideKind::You | SideKind::Remote => s.track.len(),
            SideKind::Imported => s.raw.as_ref().map_or(0, Vec::len),
        }
    }

    /// Writes what the speaker model hears on `side` directly into `dst` and returns the full length.
    /// On the mic only your own stretches count, so the other side leaking in is not taken for a person
    /// in the room; the computer audio is heard whole.
    pub fn copy_voice_audio(&self, side: usize, dst: &mut [f32]) -> usize {
        let s = &self.sides[side];
        let total = self.voice_audio_len(side);
        let n = total.min(dst.len());
        match s.kind {
            SideKind::You => {
                dst[..n].fill(0.0);
                for region in &s.regions {
                    let start = region.start.min(n);
                    let end = region.end.min(n);
                    if start < end {
                        dst[start..end].copy_from_slice(&s.track[start..end]);
                    }
                }
            }
            SideKind::Remote => dst[..n].copy_from_slice(&s.track[..n]),
            SideKind::Imported => {
                if let Some(raw) = s.raw.as_deref() {
                    dst[..n].copy_from_slice(&raw[..n]);
                }
            }
        }
        total
    }

    /// What the speaker model hears of a side.
    pub fn voice_audio(&self, side: usize) -> Vec<f32> {
        let mut out = vec![0.0; self.voice_audio_len(side)];
        self.copy_voice_audio(side, &mut out);
        out
    }

    /// Whether the speaker model has anything to hear on a side: a silent track has no voices.
    pub fn has_voice_audio(&self, side: usize) -> bool {
        let s = &self.sides[side];
        match s.kind {
            SideKind::You => s.regions.iter().any(|r| !is_silent(&s.track[r.start..r.end])),
            SideKind::Remote => !is_silent(&s.track),
            SideKind::Imported => s.raw.as_deref().is_some_and(|raw| !is_silent(raw)),
        }
    }

    /// Takes what the speaker model found on a side: `raw` is (start ms, end ms, speaker id), None when the
    /// model failed. A missing speaker model is no reason to fail the transcript; the side then stays one
    /// speaker. `speakers` fixes the number of people of an imported file (Some(1) skips the model).
    pub fn set_voices(&mut self, side: usize, raw: Option<Vec<(i64, i64, i32)>>, speakers: Option<usize>) {
        let kind = self.sides[side].kind;
        if kind == SideKind::Imported {
            let turns = match (speakers, raw) {
                (Some(1), _) | (_, None) => diarize::single(self.duration_secs * 1000),
                (n, Some(raw)) => diarize::finish(raw, n),
            };
            self.sides[side].speakers = Speakers::Turns(turns);
            // The untouched imported track is only read by the speaker model; drop it before speech recognition loads.
            self.sides[side].raw = None;
            return;
        }
        let (local, heard) = match raw {
            Some(raw) => {
                let turns = diarize::finish(raw, None);
                if turns.iter().any(|t| t.speaker > 0) {
                    (turns.clone(), Some(turns))
                } else {
                    (Vec::new(), Some(turns))
                }
            }
            None => (Vec::new(), None),
        };
        if kind == SideKind::You {
            // Echo that got past the level check can still come out as a voice of its own.
            let (local, echo) = split_echo(local, &self.computer_active);
            self.heard = heard;
            self.sides[side].speakers = Speakers::Side(DEFAULT_YOU, local);
            self.sides[side].echo = echo;
        } else {
            self.sides[side].speakers = Speakers::Side(DEFAULT_REMOTE, local);
        }
    }

    /// The glued audio of a side: only the stretches with sound, with a pause between, for the engine.
    pub fn glued_audio(&self, side: usize) -> &[f32] {
        &self.sides[side].glued.samples
    }

    /// "Speaker: text" for a line the engine just produced, with glued-buffer times; None for a noise marker.
    pub fn live_line(&self, side: usize, glued_start_ms: i64, glued_end_ms: i64, text: &str) -> Option<String> {
        let text = text.trim();
        if text.is_empty() || is_noise_marker(text) {
            return None;
        }
        let s = &self.sides[side];
        let (start, _) = locate(&s.glued.map, glued_start_ms);
        let (end, _) = locate(&s.glued.map, glued_end_ms);
        Some(format!("{}: {text}", s.speakers.speaker(start, end)))
    }

    /// Turns the words of one side's pass into lines and keeps them for `finish`.
    pub fn add_words(&mut self, side: usize, words: &[Word]) {
        let kept: Vec<Segment> = {
            let s = &self.sides[side];
            let paragraphs = s.kind == SideKind::Imported;
            let mine = s.kind == SideKind::You;
            let lines = phrases(words, &s.glued, &s.speakers, &s.track, paragraphs);
            lines
                .into_iter()
                .filter(|l| s.echo.is_empty() || diarize::speaker_at(&s.echo, l.start_ms, l.end_ms) == 0)
                .filter(|l| !mine || loud_enough(&self.loud, l.start_ms, l.end_ms) || voice_heard(self.heard.as_deref(), l.start_ms, l.end_ms))
                .collect()
        };
        self.lines.extend(kept);
        // Once a side's words are mapped to segments, its PCM buffers are never read again.
        let s = &mut self.sides[side];
        s.track = Vec::new();
        s.raw = None;
        s.glued.samples = Vec::new();
        s.glued.map = Vec::new();
    }

    /// The transcript: both sides in the order they spoke, as paragraphs per speaker. `language` is the
    /// code used or detected, or "auto" when nobody could tell.
    pub fn finish(&mut self, language: &str) -> Transcript {
        let segments = if self.sides.iter().any(|s| s.kind == SideKind::Imported) {
            std::mem::take(&mut self.lines)
        } else {
            interleave(std::mem::take(&mut self.lines))
        };
        let language = if language.is_empty() || language == "auto" { "unknown" } else { language };
        Transcript { segments, language: language.to_owned(), duration_secs: self.duration_secs }
    }
}

// ---------------------------------------------------------------------------
// Output

fn clock(ms: i64) -> String {
    let secs = ms / 1000;
    let (h, m, s) = (secs / 3600, secs / 60 % 60, secs % 60);
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m:02}:{s:02}")
    }
}

/// `transcript.md` exactly as the original writes it.
pub fn to_markdown(title: &str, date: &str, transcript: &Transcript) -> String {
    let mut out = format!("# {title}\n\n");
    out += &format!("- **Date:** {date}\n");
    out += &format!("- **Duration:** {}\n", clock(transcript.duration_secs * 1000));
    out += &format!("- **Language:** {}\n\n", languages::name(&transcript.language));
    out += "## Transcript\n\n";
    if transcript.segments.is_empty() {
        out += "_No speech was recognized._\n";
    }
    for segment in &transcript.segments {
        out += &format!("**[{}] {}:** {}\n\n", clock(segment.start_ms), segment.speaker, segment.text);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    fn line(start_ms: i64, speaker: &str, text: &str) -> Segment {
        Segment {
            start_ms,
            end_ms: start_ms + 2000,
            speaker: speaker.into(),
            text: text.into(),
        }
    }

    /// A track of 30 ms frames at the given RMS levels.
    fn frames_at(levels: &[f32]) -> Vec<f32> {
        levels
            .iter()
            .flat_map(|level| (0..FRAME).map(move |i| if i % 2 == 0 { *level } else { -*level }))
            .collect()
    }
    /// The format of the original's `transcript.md`, which other tools read: bold time and speaker, an hour only past one.
    #[test]
    fn the_markdown_is_the_originals() {
        let transcript = Transcript {
            segments: vec![line(0, "You", "Hello."), line(3_725_000, "Remote 1", "Hi there.")],
            language: "pt".into(),
            duration_secs: 3_800,
        };
        let expected = "# Weekly\n\n- **Date:** 2026-12-12 10:00\n- **Duration:** 1:03:20\n- **Language:** Portuguese\n\n## Transcript\n\n**[00:00] You:** Hello.\n\n**[1:02:05] Remote 1:** Hi there.\n\n";
        assert_eq!(to_markdown("Weekly", "2026-12-12 10:00", &transcript), expected);
    }

    #[test]
    fn an_empty_transcript_says_so() {
        let transcript = Transcript { segments: vec![], language: "en".into(), duration_secs: 5 };
        assert!(to_markdown("A", "d", &transcript).ends_with("## Transcript\n\n_No speech was recognized._\n"));
    }

    #[test]
    fn speech_close_to_a_noisy_floor_still_counts() {
        // A noisy mic: floor at 0.025 (-32 dBFS), speech at 0.06 (-24 dBFS),
        // 7.6 dB over it, under the fixed 12 dB.
        let mut levels = vec![0.025; 80];
        levels.extend(vec![0.06; 20]);
        let active = adaptive_frames(&frames_at(&levels), levels.len());
        assert!(active[..80].iter().all(|a| !a), "the noise stays out");
        assert!(active[80..].iter().all(|a| *a), "the speech is kept");
    }

    #[test]
    fn a_clean_track_keeps_the_full_margin() {
        // Floor at 0.001, speech at 0.1 (40 dB over): 12 dB, as before.
        let mut levels = vec![0.001; 80];
        levels.extend(vec![0.0035; 5]); // 10.9 dB over the floor: not sound
        levels.extend(vec![0.1; 15]);
        let active = adaptive_frames(&frames_at(&levels), levels.len());
        assert!(active[..85].iter().all(|a| !a));
        assert!(active[85..].iter().all(|a| *a));
    }

    #[test]
    fn both_sides_come_back_in_the_order_they_spoke() {
        let out = interleave(vec![
            line(0, "Remote", "Thanks, I can start with the release."),
            line(5000, "Remote", "So the beta went out on Monday."),
            line(2500, "You", "Sure, go ahead."),
        ]);
        let order: Vec<&str> = out.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(
            order,
            [
                "Thanks, I can start with the release.",
                "Sure, go ahead.",
                "So the beta went out on Monday."
            ]
        );
    }

    fn turn(start_ms: i64, end_ms: i64, speaker: usize) -> Turn {
        Turn {
            start_ms,
            end_ms,
            speaker,
        }
    }

    /// Computer audio in the given ms ranges, as frames.
    fn computer_audio(ranges: &[(i64, i64)]) -> Vec<bool> {
        (0..1000)
            .map(|f| {
                let ms = sample_to_ms(f * FRAME);
                ranges.iter().any(|(s, e)| (*s..*e).contains(&ms))
            })
            .collect()
    }

    #[test]
    fn a_voice_on_the_mic_that_only_speaks_with_the_other_side_is_echo() {
        // You speak on your own; the second voice always with the other side.
        let turns = vec![
            turn(0, 2000, 0),
            turn(2000, 4000, 1),
            turn(4000, 6000, 0),
            turn(6000, 8000, 1),
        ];
        let active = computer_audio(&[(2000, 4000), (6000, 8000)]);
        let (real, mask) = split_echo(turns, &active);
        // One voice left: the side is just "You".
        assert!(real.is_empty());
        let echo: Vec<usize> = mask.iter().map(|t| t.speaker).collect();
        assert_eq!(echo, vec![0, 1, 0, 1]);
    }

    #[test]
    fn two_people_sharing_the_mic_stay_two() {
        let turns = vec![turn(0, 2000, 0), turn(2000, 4000, 1), turn(4000, 6000, 0)];
        let active = computer_audio(&[(6000, 9000)]);
        let (real, mask) = split_echo(turns.clone(), &active);
        assert_eq!(real, turns);
        assert!(mask.is_empty());
    }

    #[test]
    fn steady_music_under_the_call_drops_no_one() {
        let turns = vec![turn(0, 2000, 0), turn(2000, 4000, 1)];
        let active = computer_audio(&[(0, 9000)]);
        let (real, mask) = split_echo(turns.clone(), &active);
        assert_eq!(real, turns);
        assert!(mask.is_empty());
    }

    #[test]
    fn the_other_side_leaking_into_the_mic_is_dropped() {
        let out = interleave(vec![
            line(
                0,
                "Remote 1",
                "The review is still pending after four days.",
            ),
            line(300, "You", "review is still pending after four"),
            line(9000, "Remote 1", "Sounds good."),
            line(9100, "You", "Sounds good."),
            // The same words much later are yours.
            line(30_000, "You", "The review is still pending, I see."),
        ]);
        let yours: Vec<&str> = out
            .iter()
            .filter(|s| s.speaker == "You")
            .map(|s| s.text.as_str())
            .collect();
        assert_eq!(yours, ["The review is still pending, I see."]);
    }

    #[test]
    fn lines_of_yours_need_a_voice_heard_on_the_mic() {
        let heard = vec![Turn {
            start_ms: 10_000,
            end_ms: 14_000,
            speaker: 0,
        }];
        assert!(voice_heard(Some(&heard), 11_000, 12_000));
        assert!(voice_heard(Some(&heard), 14_500, 16_000));
        assert!(!voice_heard(Some(&heard), 30_000, 32_000));
        assert!(!voice_heard(Some(&[]), 0, 1_000));
        assert!(voice_heard(None, 0, 1_000));
    }

    // Intent: keep app memory under 300 MB by copying diarization audio directly into caller buffers
    // without duplicate full-track clones while preserving mic masking and untouched imported audio.
    #[test]
    fn voice_audio_helpers_mask_mic_regions_and_preserve_remote_and_imported() {
        let mut mic_levels = vec![0.0; 20];
        mic_levels.extend(vec![0.12; 15]);
        mic_levels.extend(vec![0.0; 25]);
        let mut comp_levels = vec![0.0; 35];
        comp_levels.extend(vec![0.15; 20]);
        comp_levels.extend(vec![0.0; 5]);
        let mic = frames_at(&mic_levels);
        let comp = frames_at(&comp_levels);

        let call = Job::call(&mic, &comp);
        assert_eq!(call.voice_audio_len(0), mic.len());
        assert!(call.has_voice_audio(0));
        let mut mic_out = vec![-9.0f32; mic.len()];
        assert_eq!(call.copy_voice_audio(0, &mut mic_out), mic.len());
        // Outside the mic speech region (frames 20..35) the destination must be zeroed, not left as sentinel.
        assert!(mic_out[..FRAME * 5].iter().all(|&s| s == 0.0));
        assert!(mic_out[FRAME * 50..].iter().all(|&s| s == 0.0));
        assert!(mic_out[FRAME * 22..FRAME * 30].iter().any(|&s| s.abs() > 0.05));
        let mut partial = vec![-9.0f32; 100];
        assert_eq!(call.copy_voice_audio(0, &mut partial), mic.len());
        assert!(partial.iter().all(|&s| s == 0.0));

        assert_eq!(call.voice_audio_len(1), comp.len());
        assert!(call.has_voice_audio(1));
        let mut comp_out = vec![-9.0f32; comp.len()];
        assert_eq!(call.copy_voice_audio(1, &mut comp_out), comp.len());
        assert!(comp_out[..FRAME * 10].iter().all(|&s| s == 0.0));
        assert!(comp_out[FRAME * 38..FRAME * 50].iter().any(|&s| s.abs() > 0.05));

        // Imported audio for diarization must match the untouched input samples byte-for-byte.
        let imported = Job::imported(&comp);
        assert_eq!(imported.voice_audio_len(0), comp.len());
        assert!(imported.has_voice_audio(0));
        let mut imp_out = vec![-9.0f32; comp.len()];
        assert_eq!(imported.copy_voice_audio(0, &mut imp_out), comp.len());
        assert_eq!(imp_out, comp);

        let muted_mic = Job::call(&vec![0.0f32; comp.len()], &comp);
        assert!(!muted_mic.has_voice_audio(0));
        assert!(muted_mic.has_voice_audio(1));
    }

    // Intent: keep app memory under 300 MB by releasing raw and levelled PCM buffers
    // immediately after diarization and side transcription finish.
    #[test]
    fn set_voices_and_add_words_release_pcm_buffers_while_preserving_transcript() {
        let mut levels = vec![0.0; 10];
        levels.extend(vec![0.12; 25]);
        levels.extend(vec![0.0; 10]);
        let samples = frames_at(&levels);

        let mut imported = Job::imported(&samples);
        assert!(imported.sides[0].raw.is_some());
        imported.set_voices(0, Some(vec![(0, 1_500, 0)]), None);
        assert!(imported.sides[0].raw.is_none(), "raw imported track must be released after diarization");
        assert!(!imported.glued_audio(0).is_empty());

        imported.add_words(
            0,
            &[Word { text: "Hello.".into(), start_ms: 100, end_ms: 400, no_speech: 0.0, segment: 0 }],
        );
        assert_eq!(imported.sides[0].track.capacity(), 0, "levelled track must be freed after add_words");
        assert_eq!(imported.sides[0].glued.samples.capacity(), 0, "glued audio must be freed after add_words");
        let transcript = imported.finish("en");
        assert_eq!(transcript.segments.len(), 1);
        assert_eq!(transcript.segments[0].text, "Hello.");
    }
}
