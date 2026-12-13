//! The webcam (the original's `webcam.rs`): which camera is recorded and how the parts of the
//! picture are laid on the audio's clock. The Swift app captures the camera with AVFoundation, one
//! part for every stretch it runs (a pause ends a part, and so does turning the camera off), and
//! joins the parts after the recording as this plan says.
//!
//! Each part knows where it sits on the audio's clock, the recorded time without the pauses. A
//! recording or a resume with the camera on starts its audio once the first frame is in, so parts
//! join up and are copied as they are; where the camera was off or still starting, black fills the
//! gap and the video is encoded once more.

use crate::library::WEBCAM_FILE;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// How far a part may sit from the next one and still count as joined up, in seconds.
const SLACK: f64 = 0.1;
/// A black gap shorter than this is not worth a piece of its own.
const MIN_GAP: f64 = 0.04;
/// Where the parts of a recording in progress are listed, next to its raw tracks.
pub const PARTS_FILE: &str = "webcam-parts.json";

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Camera {
    pub id: String,
    pub name: String,
    /// A camera made by software (a virtual camera app), as opposed to hardware.
    #[serde(default)]
    pub virtual_camera: bool,
}

/// Real cameras first, then virtual ones, each by name.
pub fn sorted(cameras: &[Camera]) -> Vec<Camera> {
    let mut list = cameras.to_vec();
    list.sort_by_key(|c| (c.virtual_camera, c.name.to_lowercase(), c.id.clone()));
    list
}

/// The camera the toggle records: the one saved when it is there (virtual ones included, they can be
/// picked), else the first real camera. None when there is nothing to default to.
pub fn pick(cameras: &[Camera], saved: &str) -> Option<String> {
    let list = sorted(cameras);
    list.iter().find(|c| !saved.is_empty() && c.id == saved).or_else(|| list.iter().find(|c| !c.virtual_camera)).map(|c| c.id.clone())
}

/// One run of the camera: `file` in the session folder, and where its first and last frame sit on the audio's clock.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Part {
    pub file: String,
    pub start: f64,
    pub end: f64,
}

pub fn read_parts(session_dir: &Path) -> Vec<Part> {
    std::fs::read(session_dir.join(PARTS_FILE)).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

/// Adds a finished part to the session's list. Written whole under a temporary name, so a crash keeps the earlier list.
pub fn add_part(session_dir: &Path, part: Part) -> std::io::Result<()> {
    let mut parts = read_parts(session_dir);
    parts.push(part);
    let tmp = session_dir.join(format!("{PARTS_FILE}.part"));
    std::fs::write(&tmp, serde_json::to_vec(&parts)?)?;
    std::fs::rename(tmp, session_dir.join(PARTS_FILE))
}

/// One piece of the picture on the output's clock.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Piece {
    pub file: PathBuf,
    /// Where it sits in `webcam.mp4`, in seconds.
    pub at: f64,
    pub length: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Plan {
    /// The parts cover the whole audio without gaps: they are copied one after the other.
    pub joined_up: bool,
    pub pieces: Vec<Piece>,
    /// (start, length) of each stretch no piece covers, to be filled with black; empty when the parts join up.
    pub black: Vec<(f64, f64)>,
    /// As long as the audio.
    pub total: f64,
    pub out: PathBuf,
}

fn covers(parts: &[Part], total: f64) -> bool {
    let (Some(first), Some(last)) = (parts.first(), parts.last()) else { return false };
    first.start <= SLACK && parts.windows(2).all(|pair| pair[1].start - pair[0].end <= SLACK) && total - last.end <= SLACK
}

/// How `webcam.mp4` is made from the parts of a session of `total` seconds of audio, written into
/// `out_dir`. Parts with no length or no file content are left out, as the original does; None when no picture remains.
pub fn plan(session_dir: &Path, out_dir: &Path, total: f64) -> Option<Plan> {
    let mut parts: Vec<Part> = read_parts(session_dir)
        .into_iter()
        .filter(|p| p.end > p.start && std::fs::metadata(session_dir.join(&p.file)).is_ok_and(|m| m.len() > 0))
        .collect();
    parts.sort_by(|a, b| a.start.total_cmp(&b.start));
    if parts.is_empty() {
        return None;
    }
    let joined_up = covers(&parts, total);
    let mut at = 0.0;
    let pieces: Vec<Piece> = parts
        .iter()
        .map(|p| {
            let length = p.end - p.start;
            let piece = Piece { file: session_dir.join(&p.file), at: if joined_up { at } else { p.start }, length };
            at += length;
            piece
        })
        .collect();
    let black = if joined_up { Vec::new() } else { gaps(&pieces, total) };
    Some(Plan { joined_up, pieces, black, total, out: out_dir.join(WEBCAM_FILE) })
}

/// The stretches of `total` no piece covers, as (start, length). Parts that join up are copied as
/// they are, so the sliver of slack between them is not filled.
fn gaps(pieces: &[Piece], total: f64) -> Vec<(f64, f64)> {
    let mut found = Vec::new();
    let mut at = 0.0;
    for piece in pieces {
        if piece.at - at > MIN_GAP {
            found.push((at, piece.at - at));
        }
        at = piece.at + piece.length;
    }
    if total - at > MIN_GAP {
        found.push((at, total - at));
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::Scratch;

    fn camera(id: &str, name: &str, virtual_camera: bool) -> Camera {
        Camera { id: id.into(), name: name.into(), virtual_camera }
    }

    fn cameras() -> Vec<Camera> {
        vec![camera("obs", "OBS Virtual Camera", true), camera("ext", "Opal C1", false), camera("builtin", "FaceTime HD Camera", false)]
    }

    #[test]
    fn the_first_real_camera_is_the_default_and_a_virtual_one_can_be_picked() {
        assert_eq!(pick(&cameras(), ""), Some("builtin".into()));
        assert_eq!(pick(&cameras(), "obs"), Some("obs".into()));
        assert_eq!(pick(&cameras(), "Opal C1"), Some("builtin".into()), "a saved camera that is gone falls back");
        assert_eq!(pick(&cameras()[..1], ""), None, "only a virtual camera is never chosen unasked");
        assert_eq!(sorted(&cameras()).iter().map(|c| c.id.as_str()).collect::<Vec<_>>(), ["builtin", "ext", "obs"]);
    }

    /// A session folder with `parts` as (start, end) and a file for each.
    fn session(s: &Scratch, parts: &[(f64, f64)]) -> PathBuf {
        let dir = s.dir("session");
        for (n, (start, end)) in parts.iter().enumerate() {
            let file = format!("webcam-{n:03}.mp4");
            std::fs::write(dir.join(&file), b"x").unwrap();
            add_part(&dir, Part { file, start: *start, end: *end }).unwrap();
        }
        dir
    }

    #[test]
    fn parts_that_join_up_are_laid_one_after_the_other() {
        let s = Scratch::new();
        let dir = session(&s, &[(0.0, 4.25), (4.3, 6.8)]);
        let plan = plan(&dir, s.path(), 6.85).unwrap();
        assert!(plan.joined_up);
        let laid: Vec<(f64, f64)> = plan.pieces.iter().map(|p| (p.at, p.length)).collect();
        assert_eq!(laid, vec![(0.0, 4.25), (4.25, 2.5)]);
        assert!(plan.black.is_empty());
        assert_eq!(plan.out, s.path().join("webcam.mp4"));
    }

    #[test]
    fn a_camera_turned_on_later_or_off_early_is_padded_with_black() {
        // On after 2 s, off at 5 s, of 8 s of audio.
        let s = Scratch::new();
        let dir = session(&s, &[(2.0, 5.0)]);
        let plan = plan(&dir, s.path(), 8.0).unwrap();
        assert!(!plan.joined_up);
        assert_eq!((plan.pieces[0].at, plan.pieces[0].length), (2.0, 3.0));
        assert_eq!(plan.black, vec![(0.0, 2.0), (5.0, 3.0)]);
    }

    #[test]
    fn a_pause_between_parts_is_not_a_gap_because_the_audio_clock_skips_it() {
        // The recording paused after 3 s and resumed on the audio's clock at 3 s: the second part starts where the first ended.
        let s = Scratch::new();
        let dir = session(&s, &[(0.0, 3.0), (3.0, 5.5)]);
        assert!(plan(&dir, s.path(), 5.5).unwrap().joined_up);
    }

    #[test]
    fn empty_parts_and_a_session_with_no_picture_leave_no_video() {
        let s = Scratch::new();
        let dir = session(&s, &[(1.0, 1.0)]);
        assert_eq!(plan(&dir, s.path(), 5.0), None);
        std::fs::write(dir.join("webcam-009.mp4"), b"").unwrap();
        add_part(&dir, Part { file: "webcam-009.mp4".into(), start: 0.0, end: 2.0 }).unwrap();
        assert_eq!(plan(&dir, s.path(), 5.0), None, "a part with an empty file is left out");
        assert_eq!(plan(&s.dir("none"), s.path(), 5.0), None);
    }
}
