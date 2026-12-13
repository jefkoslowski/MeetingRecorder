// The C interface of the Rust core (core/src/ffi.rs). Every returned string is released with mc_free.
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

typedef struct Wave Wave;
typedef struct Track Track;

// The newest panic caught at this boundary, then cleared; an empty string when there was none.
char *mc_take_panic(void);
void mc_free(char *p);
// A file-name-safe version of `text`.
char *mc_safe_name(const char *text);
// `YYYYMMDDHHMM name` for a Unix time in the local time with the given UTC offset.
char *mc_folder_name(int64_t started_at, int64_t utc_offset_secs, const char *title);
char *mc_format_elapsed(int64_t secs);
// A linear peak on the -60 dB..0 dB scale, 0..1.
double mc_meter_level(float peak);
Wave *mc_wave_new(size_t capacity);
void mc_wave_push(Wave *w, double value);
// Copies up to `capacity` readings, oldest first, into `out`; returns how many.
size_t mc_wave_copy(Wave *w, double *out, size_t capacity);
void mc_wave_free(Wave *w);
// A capture-side track; `now` is seconds on a monotonic clock, the same one for every call.
Track *mc_track_new(double now);
// Starts writing the raw samples to `file`; false when it cannot be opened.
bool mc_track_begin(Track *t, const char *file, double now);
// Called from the audio thread with mono 48 kHz Int16 samples. `captured_at` is when the last sample was captured, on the same clock as `now`.
void mc_track_receive(Track *t, const int16_t *samples, size_t count, double now, double captured_at);
// Called about ten times a second: a device that is gone is filled with silence.
void mc_track_tick(Track *t, double now);
// The capture feeding the track was rebuilt: its next chunk catches the track up with the clock.
void mc_track_rearm(Track *t);
void mc_track_set_paused(Track *t, bool paused, double now);
void mc_track_end(Track *t);
// The loudest peak since the last call, 0..1.
float mc_track_take_peak(Track *t);
// True when the track has produced only digital silence for `seconds` since it was created.
bool mc_track_silent_for(Track *t, double seconds, double now);
void mc_track_free(Track *t);
// JSON array of the transcript language codes.
char *mc_languages(void);
// The ids to record: `request_json` is {"present": [...], "default": id|null, "chosen": [...]|null}; returns a JSON array.
char *mc_pick_mics(const char *request_json);
// Creates the session folder with its record (JSON `SessionRecord`); returns the folder, or null.
char *mc_session_create(const char *root, const char *record_json);
void mc_session_remove(const char *root, const char *id);
// JSON array of the sessions whose process is gone, oldest first.
char *mc_session_orphans(const char *root);
// Seconds recorded so far in a session (JSON `SessionRecord`).
int64_t mc_session_duration(const char *root, const char *record_json);
// Plans the export of a session: {"folder","staging","work_dir","jobs":[...]} or {"error": "nothing_recorded" | "<message>"}.
char *mc_export_prepare(const char *record_json, const char *session_dir, const char *meetings_root, int64_t utc_offset_secs);
// Moves the finished staging folder to its final name; returns the folder, or null on failure.
char *mc_export_finish(const char *staging, const char *folder);
// Removes the hidden staging folder a save left in the meetings folder for a session.
void mc_export_discard(const char *meetings_root, const char *id);
// JSON array of the meetings under `root`, newest first.
char *mc_library_scan(const char *root, int64_t utc_offset_secs);
// A meeting folder or its manifest: {"dir","manifest","labels","layout","mics"}, or null.
char *mc_meeting_open(const char *path_in, int64_t utc_offset_secs);
// Renames a meeting; {"ok": new folder} or {"error": message}.
char *mc_meeting_rename(const char *dir, const char *title, int64_t utc_offset_secs);
// Names speaker `index`; {"ok": ""} or {"error": message}.
char *mc_meeting_set_speaker(const char *dir, size_t index, const char *name, int64_t utc_offset_secs);
// Sets the transcript language of a meeting; {"ok": ""} or {"error": message}.
char *mc_meeting_set_language(const char *dir, const char *language, int64_t utc_offset_secs);
// {"title","segments":[{"start_ms","speaker","text"}]} of a transcript's Markdown.
char *mc_transcript_parse(const char *markdown);
// Applies one edit ({"op": "text"|"next"|"delete"|"title", ...}) and returns the new Markdown, or null.
char *mc_transcript_edit(const char *markdown, const char *edit_json);
// JSON array of the indexes of the turns that contain `query`.
char *mc_transcript_find(const char *markdown, const char *query);
// The match after or before `current` (-1 for none) among `count` match indexes; -1 when there are none.
int64_t mc_find_step(const int64_t *matches, size_t count, int64_t current, bool forward, int64_t from_line);
// The index of the turn playing at `position_ms` among `count` ascending start times; -1 before the first.
int64_t mc_segment_at(const int64_t *starts_ms, size_t count, int64_t position_ms);
// One `[time] speaker: text` line per turn.
char *mc_transcript_plain(const char *markdown);
// The loudest absolute sample of each run of `per_peak` frames, written to `out`; returns how many.
size_t mc_block_peaks(const float *samples, size_t count, size_t per_peak, float *out, size_t capacity);
// Fills `out` with `columns` values covering the fraction from..to of `count` peaks.
void mc_peak_columns(const float *peaks, size_t count, double from, double to, float *out, size_t columns);
// Plans a trimmed copy: {"staging","folder","files","start_us","duration_us"} or {"error": message}.
char *mc_trim_prepare(const char *dir, int64_t start_us, int64_t until_us, const char *title, int64_t utc_offset_secs);
// The coding agents that can be run without tools and are installed: [{"id","name","program"}].
char *mc_agents(const char *home);
// Whether a meeting of this many seconds gets chapters.
bool mc_chapters_eligible(int64_t duration_secs);
// Makes a meeting's chapters with an agent (blocking, minutes) and saves them in the manifest and transcript; {"ok": ""} or {"error": message}.
char *mc_chapters_make(const char *dir, const char *agent_id, const char *program, int64_t utc_offset_secs);
// The saved actions: [{"id","name","kind","target","auto","start"}].
char *mc_actions_load(const char *file);
// Saves the actions; {"ok": ""} or {"error": message}.
char *mc_actions_save(const char *file, const char *actions_json);
// Runs an action (JSON) on a meeting, blocking: {"message","url"} or {"error": message}.
char *mc_actions_run(const char *action_json, const char *dir, int64_t utc_offset_secs);
// Runs an action (JSON) from the start view with no meeting, blocking: {"message","url"} or {"error": message}.
char *mc_actions_run_start(const char *action_json);
// The names in the user's Shortcuts library, as a JSON array.
char *mc_actions_shortcuts(void);
// A text that changes when the meeting's transcript or manifest does.
char *mc_actions_fingerprint(const char *dir);
// Starts an import: {"staging","folder"} or {"error": message}; put audio.m4a in staging, then mc_export_finish.
char *mc_import_prepare(const char *root, const char *file_name, int64_t now, int64_t duration_secs, int64_t utc_offset_secs);
// The paragraphs of the notes and the one with the cursor: {"paragraphs": [[start, end]], "lit": index | null}, in UTF-16 units.
char *mc_notes_lit(const char *text, size_t cursor);
// The UTF-16 offset where the next or previous paragraph starts; -1 when there is none.
int64_t mc_notes_jump(const char *text, size_t cursor, bool forward);
// Orders the cameras ([{"id","name","virtual_camera"}]) and picks the one to record: {"cameras": [...], "pick": id | null}.
char *mc_webcam_choose(const char *cameras_json, const char *saved);
// Lists a finished camera part of a session with its place on the audio's clock.
bool mc_webcam_add_part(const char *session_dir, const char *file, double start, double end);
