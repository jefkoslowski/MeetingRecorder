//! C interface used by the Swift app. Every returned string must be released with `mc_free`.
//!
//! A Rust panic must never unwind into Swift. Every function except `mc_free`, `mc_take_panic`,
//! `mc_wave_free`, `mc_track_free` and `mc_tx_free` runs inside `guard`, which catches it, remembers the message for `mc_take_panic` and returns a
//! harmless fallback. Keep each signature on one line: a test checks that the names declared in
//! `Packages/CCore/include/meeting_core.h` are exactly the functions below (names only, not types).

use crate::actions;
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
use crate::transcribe::{self, Job, Word};
use crate::{languages, result, stt_models};
use std::ffi::{c_char, c_void, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};

pub struct Wave(Mutex<WaveHistory>);
pub struct Track(Mutex<RecTrack>);
pub struct Transcription(Mutex<Job>);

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

/// Whether a meeting of this many seconds gets chapters.
#[no_mangle]
pub extern "C" fn mc_chapters_eligible(duration_secs: i64) -> bool {
    guard("mc_chapters_eligible", || false, || chapters::eligible(duration_secs))
}

/// The model chapters are made with: `{"name","file","url","size_bytes","sha256","license","context_tokens","budget_tokens"}`.
#[no_mangle]
pub extern "C" fn mc_chapters_model() -> *mut c_char {
    guard("mc_chapters_model", || cstr("{}".into()), || {
        let m = &chapters::model::QWEN;
        let mut value = serde_json::to_value(m).unwrap_or_default();
        value["budget_tokens"] = m.part_budget_tokens().into();
        cstr(value.to_string())
    })
}

/// Asks the model for the answer to `prompt`: writes it, NUL-terminated, into `out` (`cap` bytes) and returns its
/// length, or -1 when the model cannot run.
pub type TitleFn = extern "C" fn(user: *mut c_void, prompt: *const c_char, out: *mut c_char, cap: usize) -> i64;

struct CTitler {
    ask: TitleFn,
    user: *mut c_void,
}

impl chapters::Titler for CTitler {
    fn answer(&mut self, prompt: &str) -> Result<String, String> {
        let prompt = CString::new(prompt.replace('\0', "")).unwrap_or_default();
        let mut out = vec![0u8; 4096];
        let n = (self.ask)(self.user, prompt.as_ptr(), out.as_mut_ptr().cast(), out.len());
        if n < 0 {
            return Err("The chapters model could not run".into());
        }
        out.truncate((n as usize).min(out.len() - 1));
        Ok(String::from_utf8_lossy(&out).into_owned())
    }
}

/// Makes the chapters of a meeting with the model behind `ask` and saves them in the manifest and transcript;
/// `budget_tokens` is how much transcript one call takes. Blocking: `{"ok": ""}` or `{"error": message}`.
#[no_mangle]
pub extern "C" fn mc_chapters_make(dir: *const c_char, budget_tokens: i64, ask: TitleFn, user: *mut c_void, utc_offset_secs: i64) -> *mut c_char {
    guard("mc_chapters_make", || cstr(ERROR_JSON.into()), || {
        let mut titler = CTitler { ask, user };
        let budget = usize::try_from(budget_tokens).unwrap_or(0).max(1);
        result_json(chapters::make(&path(dir), &mut titler, chapters::model::QWEN.name, budget, utc_offset_secs).map(|_| String::new()))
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

/// The keys of the old defaults domain to copy into the new one, from `old_json` and `new_json` (arrays of key names): `["key", ...]`.
#[no_mangle]
pub extern "C" fn mc_identity_settings_to_copy(old_json: *const c_char, new_json: *const c_char, already_done: bool) -> *mut c_char {
    guard("mc_identity_settings_to_copy", || cstr("[]".into()), || {
        let old: Vec<String> = serde_json::from_str(&s(old_json)).unwrap_or_default();
        let new: Vec<String> = serde_json::from_str(&s(new_json)).unwrap_or_default();
        cstr(serde_json::to_string(&crate::identity::settings_to_copy(&old, &new, already_done)).unwrap_or_default())
    })
}

/// The static Pix BR Code for a key, merchant name and city.
#[no_mangle]
pub extern "C" fn mc_support_pix_payload(key: *const c_char, name: *const c_char, city: *const c_char) -> *mut c_char {
    guard("mc_support_pix_payload", std::ptr::null_mut, || cstr(crate::support::pix_payload(&s(key), &s(name), &s(city))))
}

/// Whether the Support window offers Pix on a Mac in `region` (a region code such as "BR").
#[no_mangle]
pub extern "C" fn mc_support_shows_pix(region: *const c_char, key: *const c_char) -> bool {
    guard("mc_support_shows_pix", || false, || crate::support::shows_pix(&s(region), &s(key)))
}

/// Whether the one reminder is due now, reading (and on the first call starting) the record in `dir`. `busy` is a recording or a transcription.
#[no_mangle]
pub extern "C" fn mc_support_reminder_due(dir: *const c_char, now: i64, busy: bool) -> bool {
    guard("mc_support_reminder_due", || false, || crate::support::reminder_due(&path(dir), now, busy))
}

/// Writes down that the reminder was shown, so it never returns.
#[no_mangle]
pub extern "C" fn mc_support_reminder_shown(dir: *const c_char, now: i64) {
    guard("mc_support_reminder_shown", || (), || crate::support::mark_shown(&path(dir), now))
}

/// Whether this build can look for updates: it holds an update address and a usable public key (empty text means none).
#[no_mangle]
pub extern "C" fn mc_update_configured(feed: *const c_char, key: *const c_char, allow_local: bool) -> bool {
    guard("mc_update_configured", || false, || {
        let (feed, key) = (s(feed), s(key));
        crate::update::is_configured(Some(feed.as_str()).filter(|v| !v.is_empty()), Some(key.as_str()).filter(|v| !v.is_empty()), allow_local)
    })
}

/// Checks the signed update list (`feed`, `feed_len` bytes) against its signature and key and says whether a newer stable release is
/// offered: `{"status":"up_to_date"}`, `{"status":"available","release":{version,url,sha256,notes}}` or `{"status":"error","problem":code}`.
#[no_mangle]
pub extern "C" fn mc_update_check(feed: *const u8, feed_len: usize, signature: *const c_char, key: *const c_char, current: *const c_char, allow_local: bool) -> *mut c_char {
    guard("mc_update_check", || cstr(r#"{"status":"error","problem":"unreadable"}"#.into()), || {
        let bytes: &[u8] = if feed.is_null() { &[] } else { unsafe { std::slice::from_raw_parts(feed, feed_len) } };
        let json = match crate::update::check(bytes, &s(signature), &s(key), &s(current), allow_local) {
            Ok(crate::update::Outcome::UpToDate) => serde_json::json!({ "status": "up_to_date" }),
            Ok(crate::update::Outcome::Available(r)) => serde_json::json!({ "status": "available", "release": r }),
            Err(p) => serde_json::json!({ "status": "error", "problem": p.code() }),
        };
        cstr(json.to_string())
    })
}

/// The problem code of a downloaded DMG that is the wrong size or does not match the signed list's SHA-256, or empty text when it is fine.
#[no_mangle]
pub extern "C" fn mc_update_download_problem(path_text: *const c_char, sha256: *const c_char) -> *mut c_char {
    guard("mc_update_download_problem", || cstr("hash_mismatch".into()), || {
        cstr(crate::update::download_problem(&path(path_text), &s(sha256)).map(|p| p.code()).unwrap_or("").into())
    })
}

/// The problem code of the app inside a downloaded DMG (not this app, or not the promised newer version), or empty text when it is fine.
#[no_mangle]
pub extern "C" fn mc_update_app_problem(found_bundle_id: *const c_char, want_bundle_id: *const c_char, found_version: *const c_char, release_version: *const c_char, current: *const c_char) -> *mut c_char {
    guard("mc_update_app_problem", || cstr("wrong_app".into()), || {
        cstr(crate::update::app_problem(&s(found_bundle_id), &s(want_bundle_id), &s(found_version), &s(release_version), &s(current)).map(|p| p.code()).unwrap_or("").into())
    })
}

/// Why an update must wait ("recording" or "transcribing"), or empty text when it may go ahead.
#[no_mangle]
pub extern "C" fn mc_update_install_blocker(recording: bool, transcribing: bool) -> *mut c_char {
    guard("mc_update_install_blocker", || cstr("recording".into()), || cstr(crate::update::install_blocker(recording, transcribing).unwrap_or("").into()))
}

/// How this copy is signed: "developer_id", "own_certificate", "ad_hoc" or "unsigned".
#[no_mangle]
pub extern "C" fn mc_update_signing_kind(signature_valid: bool, ad_hoc: bool, developer_id: bool) -> *mut c_char {
    guard("mc_update_signing_kind", || cstr("unsigned".into()), || cstr(crate::update::signing_kind(signature_valid, ad_hoc, developer_id).into()))
}

/// The shell script of the install helper and the seconds it waits for the new app to confirm: `{"script","confirm_seconds"}`.
#[no_mangle]
pub extern "C" fn mc_update_helper() -> *mut c_char {
    guard("mc_update_helper", || cstr("{}".into()), || cstr(serde_json::json!({ "script": crate::update::HELPER_SCRIPT, "confirm_seconds": crate::update::CONFIRM_SECONDS }).to_string()))
}

/// The address of the signature that sits beside an update list.
#[no_mangle]
pub extern "C" fn mc_update_signature_url(feed: *const c_char) -> *mut c_char {
    guard("mc_update_signature_url", || cstr(String::new()), || cstr(crate::update::signature_url(&s(feed))))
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

    // Intent: keep app memory under 300 MB by querying mc_tx_audio length without
    // allocating track copies and copying directly into the caller buffer.
    #[test]
    fn mc_tx_audio_queries_length_and_copies_voice_and_glued_audio() {
        let frame = transcribe::WHISPER_RATE * 30 / 1000;
        let mut mic = vec![0.0f32; frame * 40];
        for i in frame * 10..frame * 25 {
            mic[i] = if i % 2 == 0 { 0.12 } else { -0.12 };
        }
        let comp = vec![0.0f32; mic.len()];
        let tx = mc_tx_call(mic.as_ptr(), mic.len(), comp.as_ptr(), comp.len());
        assert!(!tx.is_null());

        for which in [0, 1] {
            let len = mc_tx_audio(tx, 0, which, std::ptr::null_mut(), 0);
            assert!(len > 0, "expected non-empty audio for which={which}");
            let mut buf = vec![-2.0f32; len];
            let copied = mc_tx_audio(tx, 0, which, buf.as_mut_ptr(), buf.len());
            assert_eq!(copied, len);
            assert!(buf.iter().any(|&v| v.abs() > 0.05), "copied samples must contain speech");
            assert!(buf.iter().all(|&v| v > -1.5), "every sample slot must be written");
        }
        mc_tx_free(tx);
    }
}

// MARK: Transcription

fn json<T: serde::Serialize>(value: &T) -> *mut c_char {
    cstr(serde_json::to_string(value).unwrap_or_default())
}

fn samples<'a>(p: *const f32, len: usize) -> &'a [f32] {
    if p.is_null() || len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(p, len) }
    }
}

/// The picker's languages as `[{"code","label"}]`: the built-in ones, then the added ones (a JSON array of codes or English names).
#[no_mangle]
pub extern "C" fn mc_language_list(added_json: *const c_char) -> *mut c_char {
    guard("mc_language_list", || cstr("[]".into()), || {
        let added: Vec<String> = serde_json::from_str(&s(added_json)).unwrap_or_default();
        let list: Vec<serde_json::Value> = languages::list(&added).into_iter().map(|(code, label)| serde_json::json!({ "code": code, "label": label })).collect();
        json(&list)
    })
}

/// The code of a language given by code or English name, or an empty string when whisper does not know it.
#[no_mangle]
pub extern "C" fn mc_language_resolve(name: *const c_char) -> *mut c_char {
    guard("mc_language_resolve", || cstr(String::new()), || cstr(languages::resolve(&s(name)).unwrap_or_default().to_owned()))
}

/// Whether engine `whisper` or `parakeet` transcribes language `code` ("auto" included).
#[no_mangle]
pub extern "C" fn mc_engine_supports(engine: *const c_char, code: *const c_char) -> bool {
    guard("mc_engine_supports", || false, || match s(engine).as_str() {
        "whisper" => languages::whisper_supports(&s(code)),
        "parakeet" => languages::parakeet_supports(&s(code)),
        _ => false,
    })
}

/// The whisper models as JSON: name, size in MB, SHA-256, file name, download URL, alignment heads, English only.
#[no_mangle]
pub extern "C" fn mc_whisper_models() -> *mut c_char {
    guard("mc_whisper_models", || cstr("[]".into()), || {
        let list: Vec<serde_json::Value> = stt_models::MODELS
            .iter()
            .map(|m| serde_json::json!({ "name": m.name, "size_mb": m.size_mb, "sha256": m.sha256, "file": m.file(), "url": m.url(), "aheads": m.aheads, "english_only": m.english_only }))
            .collect();
        json(&list)
    })
}

/// A transcription of a recording: the mic and the computer audio as 16 kHz mono f32. Free with `mc_tx_free`.
#[no_mangle]
pub extern "C" fn mc_tx_call(mic: *const f32, mic_len: usize, computer: *const f32, computer_len: usize) -> *mut Transcription {
    guard("mc_tx_call", std::ptr::null_mut, || Box::into_raw(Box::new(Transcription(Mutex::new(Job::call(samples(mic, mic_len), samples(computer, computer_len)))))))
}

/// A transcription of one imported file as 16 kHz mono f32.
#[no_mangle]
pub extern "C" fn mc_tx_imported(track: *const f32, len: usize) -> *mut Transcription {
    guard("mc_tx_imported", std::ptr::null_mut, || Box::into_raw(Box::new(Transcription(Mutex::new(Job::imported(samples(track, len)))))))
}

#[no_mangle]
pub extern "C" fn mc_tx_free(t: *mut Transcription) {
    if !t.is_null() {
        drop(unsafe { Box::from_raw(t) });
    }
}

fn with_job<T>(t: *mut Transcription, fallback: T, f: impl FnOnce(&mut Job) -> T) -> T {
    if t.is_null() {
        return fallback;
    }
    f(&mut lock(&unsafe { &*t }.0))
}

/// `{"empty","order":[side...],"shares":[..],"kinds":["you"|"remote"|"imported"...],"voice":[bool...],"duration_secs"}`; `voice` says whether the speaker model has anything to hear on a side.
#[no_mangle]
pub extern "C" fn mc_tx_info(t: *mut Transcription) -> *mut c_char {
    guard("mc_tx_info", || cstr("{}".into()), || {
        with_job(t, cstr("{}".into()), |job| {
            let kinds: Vec<&str> = job.sides.iter().map(|s| match s.kind {
                transcribe::SideKind::You => "you",
                transcribe::SideKind::Remote => "remote",
                transcribe::SideKind::Imported => "imported",
            }).collect();
            let voice: Vec<bool> = (0..job.sides.len()).map(|i| job.has_voice_audio(i)).collect();
            json(&serde_json::json!({ "empty": job.is_empty(), "order": job.order(), "shares": job.shares(), "kinds": kinds, "voice": voice, "duration_secs": job.duration_secs() }))
        })
    })
}

/// Copies audio of a side into `out` (`which` 0: what the speaker model hears, 1: the glued stretches for the engine) and returns its length in samples; with a null `out` only the length.
#[no_mangle]
pub extern "C" fn mc_tx_audio(t: *mut Transcription, side: usize, which: i32, out: *mut f32, capacity: usize) -> usize {
    guard("mc_tx_audio", || 0, || {
        with_job(t, 0, |job| {
            if side >= job.sides.len() {
                return 0;
            }
            if which == 0 {
                if out.is_null() || capacity == 0 {
                    return job.voice_audio_len(side);
                }
                return job.copy_voice_audio(side, unsafe { std::slice::from_raw_parts_mut(out, capacity) });
            }
            let audio = job.glued_audio(side);
            if !out.is_null() && capacity > 0 {
                let n = audio.len().min(capacity);
                unsafe { std::ptr::copy_nonoverlapping(audio.as_ptr(), out, n) };
            }
            audio.len()
        })
    })
}

/// What the speaker model found on a side: a JSON array of `[start_ms, end_ms, speaker_id]`, or an empty string when the model failed. `speakers` fixes the people of an imported file (0: automatic, 1: skip the model).
#[no_mangle]
pub extern "C" fn mc_tx_set_voices(t: *mut Transcription, side: usize, raw_json: *const c_char, speakers: i32) {
    guard("mc_tx_set_voices", || (), || {
        let text = s(raw_json);
        let raw = if text.is_empty() { None } else { serde_json::from_str::<Vec<(i64, i64, i32)>>(&text).ok() };
        let fixed = if speakers > 0 { Some(speakers as usize) } else { None };
        with_job(t, (), |job| if side < job.sides.len() { job.set_voices(side, raw, fixed) })
    })
}

/// "Speaker: text" for a line an engine just produced (times in the glued audio), or null for a noise marker.
#[no_mangle]
pub extern "C" fn mc_tx_live_line(t: *mut Transcription, side: usize, start_ms: i64, end_ms: i64, text: *const c_char) -> *mut c_char {
    guard("mc_tx_live_line", std::ptr::null_mut, || {
        with_job(t, std::ptr::null_mut(), |job| {
            if side >= job.sides.len() {
                return std::ptr::null_mut();
            }
            job.live_line(side, start_ms, end_ms, &s(text)).map_or(std::ptr::null_mut(), cstr)
        })
    })
}

/// Hands over the words of one side's pass, a JSON array of `{"text","start_ms","end_ms","no_speech","segment"}` with glued-audio times.
#[no_mangle]
pub extern "C" fn mc_tx_add_words(t: *mut Transcription, side: usize, words_json: *const c_char) -> bool {
    guard("mc_tx_add_words", || false, || {
        let Ok(words) = serde_json::from_str::<Vec<Word>>(&s(words_json)) else { return false };
        with_job(t, false, |job| {
            if side >= job.sides.len() {
                return false;
            }
            job.add_words(side, &words);
            true
        })
    })
}

/// The transcript as JSON `{"segments":[...],"language","duration_secs"}`.
#[no_mangle]
pub extern "C" fn mc_tx_finish(t: *mut Transcription, language: *const c_char) -> *mut c_char {
    guard("mc_tx_finish", || cstr("{}".into()), || with_job(t, cstr("{}".into()), |job| json(&job.finish(&s(language)))))
}

/// Writes `transcript.md` and updates the manifest of the meeting folder `dir`. `transcript_json` is `mc_tx_finish`'s answer; `date` the local `YYYY-MM-DD HH:MM`; Returns "" on success or the error.
#[no_mangle]
pub extern "C" fn mc_tx_write(dir: *const c_char, transcript_json: *const c_char, date: *const c_char, model: *const c_char) -> *mut c_char {
    guard("mc_tx_write", || cstr("internal error".into()), || {
        #[derive(serde::Deserialize)]
        struct T {
            segments: Vec<transcribe::Segment>,
            language: String,
            duration_secs: i64,
        }
        let Ok(t) = serde_json::from_str::<T>(&s(transcript_json)) else { return cstr("the transcript could not be read".into()) };
        let dir = path(dir);
        let Some((_, mut manifest)) = crate::manifest::open(&dir, 0) else { return cstr("the meeting has no manifest".into()) };
        let transcript = transcribe::Transcript { segments: t.segments, language: t.language, duration_secs: t.duration_secs };
        match result::apply(&dir, &mut manifest, &s(date), &transcript, &s(model)) {
            Ok(()) => cstr(String::new()),
            Err(e) => cstr(format!("could not write the transcript: {e}")),
        }
    })
}

/// The audio to transcribe in a meeting folder: `{"call":{"mic","computer"}}` or `{"single":{"file"}}`; an empty string when there is none.
#[no_mangle]
pub extern "C" fn mc_tx_sources(dir: *const c_char) -> *mut c_char {
    guard("mc_tx_sources", || cstr(String::new()), || {
        let dir = path(dir);
        let Some((_, manifest)) = crate::manifest::open(&dir, 0) else { return cstr(String::new()) };
        match result::sources(&dir, &manifest) {
            Some(sources) => json(&sources),
            None => cstr(String::new()),
        }
    })
}

/// Creates the folder and manifest of an imported file and returns the folder (null on failure). `speakers` 0 is automatic.
#[no_mangle]
pub extern "C" fn mc_import_create(root: *const c_char, title: *const c_char, started_at: i64, utc_offset_secs: i64, file_name: *const c_char, language: *const c_char, speakers: i32, duration_secs: i64) -> *mut c_char {
    guard("mc_import_create", std::ptr::null_mut, || {
        let fixed = if speakers > 0 { Some(speakers as usize) } else { None };
        match result::create_import(&path(root), &s(title), started_at, utc_offset_secs, &s(file_name), &s(language), fixed, duration_secs) {
            Ok(dir) => cstr(dir.to_string_lossy().into_owned()),
            Err(_) => std::ptr::null_mut(),
        }
    })
}

/// The Markdown of a transcript (`mc_tx_finish`'s JSON), as `transcript.md` is written.
#[no_mangle]
pub extern "C" fn mc_tx_markdown(title: *const c_char, date: *const c_char, transcript_json: *const c_char) -> *mut c_char {
    guard("mc_tx_markdown", || cstr(String::new()), || {
        #[derive(serde::Deserialize)]
        struct T {
            segments: Vec<transcribe::Segment>,
            language: String,
            duration_secs: i64,
        }
        let Ok(t) = serde_json::from_str::<T>(&s(transcript_json)) else { return cstr(String::new()) };
        cstr(transcribe::to_markdown(&s(title), &s(date), &transcribe::Transcript { segments: t.segments, language: t.language, duration_secs: t.duration_secs }))
    })
}

/// Numbered speaker turns from raw stretches (`[[start_ms, end_ms, id]...]`), as `[{"speaker","start","end"}]` in seconds. `speakers` 0 is automatic.
#[no_mangle]
pub extern "C" fn mc_diarize_turns(raw_json: *const c_char, speakers: i32) -> *mut c_char {
    guard("mc_diarize_turns", || cstr("[]".into()), || {
        let raw = serde_json::from_str::<Vec<(i64, i64, i32)>>(&s(raw_json)).unwrap_or_default();
        let turns = crate::diarize::finish(raw, if speakers > 0 { Some(speakers as usize) } else { None });
        let list: Vec<serde_json::Value> = turns.iter().map(|t| serde_json::json!({ "speaker": t.speaker, "start": t.start_ms as f64 / 1000.0, "end": t.end_ms as f64 / 1000.0 })).collect();
        json(&list)
    })
}
