//! Actions: the user's own Shortcuts or shell scripts, run on a finished meeting (the original's
//! `actions.rs`, whose `config.toml` entries become a JSON list the Settings window edits).
//!
//! A script runs in the meeting folder with that folder as `$1` and the meeting described in
//! `MEETING_*` variables. A Shortcut gets the folder as its input. What an action prints last is shown
//! when it is done; a link there goes behind an Open button. An action may change the meeting itself:
//! the caller compares `fingerprint` before and after and reads the meeting again when it moved.
//!
//! An action with `auto` also runs on its own once a meeting's transcript is done (and its chapters,
//! when an agent writes them). One with `start` is also on the start view, before there is a meeting:
//! it runs in the home folder, without a folder or `MEETING_*` variables.

use crate::manifest::{self, Manifest};
use crate::naming;
use crate::transcript;
use serde::{Deserialize, Serialize};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// An action that has not finished by now is stuck (a script waiting for input nobody can give).
const TIMEOUT: Duration = Duration::from_secs(15 * 60);
const MAX_OUTPUT_BYTES: u64 = 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    /// `target` is the name of a Shortcut in the user's library.
    Shortcut,
    /// `target` is a shell script.
    Script,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Action {
    pub id: String,
    pub name: String,
    pub kind: Kind,
    pub target: String,
    /// Runs by itself when a transcript is done, besides being in the menu.
    #[serde(default)]
    pub auto: bool,
    /// Also on the start view, where it runs without a meeting.
    #[serde(default)]
    pub start: bool,
}

/// The saved list, in order. A missing or unreadable file is no actions; entries with no name or
/// no target are dropped.
pub fn load(file: &Path) -> Vec<Action> {
    let actions: Vec<Action> = std::fs::read_to_string(file).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    actions.into_iter().filter(|a| !a.name.trim().is_empty() && !a.target.trim().is_empty()).collect()
}

pub fn save(file: &Path, actions: &[Action]) -> std::io::Result<()> {
    if let Some(parent) = file.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let text = serde_json::to_string_pretty(actions).map_err(std::io::Error::other)?;
    std::fs::write(file, text + "\n")
}

/// How an action ended: the last thing it printed, and a link in it if any.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Outcome {
    pub message: String,
    pub url: Option<String>,
}

/// The `MEETING_*` variables of a meeting, as the original sets them.
pub fn variables(dir: &Path, m: &Manifest, utc_offset_secs: i64) -> Vec<(&'static str, String)> {
    let (y, mo, d, h, mi) = naming::civil(m.started_at, utc_offset_secs);
    let audio = ["audio.m4a", "mic.m4a", "computer.m4a", "audio.ogg", "mic.ogg", "computer.ogg"]
        .iter()
        .map(|f| dir.join(f))
        .find(|p| p.exists())
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or_default();
    vec![
        ("MEETING_DIR", dir.to_string_lossy().into_owned()),
        ("MEETING_TRANSCRIPT", dir.join(transcript::FILE).to_string_lossy().into_owned()),
        ("MEETING_MANIFEST", manifest::find(dir).map(|p| p.to_string_lossy().into_owned()).unwrap_or_default()),
        ("MEETING_TITLE", m.title.clone()),
        ("MEETING_DATE", format!("{y:04}-{mo:02}-{d:02} {h:02}:{mi:02}")),
        ("MEETING_STARTED_AT", m.started_at.to_string()),
        ("MEETING_DURATION", m.duration_secs.to_string()),
        ("MEETING_LANGUAGE", m.language.clone()),
        ("MEETING_SPEAKERS", m.people().join("\n")),
        ("MEETING_AUDIO", audio),
    ]
}

/// The program and arguments that run `action` on `dir` (none for the start view).
fn command(action: &Action, dir: Option<&Path>, shortcut_output: &Path) -> (String, Vec<String>) {
    match action.kind {
        // A login shell, so `$PATH` is the one the user's terminal has: a Finder-launched app gets a bare one.
        Kind::Script => {
            let mut args = vec!["-l".to_owned(), "-c".into(), action.target.clone(), "meeting-action".into()];
            args.extend(dir.map(|d| d.to_string_lossy().into_owned()));
            ("/bin/zsh".into(), args)
        }
        Kind::Shortcut => {
            let mut args = vec!["run".to_owned(), action.target.clone()];
            if let Some(dir) = dir {
                args.extend(["--input-path".into(), dir.to_string_lossy().into_owned()]);
            }
            args.extend(["--output-path".into(), shortcut_output.to_string_lossy().into_owned(), "--output-type".into(), "public.plain-text".into()]);
            ("/usr/bin/shortcuts".into(), args)
        }
    }
}

/// Runs `action` on the meeting in `dir`. Blocking; the caller runs it off the main thread.
pub fn run(action: &Action, dir: &Path, utc_offset_secs: i64) -> Result<Outcome, String> {
    let (dir, m) = manifest::open(dir, utc_offset_secs).ok_or("Cannot open the meeting")?;
    execute(action, Some(&dir), &variables(&dir, &m, utc_offset_secs), &dir, TIMEOUT)
}

/// Runs a start-view action: there is no meeting, so it gets no folder and no `MEETING_*`
/// variables, and runs in the home folder.
pub fn run_without_meeting(action: &Action) -> Result<Outcome, String> {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/"));
    execute(action, None, &[], &home, TIMEOUT)
}

fn execute(action: &Action, meeting: Option<&Path>, vars: &[(&'static str, String)], cwd: &Path, timeout: Duration) -> Result<Outcome, String> {
    let scratch = std::env::temp_dir().join(format!("meeting-recorder-action-{}-{}", std::process::id(), action.id));
    std::fs::create_dir_all(&scratch).map_err(|e| e.to_string())?;
    let result = execute_in(action, meeting, vars, cwd, &scratch, timeout);
    let _ = std::fs::remove_dir_all(&scratch);
    result
}

fn execute_in(action: &Action, meeting: Option<&Path>, vars: &[(&'static str, String)], cwd: &Path, scratch: &Path, timeout: Duration) -> Result<Outcome, String> {
    let answer = scratch.join("answer.txt");
    let (program, args) = command(action, meeting, &answer);
    let (out_path, err_path) = (scratch.join("stdout.txt"), scratch.join("stderr.txt"));
    let mut cmd = Command::new(&program);
    cmd.args(&args)
        .envs(vars.iter().map(|(k, v)| (*k, v)))
        .current_dir(cwd)
        .stdin(Stdio::null())
        .stdout(std::fs::File::create(&out_path).map_err(|e| e.to_string())?)
        .stderr(std::fs::File::create(&err_path).map_err(|e| e.to_string())?);
    // Its own process group, so a timeout stops everything the action started.
    cmd.process_group(0);
    let mut child = cmd.spawn().map_err(|e| format!("Could not start {}: {e}", action.name))?;
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() > timeout => {
                unsafe { libc::killpg(child.id() as i32, libc::SIGKILL) };
                let _ = child.wait();
                return Err(format!("{} did not finish within {} minutes", action.name, timeout.as_secs() / 60));
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(50)),
            Err(e) => return Err(e.to_string()),
        }
    };
    let read = |p: &Path| {
        use std::io::Read;
        let mut text = String::new();
        if let Ok(f) = std::fs::File::open(p) {
            let _ = f.take(MAX_OUTPUT_BYTES).read_to_string(&mut text);
        }
        text
    };
    let (stdout, stderr) = (read(&out_path), read(&err_path));
    if !status.success() {
        return Err(last_line(&stderr).or_else(|| last_line(&stdout)).unwrap_or_else(|| format!("exited with {status}")));
    }
    // A Shortcut hands its result back through the file; a script prints it.
    let shown = if action.kind == Kind::Shortcut { read(&answer) } else { stdout };
    Ok(outcome(&shown))
}

/// What the app shows for a finished command: its last line, with a link in it behind the Open button.
fn outcome(stdout: &str) -> Outcome {
    let line = last_line(stdout).unwrap_or_default();
    let url = find_url(&line);
    // The link goes behind the Open button, so the message is only the words.
    let message = match &url {
        Some(url) => line.replace(url.as_str(), ""),
        None => line,
    };
    let message = message.trim().trim_end_matches([':', '.', ',']).trim().to_owned();
    Outcome { message, url }
}

/// The names in the user's Shortcuts library, sorted. Empty when the `shortcuts` tool fails.
pub fn shortcuts() -> Vec<String> {
    let Ok(out) = Command::new("/usr/bin/shortcuts").arg("list").stdin(Stdio::null()).stderr(Stdio::null()).output() else { return Vec::new() };
    let mut names: Vec<String> = String::from_utf8_lossy(&out.stdout).lines().map(str::trim).filter(|l| !l.is_empty()).map(str::to_owned).collect();
    names.sort_by_key(|n| n.to_lowercase());
    names
}

/// When the transcript and the manifest of `dir` last changed, and their sizes: compared before and
/// after an action to see whether it edited them.
pub fn fingerprint(dir: &Path) -> Vec<Option<(std::time::SystemTime, u64)>> {
    [Some(dir.join(transcript::FILE)), manifest::find(dir)]
        .into_iter()
        .map(|path| {
            let meta = std::fs::metadata(path?).ok()?;
            Some((meta.modified().ok()?, meta.len()))
        })
        .collect()
}

fn last_line(text: &str) -> Option<String> {
    text.lines().rev().map(str::trim).find(|l| !l.is_empty()).map(|l| l.chars().take(200).collect())
}

/// A link to open: a web page, or a note in Obsidian.
fn find_url(text: &str) -> Option<String> {
    text.split_whitespace()
        .find(|w| ["https://", "http://", "obsidian://"].iter().any(|s| w.starts_with(s)))
        .map(|w| w.trim_end_matches(['.', ',', ')', '"', '\'']).to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::Scratch;

    fn script(id: &str, body: &str) -> Action {
        Action { id: id.into(), name: id.into(), kind: Kind::Script, target: body.into(), auto: false, start: false }
    }

    fn meeting(s: &Scratch) -> PathBuf {
        let dir = s.dir("202609241400 Weekly sync");
        let mut m = Manifest::new("Weekly sync", naming::unix_from_civil(2026, 9, 24, 14, 5, 0));
        m.duration_secs = 3725;
        m.language = "pt".into();
        m.speakers = vec!["Ana".into(), "Bob".into(), "Ana".into()];
        manifest::write(&dir, &m).unwrap();
        std::fs::write(dir.join(transcript::FILE), "# Weekly sync\n").unwrap();
        std::fs::write(dir.join("audio.m4a"), b"").unwrap();
        dir
    }

    #[test]
    fn a_script_runs_in_the_meeting_folder_with_the_folder_as_first_argument_and_the_originals_variables() {
        let s = Scratch::new();
        let dir = meeting(&s);
        let body = r#"printf '%s\n' "$PWD" "$1" "$MEETING_DIR" "$MEETING_TRANSCRIPT" "$MEETING_MANIFEST" "$MEETING_TITLE" "$MEETING_DATE" "$MEETING_STARTED_AT" "$MEETING_DURATION" "$MEETING_LANGUAGE" "$MEETING_AUDIO" > vars.txt; printf '%s' "$MEETING_SPEAKERS" > speakers.txt; echo 'Saved to https://example.com/n/1.'"#;
        let out = run(&script("vars", body), &dir, 0).unwrap();
        assert_eq!(out, Outcome { message: "Saved to".into(), url: Some("https://example.com/n/1".into()) });
        let vars = std::fs::read_to_string(dir.join("vars.txt")).unwrap();
        let d = dir.canonicalize().unwrap();
        let d = d.to_string_lossy();
        let lines: Vec<&str> = vars.lines().collect();
        assert_eq!(lines[0], d, "runs in the meeting folder");
        assert_eq!(&lines[1..5], [&*dir.to_string_lossy(), &*dir.to_string_lossy(), &*dir.join("transcript.md").to_string_lossy(), &*dir.join("Weekly sync.meeting-recorder").to_string_lossy()]);
        assert_eq!(
            &lines[5..],
            ["Weekly sync", "2026-09-24 14:05", &naming::unix_from_civil(2026, 9, 24, 14, 5, 0).to_string(), "3725", "pt", &*dir.join("audio.m4a").to_string_lossy()]
        );
        assert_eq!(std::fs::read_to_string(dir.join("speakers.txt")).unwrap(), "Ana\nBob", "one name per line, each person once");
    }

    #[test]
    fn the_last_printed_line_is_the_message_and_a_failure_gives_its_reason() {
        let s = Scratch::new();
        let dir = meeting(&s);
        assert_eq!(run(&script("a", "echo first; echo; echo 'Copied 3 notes'; echo"), &dir, 0).unwrap().message, "Copied 3 notes");
        assert_eq!(run(&script("b", "echo out; echo 'no such vault' >&2; exit 4"), &dir, 0).unwrap_err(), "no such vault");
        assert_eq!(run(&script("c", "exit 5"), &dir, 0).unwrap_err(), "exited with exit status: 5");
        assert_eq!(run(&script("d", "true"), &dir, 0).unwrap().message, "", "the caller shows Done for no output");
    }

    #[test]
    fn a_start_action_runs_in_the_home_folder_without_a_meeting() {
        let out = run_without_meeting(&script("start", r#"echo "${MEETING_DIR:-none} $# $(pwd -P)""#)).unwrap();
        let home = PathBuf::from(std::env::var_os("HOME").unwrap()).canonicalize().unwrap();
        assert_eq!(out.message, format!("none 0 {}", home.display()));
    }

    #[test]
    fn a_stuck_action_is_stopped() {
        let s = Scratch::new();
        let dir = meeting(&s);
        let (d, m) = manifest::open(&dir, 0).unwrap();
        let err = execute(&script("slow", "sleep 30"), Some(&d), &variables(&d, &m, 0), &d, Duration::from_millis(200)).unwrap_err();
        assert_eq!(err, "slow did not finish within 0 minutes");
    }

    #[test]
    fn a_shortcut_gets_the_folder_as_input_and_hands_its_result_back_through_a_file() {
        let shortcut = Action { id: "s".into(), name: "Send".into(), kind: Kind::Shortcut, target: "Send to Notes".into(), auto: false, start: false };
        let (program, args) = command(&shortcut, Some(Path::new("/m/one")), Path::new("/tmp/out"));
        assert_eq!(program, "/usr/bin/shortcuts");
        assert_eq!(args, ["run", "Send to Notes", "--input-path", "/m/one", "--output-path", "/tmp/out", "--output-type", "public.plain-text"]);
        let (_, without) = command(&shortcut, None, Path::new("/tmp/out"));
        assert!(!without.contains(&"--input-path".to_owned()));
    }

    #[test]
    fn the_list_is_saved_in_order_and_unusable_entries_are_dropped() {
        let s = Scratch::new();
        let file = s.path().join("nested/actions.json");
        let list = vec![
            Action { id: "1".into(), name: "Notes".into(), kind: Kind::Shortcut, target: "Make note".into(), auto: true, start: false },
            Action { id: "2".into(), name: "Publish".into(), kind: Kind::Script, target: "publish \"$1\"".into(), auto: false, start: true },
            Action { id: "3".into(), name: " ".into(), kind: Kind::Script, target: "x".into(), auto: false, start: false },
        ];
        save(&file, &list).unwrap();
        assert_eq!(load(&file), list[..2]);
        assert!(load(&s.path().join("none.json")).is_empty());
        std::fs::write(&file, "{ not a list").unwrap();
        assert!(load(&file).is_empty());
    }

    #[test]
    fn an_action_that_edits_the_transcript_changes_the_fingerprint() {
        let s = Scratch::new();
        let dir = meeting(&s);
        let before = fingerprint(&dir);
        assert_eq!(fingerprint(&dir), before);
        run(&script("edit", "echo more >> transcript.md"), &dir, 0).unwrap();
        assert_ne!(fingerprint(&dir), before);
    }

    #[test]
    fn links_are_found_in_web_and_obsidian_form_without_trailing_punctuation() {
        assert_eq!(find_url("Open obsidian://open?vault=A&file=B)."), Some("obsidian://open?vault=A&file=B".into()));
        assert_eq!(find_url("no link here"), None);
    }
}
