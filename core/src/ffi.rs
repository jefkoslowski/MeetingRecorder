//! C interface used by the Swift app. Every returned string must be released with `mc_free`.
//!
//! A Rust panic must never unwind into Swift. Every function except `mc_free`, `mc_take_panic`,
//! `mc_wave_free` and `mc_track_free` runs inside `guard`, which catches it, remembers the message for `mc_take_panic` and returns a
//! harmless fallback. Keep each signature on one line: a test checks that the names declared in
//! `Packages/CCore/include/meeting_core.h` are exactly the functions below (names only, not types).

use crate::actions;
use crate::agent;
use crate::chapters;
use crate::export::{self, ExportError};
use crate::library;
use crate::manifest;
use crate::notes;
use crate::transcript;
use crate::waveform;
use crate::webcam;
use crate::meter::{self, WaveHistory};
use crate::microphones;
use crate::naming;
use crate::session::{self, SessionRecord};
use crate::track::RecTrack;
use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};

pub struct Wave(Mutex<WaveHistory>);
pub struct Track(Mutex<RecTrack>);

static LAST_PANIC: Mutex<Option<String>> = Mutex::new(None);

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

pub(crate) fn guard<T>(name: &str, fallback: impl FnOnce() -> T, f: impl FnOnce() -> T) -> T {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(v) => v,
        Err(payload) => {
            let why = payload.downcast_ref::<&str>().map(|m| m.to_string()).or_else(|| payload.downcast_ref::<String>().cloned()).unwrap_or_else(|| "unknown panic".into());
            *lock(&LAST_PANIC) = Some(format!("{name}: {why}"));
            fallback()
        }
    }
}

fn cstr(text: String) -> *mut c_char {
    CString::new(text.replace('\0', "")).unwrap_or_default().into_raw()
}

fn s(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

fn path(p: *const c_char) -> PathBuf {
    PathBuf::from(s(p))
}

/// The newest panic caught at this boundary, then cleared; an empty string when there was none.
#[no_mangle]
pub extern "C" fn mc_take_panic() -> *mut c_char {
    cstr(lock(&LAST_PANIC).take().unwrap_or_default())
}

#[no_mangle]
pub extern "C" fn mc_free(p: *mut c_char) {
    if !p.is_null() {
        drop(unsafe { CString::from_raw(p) });
    }
}

/// A file-name-safe version of `text`.
#[no_mangle]
pub extern "C" fn mc_safe_name(text: *const c_char) -> *mut c_char {
    guard("mc_safe_name", || cstr("Meeting".into()), || cstr(naming::safe_name(&s(text))))
}

/// `YYYYMMDDHHMM name` for a Unix time in the local time with the given UTC offset.
#[no_mangle]
pub extern "C" fn mc_folder_name(started_at: i64, utc_offset_secs: i64, title: *const c_char) -> *mut c_char {
    guard("mc_folder_name", || cstr(String::new()), || cstr(naming::folder_name(started_at, utc_offset_secs, &s(title))))
}

#[no_mangle]
pub extern "C" fn mc_format_elapsed(secs: i64) -> *mut c_char {
    guard("mc_format_elapsed", || cstr(String::new()), || cstr(naming::format_elapsed(secs)))
}

/// A linear peak on the -60 dB..0 dB scale, 0..1.
#[no_mangle]
pub extern "C" fn mc_meter_level(peak: f32) -> f64 {
    guard("mc_meter_level", || 0.0, || meter::level(peak))
}

#[no_mangle]
pub extern "C" fn mc_wave_new(capacity: usize) -> *mut Wave {
    guard("mc_wave_new", std::ptr::null_mut, || Box::into_raw(Box::new(Wave(Mutex::new(WaveHistory::new(capacity))))))
}

#[no_mangle]
pub extern "C" fn mc_wave_push(w: *mut Wave, value: f64) {
    guard("mc_wave_push", || (), || {
        if let Some(w) = unsafe { w.as_ref() } {
            lock(&w.0).push(value);
        }
    })
}

/// Copies up to `capacity` readings, oldest first, into `out`; returns how many.
#[no_mangle]
pub extern "C" fn mc_wave_copy(w: *mut Wave, out: *mut f64, capacity: usize) -> usize {
    guard("mc_wave_copy", || 0, || {
        let Some(w) = (unsafe { w.as_ref() }) else { return 0 };
        let h = lock(&w.0);
        let n = h.values().len().min(capacity);
        unsafe { std::ptr::copy_nonoverlapping(h.values().as_ptr(), out, n) };
        n
    })
}

#[no_mangle]
pub extern "C" fn mc_wave_free(w: *mut Wave) {
    if !w.is_null() {
        drop(unsafe { Box::from_raw(w) });
    }
}

/// A capture-side track; `now` is seconds on a monotonic clock, the same one for every call.
#[no_mangle]
pub extern "C" fn mc_track_new(now: f64) -> *mut Track {
    guard("mc_track_new", std::ptr::null_mut, || Box::into_raw(Box::new(Track(Mutex::new(RecTrack::new(now))))))
}

/// Starts writing the raw samples to `file`; false when it cannot be opened.
#[no_mangle]
pub extern "C" fn mc_track_begin(t: *mut Track, file: *const c_char, now: f64) -> bool {
    guard("mc_track_begin", || false, || unsafe { t.as_ref() }.is_some_and(|t| lock(&t.0).begin(&path(file), now).is_ok()))
}

/// Called from the audio thread with mono 48 kHz Int16 samples.
#[no_mangle]
pub extern "C" fn mc_track_receive(t: *mut Track, samples: *const i16, count: usize, now: f64, captured_at: f64) {
    guard("mc_track_receive", || (), || {
        if let (Some(t), false) = (unsafe { t.as_ref() }, samples.is_null()) {
            lock(&t.0).receive(unsafe { std::slice::from_raw_parts(samples, count) }, now, captured_at);
        }
    })
}

/// Called about ten times a second: a device that is gone is filled with silence.
#[no_mangle]
pub extern "C" fn mc_track_tick(t: *mut Track, now: f64) {
    guard("mc_track_tick", || (), || {
        if let Some(t) = unsafe { t.as_ref() } {
            lock(&t.0).tick(now);
        }
    })
}

/// The capture feeding the track was rebuilt: its next chunk catches the track up with the clock.
#[no_mangle]
pub extern "C" fn mc_track_rearm(t: *mut Track) {
    guard("mc_track_rearm", || (), || {
        if let Some(t) = unsafe { t.as_ref() } {
            lock(&t.0).rearm();
        }
    })
}

#[no_mangle]
pub extern "C" fn mc_track_set_paused(t: *mut Track, paused: bool, now: f64) {
    guard("mc_track_set_paused", || (), || {
        if let Some(t) = unsafe { t.as_ref() } {
            lock(&t.0).set_paused(paused, now);
        }
    })
}

#[no_mangle]
pub extern "C" fn mc_track_end(t: *mut Track) {
    guard("mc_track_end", || (), || {
        if let Some(t) = unsafe { t.as_ref() } {
            lock(&t.0).end();
        }
    })
}

/// The loudest peak since the last call, 0..1.
#[no_mangle]
pub extern "C" fn mc_track_take_peak(t: *mut Track) -> f32 {
    guard("mc_track_take_peak", || 0.0, || unsafe { t.as_ref() }.map_or(0.0, |t| lock(&t.0).take_peak()))
}

/// True when the track has produced only digital silence for `seconds` since it was created.
#[no_mangle]
pub extern "C" fn mc_track_silent_for(t: *mut Track, seconds: f64, now: f64) -> bool {
    guard("mc_track_silent_for", || false, || unsafe { t.as_ref() }.is_some_and(|t| lock(&t.0).silent_for(seconds, now)))
}

#[no_mangle]
pub extern "C" fn mc_track_free(t: *mut Track) {
    if !t.is_null() {
        drop(unsafe { Box::from_raw(t) });
    }
}

/// JSON array of the transcript language codes.
#[no_mangle]
pub extern "C" fn mc_languages() -> *mut c_char {
    guard("mc_languages", || cstr("[]".into()), || cstr(serde_json::to_string(&microphones::LANGUAGES).unwrap_or_default()))
}

/// The ids to record: `request_json` is `{"present": [...], "default": id|null, "chosen": [...]|null}`; returns a JSON array.
#[no_mangle]
pub extern "C" fn mc_pick_mics(request_json: *const c_char) -> *mut c_char {
    guard("mc_pick_mics", || cstr("[]".into()), || {
        #[derive(serde::Deserialize)]
        struct Request {
            present: Vec<String>,
            default: Option<String>,
            chosen: Option<Vec<String>>,
        }
        let Ok(r) = serde_json::from_str::<Request>(&s(request_json)) else { return cstr("[]".into()) };
        cstr(serde_json::to_string(&microphones::pick(&r.present, r.default.as_deref(), r.chosen.as_deref())).unwrap_or_default())
    })
}

/// Creates the session folder with its record (JSON `SessionRecord`); returns the folder, or null.
#[no_mangle]
pub extern "C" fn mc_session_create(root: *const c_char, record_json: *const c_char) -> *mut c_char {
    guard("mc_session_create", std::ptr::null_mut, || {
        let Ok(rec) = serde_json::from_str::<SessionRecord>(&s(record_json)) else { return std::ptr::null_mut() };
        session::create(&path(root), &rec).map_or(std::ptr::null_mut(), |d| cstr(d.to_string_lossy().into_owned()))
    })
}

#[no_mangle]
pub extern "C" fn mc_session_remove(root: *const c_char, id: *const c_char) {
    guard("mc_session_remove", || (), || session::remove(&path(root), &s(id)))
}

/// JSON array of the sessions whose process is gone, oldest first.
#[no_mangle]
pub extern "C" fn mc_session_orphans(root: *const c_char) -> *mut c_char {
    guard("mc_session_orphans", || cstr("[]".into()), || {
        cstr(serde_json::to_string(&session::orphans(&path(root), session::process_alive)).unwrap_or_else(|_| "[]".into()))
    })
}

/// Seconds recorded so far in a session (JSON `SessionRecord`).
#[no_mangle]
pub extern "C" fn mc_session_duration(root: *const c_char, record_json: *const c_char) -> i64 {
    guard("mc_session_duration", || 0, || {
        serde_json::from_str::<SessionRecord>(&s(record_json)).map_or(0, |r| session::duration_secs(&path(root), &r) as i64)
    })
}

/// Plans the export of a session (JSON `SessionRecord`): `{"folder", "staging", "work_dir", "jobs": [...]}`
/// or `{"error": "nothing_recorded" | "<message>"}`.
#[no_mangle]
pub extern "C" fn mc_export_prepare(record_json: *const c_char, session_dir: *const c_char, meetings_root: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_export_prepare", || cstr(r#"{"error":"internal"}"#.into()), || {
        let Ok(rec) = serde_json::from_str::<SessionRecord>(&s(record_json)) else { return cstr(r#"{"error":"bad record"}"#.into()) };
        let out = match export::prepare(&rec, Path::new(&s(session_dir)), &path(meetings_root), utc_offset_secs) {
            Ok(plan) => serde_json::to_string(&plan).unwrap_or_default(),
            Err(ExportError::NothingRecorded) => r#"{"error":"nothing_recorded"}"#.into(),
            Err(ExportError::Io(e)) => serde_json::json!({ "error": e.to_string() }).to_string(),
        };
        cstr(out)
    })
}

/// Moves the finished staging folder to its final name; returns the folder, or null on failure.
#[no_mangle]
pub extern "C" fn mc_export_finish(staging: *const c_char, folder: *const c_char) -> *mut c_char {
    guard("mc_export_finish", std::ptr::null_mut, || match export::finish(&path(staging), &path(folder)) {
        Ok(done) => cstr(done.to_string_lossy().into_owned()),
        Err(_) => std::ptr::null_mut(),
    })
}

/// Removes the hidden staging folder a save left under `meetings_root` for session `id`.
#[no_mangle]
pub extern "C" fn mc_export_discard(meetings_root: *const c_char, id: *const c_char) {
    guard("mc_export_discard", || (), || export::discard_staging(&path(meetings_root), &s(id)))
}

fn result_json(r: Result<String, String>) -> *mut c_char {
    cstr(match r {
        Ok(v) => serde_json::json!({ "ok": v }).to_string(),
        Err(e) => serde_json::json!({ "error": e }).to_string(),
    })
}

const ERROR_JSON: &str = r#"{"error":"internal"}"#;

/// JSON array of the meetings under `root`, newest first: path, folder, title, started_at, duration_secs, day, imported, has_transcript.
#[no_mangle]
pub extern "C" fn mc_library_scan(root: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_library_scan", || cstr("[]".into()), || cstr(serde_json::Value::Array(library::scan(&path(root), utc_offset_secs)).to_string()))
}

/// A meeting folder or its manifest: `{"dir", "manifest", "labels", "layout", "mics"}`, or null when it cannot be read.
#[no_mangle]
pub extern "C" fn mc_meeting_open(path_in: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_meeting_open", std::ptr::null_mut, || {
        let Some((dir, m)) = manifest::open(&path(path_in), utc_offset_secs) else { return std::ptr::null_mut() };
        cstr(
            serde_json::json!({
                "dir": dir.to_string_lossy(),
                "manifest": m.to_json(),
                "labels": library::default_labels(&m),
                "layout": library::layout(&dir, m.format).to_json(),
                "mics": library::mic_files(&dir),
            })
            .to_string(),
        )
    })
}

/// Renames a meeting; `{"ok": new folder}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_meeting_rename(dir: *const c_char, title: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_meeting_rename", || cstr(ERROR_JSON.into()), || {
        result_json(library::rename(&path(dir), &s(title), utc_offset_secs).map(|p| p.to_string_lossy().into_owned()))
    })
}

/// Names speaker `index`; `{"ok": ""}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_meeting_set_speaker(dir: *const c_char, index: usize, name: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_meeting_set_speaker", || cstr(ERROR_JSON.into()), || {
        result_json(library::set_speaker(&path(dir), index, &s(name), utc_offset_secs).map(|()| String::new()))
    })
}

/// Sets the transcript language of a meeting; `{"ok": ""}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_meeting_set_language(dir: *const c_char, language: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_meeting_set_language", || cstr(ERROR_JSON.into()), || {
        result_json(library::set_language(&path(dir), &s(language), utc_offset_secs).map(|()| String::new()))
    })
}

/// `{"title", "segments": [{"start_ms", "speaker", "text"}]}` of a transcript's Markdown.
#[no_mangle]
pub extern "C" fn mc_transcript_parse(markdown: *const c_char) -> *mut c_char {
    guard("mc_transcript_parse", || cstr("{}".into()), || {
        let doc = transcript::Doc::parse(&s(markdown));
        cstr(serde_json::json!({ "title": doc.title(), "segments": doc.segments }).to_string())
    })
}

/// Applies one edit to a transcript's Markdown and returns the new Markdown, or null when it does not apply.
/// `edit_json` is `{"op": "text", "index", "text"}`, `{"op": "next", "index", "people": [...]}`, `{"op": "delete", "index"}` or `{"op": "title", "title"}`.
#[no_mangle]
pub extern "C" fn mc_transcript_edit(markdown: *const c_char, edit_json: *const c_char) -> *mut c_char {
    guard("mc_transcript_edit", std::ptr::null_mut, || {
        let Ok(e) = serde_json::from_str::<serde_json::Value>(&s(edit_json)) else { return std::ptr::null_mut() };
        let md = s(markdown);
        let index = e["index"].as_u64().unwrap_or(u64::MAX) as usize;
        let out = match e["op"].as_str() {
            Some("text") => transcript::set_text(&md, index, e["text"].as_str().unwrap_or_default()),
            Some("next") => {
                let people: Vec<String> = e["people"].as_array().map(|l| l.iter().filter_map(|v| v.as_str().map(str::to_owned)).collect()).unwrap_or_default();
                transcript::give_to_next(&md, index, &people)
            }
            Some("delete") => transcript::delete(&md, index),
            Some("title") => Some(transcript::set_title(&md, e["title"].as_str().unwrap_or_default())),
            _ => None,
        };
        out.map_or(std::ptr::null_mut(), cstr)
    })
}

/// JSON array of the indexes of the turns that contain `query`.
#[no_mangle]
pub extern "C" fn mc_transcript_find(markdown: *const c_char, query: *const c_char) -> *mut c_char {
    guard("mc_transcript_find", || cstr("[]".into()), || {
        let doc = transcript::Doc::parse(&s(markdown));
        cstr(serde_json::to_string(&transcript::find(&doc.segments, &s(query))).unwrap_or_default())
    })
}

/// The match after or before `current` (-1 for none) among `count` match indexes; -1 when there are none.
#[no_mangle]
pub extern "C" fn mc_find_step(matches: *const i64, count: usize, current: i64, forward: bool, from_line: i64) -> i64 {
    guard("mc_find_step", || -1, || {
        let list: Vec<usize> = if matches.is_null() { Vec::new() } else { unsafe { std::slice::from_raw_parts(matches, count) }.iter().map(|m| *m as usize).collect() };
        let current = usize::try_from(current).ok();
        transcript::step_match(&list, current, forward, from_line.max(0) as usize).map_or(-1, |m| m as i64)
    })
}

/// The index of the turn playing at `position_ms` among `count` ascending start times; -1 before the first.
#[no_mangle]
pub extern "C" fn mc_segment_at(starts_ms: *const i64, count: usize, position_ms: i64) -> i64 {
    guard("mc_segment_at", || -1, || {
        if starts_ms.is_null() {
            return -1;
        }
        transcript::segment_at(unsafe { std::slice::from_raw_parts(starts_ms, count) }, position_ms).map_or(-1, |i| i as i64)
    })
}

/// One `[time] speaker: text` line per turn.
#[no_mangle]
pub extern "C" fn mc_transcript_plain(markdown: *const c_char) -> *mut c_char {
    guard("mc_transcript_plain", || cstr(String::new()), || cstr(transcript::Doc::parse(&s(markdown)).plain()))
}

/// Writes the loudest absolute sample of each run of `per_peak` frames into `out`; returns how many were written.
#[no_mangle]
pub extern "C" fn mc_block_peaks(samples: *const f32, count: usize, per_peak: usize, out: *mut f32, capacity: usize) -> usize {
    guard("mc_block_peaks", || 0, || {
        if samples.is_null() || out.is_null() {
            return 0;
        }
        let peaks = waveform::block_peaks(unsafe { std::slice::from_raw_parts(samples, count) }, per_peak);
        let n = peaks.len().min(capacity);
        unsafe { std::ptr::copy_nonoverlapping(peaks.as_ptr(), out, n) };
        n
    })
}

/// Fills `out` with `columns` values covering the fraction `from..to` of `count` peaks.
#[no_mangle]
pub extern "C" fn mc_peak_columns(peaks: *const f32, count: usize, from: f64, to: f64, out: *mut f32, columns: usize) {
    guard("mc_peak_columns", || (), || {
        if out.is_null() {
            return;
        }
        let list: &[f32] = if peaks.is_null() { &[] } else { unsafe { std::slice::from_raw_parts(peaks, count) } };
        let values = waveform::columns(list, from, to, columns);
        unsafe { std::ptr::copy_nonoverlapping(values.as_ptr(), out, values.len()) };
    })
}

/// Plans a trimmed copy of a meeting: `{"staging", "folder", "files", "start_us", "duration_us"}` or `{"error": message}`.
/// The transcript, chapters, notes and manifest are already written into `staging`.
#[no_mangle]
pub extern "C" fn mc_trim_prepare(dir: *const c_char, start_us: i64, until_us: i64, title: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_trim_prepare", || cstr(ERROR_JSON.into()), || {
        match library::trim_prepare(&path(dir), start_us, until_us, &s(title), utc_offset_secs) {
            Ok(p) => cstr(
                serde_json::json!({
                    "staging": p.staging.to_string_lossy(),
                    "folder": p.folder.to_string_lossy(),
                    "files": p.files,
                    "start_us": p.start_us,
                    "duration_us": p.duration_us,
                })
                .to_string(),
            ),
            Err(e) => cstr(serde_json::json!({ "error": e }).to_string()),
        }
    })
}

/// The coding agents that can be run without tools and are installed: `[{"id","name","program"}]`.
#[no_mangle]
pub extern "C" fn mc_agents(home: *const c_char) -> *mut c_char {
    guard("mc_agents", || cstr("[]".into()), || {
        let list: Vec<_> = agent::installed(&path(home)).into_iter().map(|a| serde_json::json!({ "id": a.id, "name": a.name, "program": a.program.to_string_lossy() })).collect();
        cstr(serde_json::Value::Array(list).to_string())
    })
}

/// Whether a meeting of this many seconds gets chapters.
#[no_mangle]
pub extern "C" fn mc_chapters_eligible(duration_secs: i64) -> bool {
    guard("mc_chapters_eligible", || false, || chapters::eligible(duration_secs))
}

/// Makes the chapters of a meeting with the agent `id` run from `program`, and saves them in the manifest and transcript.
/// Blocking, for minutes: `{"ok": ""}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_chapters_make(dir: *const c_char, agent_id: *const c_char, program: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_chapters_make", || cstr(ERROR_JSON.into()), || {
        let Some(agent) = agent::by_id(&s(agent_id), path(program)) else { return cstr(r#"{"error":"Unknown agent"}"#.into()) };
        result_json(chapters::make(&path(dir), &agent, utc_offset_secs).map(|_| String::new()))
    })
}

/// The saved actions: `[{"id","name","kind","target","auto","start"}]`.
#[no_mangle]
pub extern "C" fn mc_actions_load(file: *const c_char) -> *mut c_char {
    guard("mc_actions_load", || cstr("[]".into()), || cstr(serde_json::to_string(&actions::load(&path(file))).unwrap_or_else(|_| "[]".into())))
}

/// Saves the actions (the JSON list `mc_actions_load` returns); `{"ok": ""}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_actions_save(file: *const c_char, actions_json: *const c_char) -> *mut c_char {
    guard("mc_actions_save", || cstr(ERROR_JSON.into()), || {
        let list = match serde_json::from_str::<Vec<actions::Action>>(&s(actions_json)) {
            Ok(list) => list,
            Err(e) => return result_json(Err(e.to_string())),
        };
        result_json(actions::save(&path(file), &list).map(|()| String::new()).map_err(|e| e.to_string()))
    })
}

fn outcome_json(r: Result<actions::Outcome, String>) -> *mut c_char {
    cstr(match r {
        Ok(o) => serde_json::to_string(&o).unwrap_or_default(),
        Err(e) => serde_json::json!({ "error": e }).to_string(),
    })
}

/// Runs an action (JSON) on a meeting. Blocking: `{"message","url"}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_actions_run(action_json: *const c_char, dir: *const c_char, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_actions_run", || cstr(ERROR_JSON.into()), || match serde_json::from_str::<actions::Action>(&s(action_json)) {
        Ok(action) => outcome_json(actions::run(&action, &path(dir), utc_offset_secs)),
        Err(e) => outcome_json(Err(e.to_string())),
    })
}

/// Runs an action (JSON) from the start view, with no meeting. Blocking: `{"message","url"}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_actions_run_start(action_json: *const c_char) -> *mut c_char {
    guard("mc_actions_run_start", || cstr(ERROR_JSON.into()), || match serde_json::from_str::<actions::Action>(&s(action_json)) {
        Ok(action) => outcome_json(actions::run_without_meeting(&action)),
        Err(e) => outcome_json(Err(e.to_string())),
    })
}

/// The names in the user's Shortcuts library, as a JSON array.
#[no_mangle]
pub extern "C" fn mc_actions_shortcuts() -> *mut c_char {
    guard("mc_actions_shortcuts", || cstr("[]".into()), || cstr(serde_json::to_string(&actions::shortcuts()).unwrap_or_else(|_| "[]".into())))
}

/// A text that changes when the meeting's transcript or manifest does, to tell whether an action edited them.
#[no_mangle]
pub extern "C" fn mc_actions_fingerprint(dir: *const c_char) -> *mut c_char {
    guard("mc_actions_fingerprint", || cstr(String::new()), || cstr(format!("{:?}", actions::fingerprint(&path(dir)))))
}

/// Starts an import: a hidden staging folder with the manifest, and the folder it takes once `audio.m4a` is in it
/// (`mc_export_finish`): `{"staging","folder"}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_import_prepare(root: *const c_char, file_name: *const c_char, now: i64, duration_secs: i64, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_import_prepare", || cstr(ERROR_JSON.into()), || match library::import_prepare(&path(root), &s(file_name), now, duration_secs, utc_offset_secs) {
        Ok(p) => cstr(serde_json::json!({ "staging": p.staging.to_string_lossy(), "folder": p.folder.to_string_lossy() }).to_string()),
        Err(e) => cstr(serde_json::json!({ "error": e }).to_string()),
    })
}

/// The paragraphs of the notes and the one with the cursor: `{"paragraphs": [[start, end]], "lit": index | null}`, offsets in UTF-16 units.
#[no_mangle]
pub extern "C" fn mc_notes_lit(text: *const c_char, cursor: usize) -> *mut c_char {
    guard("mc_notes_lit", || cstr(r#"{"paragraphs":[],"lit":null}"#.into()), || cstr(serde_json::to_string(&notes::lit(&s(text), cursor)).unwrap_or_default()))
}

/// The UTF-16 offset where the next or previous paragraph starts; -1 when the notes have no paragraph.
#[no_mangle]
pub extern "C" fn mc_notes_jump(text: *const c_char, cursor: usize, forward: bool) -> i64 {
    guard("mc_notes_jump", || -1, || notes::jump(&s(text), cursor, forward).map_or(-1, |o| o as i64))
}

/// The cameras from `[{"id","name","virtual_camera"}]` in the order to offer them, and the one to record: `{"cameras": [...], "pick": id | null}`.
#[no_mangle]
pub extern "C" fn mc_webcam_choose(cameras_json: *const c_char, saved: *const c_char) -> *mut c_char {
    guard("mc_webcam_choose", || cstr(r#"{"cameras":[],"pick":null}"#.into()), || {
        let cameras: Vec<webcam::Camera> = serde_json::from_str(&s(cameras_json)).unwrap_or_default();
        cstr(serde_json::json!({ "cameras": webcam::sorted(&cameras), "pick": webcam::pick(&cameras, &s(saved)) }).to_string())
    })
}

/// Lists a finished camera part (a file in the session folder) with where it sits on the audio's clock; false when the list could not be written.
#[no_mangle]
pub extern "C" fn mc_webcam_add_part(session_dir: *const c_char, file: *const c_char, start: f64, end: f64) -> bool {
    guard("mc_webcam_add_part", || false, || webcam::add_part(&path(session_dir), webcam::Part { file: s(file), start, end }).is_ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The header is hand-written; this fails when it and this file disagree.
    #[test]
    fn the_c_header_declares_exactly_the_functions_defined_here() {
        let source = include_str!("ffi.rs");
        let header = include_str!("../../Packages/CCore/include/meeting_core.h");
        let names = |text: &str, marker: &str| -> Vec<String> {
            let mut v: Vec<String> = text
                .lines()
                .filter(|l| l.contains(marker) && !l.trim_start().starts_with("//"))
                .filter_map(|l| l.split("mc_").nth(1).map(|r| format!("mc_{}", r.split('(').next().unwrap())))
                .collect();
            v.sort();
            v
        };
        assert_eq!(names(source, "pub extern \"C\" fn mc_"), names(header, "mc_"));
    }

    #[test]
    fn a_panic_is_caught_and_reported_once() {
        let v: i32 = guard("test", || -1, || panic!("boom"));
        assert_eq!(v, -1);
        let msg = lock(&LAST_PANIC).take();
        assert!(msg.unwrap().contains("boom"));
    }

    #[test]
    fn strings_cross_the_boundary_and_are_freed() {
        let c = CString::new("A/B").unwrap();
        let out = mc_safe_name(c.as_ptr());
        assert_eq!(unsafe { CStr::from_ptr(out) }.to_str().unwrap(), "A-B");
        mc_free(out);
    }
}
