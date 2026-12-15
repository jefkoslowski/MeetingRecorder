// The C interface of the Rust core (core/src/ffi.rs). Every returned string is released with mc_free.
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

typedef struct Wave Wave;
typedef struct Track Track;
typedef struct Transcription Transcription;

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
// Whether a meeting of this many seconds gets chapters.
bool mc_chapters_eligible(int64_t duration_secs);
// The model chapters are made with: {"name","file","url","size_bytes","sha256","license","context_tokens","budget_tokens"}.
char *mc_chapters_model(void);
// Answers `prompt` with the model that runs on this Mac: writes the answer, NUL-terminated, into `out` (`cap` bytes) and returns its length, or -1 when the model cannot run.
typedef int64_t (*MCTitleFn)(void *user, const char *prompt, char *out, size_t cap);
// Makes a meeting's chapters, one title per part from `ask` (blocking), and saves them in the manifest and transcript; {"ok": ""} or {"error": message}.
char *mc_chapters_make(const char *dir, int64_t budget_tokens, MCTitleFn ask, void *user, int64_t utc_offset_secs);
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
// The keys of the old defaults domain to copy into the new one.
char *mc_identity_settings_to_copy(const char *old_json, const char *new_json, bool already_done);
// The static Pix BR Code for a key, merchant name and city.
char *mc_support_pix_payload(const char *key, const char *name, const char *city);
// Whether the Support window offers Pix on a Mac in this region.
bool mc_support_shows_pix(const char *region, const char *key);
// Whether the one reminder is due now; the first call starts the fourteen days. busy: recording or transcribing.
bool mc_support_reminder_due(const char *dir, int64_t now, bool busy);
// Writes down that the reminder was shown, so it never returns.
void mc_support_reminder_shown(const char *dir, int64_t now);
// Updates. Whether this build holds an update address and a usable public key.
bool mc_update_configured(const char *feed, const char *key, bool allow_local);
// Checks the signed update list: {"status":"up_to_date"|"available"|"error", ...}.
char *mc_update_check(const uint8_t *feed, size_t feed_len, const char *signature, const char *key, const char *current, bool allow_local);
// Problem codes (empty text for none) for a downloaded DMG and for the app inside it.
char *mc_update_download_problem(const char *path_text, const char *sha256);
char *mc_update_app_problem(const char *found_bundle_id, const char *want_bundle_id, const char *found_version, const char *release_version, const char *current);
// Why an install must wait ("recording", "transcribing") or empty text; how a copy is signed; the helper script; the signature address.
char *mc_update_install_blocker(bool recording, bool transcribing);
char *mc_update_signing_kind(bool signature_valid, bool ad_hoc, bool developer_id);
char *mc_update_helper(void);
char *mc_update_signature_url(const char *feed);
// The paragraphs of the notes and the one with the cursor: {"paragraphs": [[start, end]], "lit": index | null}, in UTF-16 units.
char *mc_notes_lit(const char *text, size_t cursor);
// The UTF-16 offset where the next or previous paragraph starts; -1 when there is none.
int64_t mc_notes_jump(const char *text, size_t cursor, bool forward);
// Orders the cameras ([{"id","name","virtual_camera"}]) and picks the one to record: {"cameras": [...], "pick": id | null}.
char *mc_webcam_choose(const char *cameras_json, const char *saved);
// Lists a finished camera part of a session with its place on the audio's clock.
bool mc_webcam_add_part(const char *session_dir, const char *file, double start, double end);

// The picker's languages as JSON [{"code","label"}]: the built-in ones, then the added ones (a JSON array of codes or English names).
char *mc_language_list(const char *added_json);
// The code of a language given by code or English name; an empty string when whisper does not know it.
char *mc_language_resolve(const char *name);
// Whether engine "whisper" or "parakeet" transcribes language `code` ("auto" included).
bool mc_engine_supports(const char *engine, const char *code);
// The whisper models as JSON: name, size_mb, sha256, file, url, aheads, english_only.
char *mc_whisper_models(void);
// A transcription of a recording: the mic and the computer audio as 16 kHz mono f32. Free with mc_tx_free.
Transcription *mc_tx_call(const float *mic, size_t mic_len, const float *computer, size_t computer_len);
// A transcription of one imported file as 16 kHz mono f32.
Transcription *mc_tx_imported(const float *track, size_t len);
void mc_tx_free(Transcription *t);
// {"empty","order","shares","kinds","voice","duration_secs"}.
char *mc_tx_info(Transcription *t);
// Copies audio of a side into `out` (which 0: what the speaker model hears, 1: the glued stretches for the engine); returns its length in samples, with a null `out` only the length.
size_t mc_tx_audio(Transcription *t, size_t side, int32_t which, float *out, size_t capacity);
// What the speaker model found on a side: a JSON array of [start_ms, end_ms, speaker_id], or an empty string when it failed. `speakers` fixes the people of an import (0 automatic, 1 skips the model).
void mc_tx_set_voices(Transcription *t, size_t side, const char *raw_json, int32_t speakers);
// "Speaker: text" for a line an engine just produced (times in the glued audio), or null for a noise marker.
char *mc_tx_live_line(Transcription *t, size_t side, int64_t start_ms, int64_t end_ms, const char *text);
// Hands over one side's words, a JSON array of {"text","start_ms","end_ms","no_speech","segment"} in glued-audio times.
bool mc_tx_add_words(Transcription *t, size_t side, const char *words_json);
// The transcript as JSON {"segments","language","duration_secs"}.
char *mc_tx_finish(Transcription *t, const char *language);
// Writes transcript.md and updates the manifest of a meeting folder; returns "" on success or the error.
char *mc_tx_write(const char *dir, const char *transcript_json, const char *date, const char *model);
// The audio to transcribe in a meeting folder: {"call":{"mic","computer"}} or {"single":{"file"}}; "" when there is none.
char *mc_tx_sources(const char *dir);
// Creates the folder and manifest of an imported file and returns the folder (null on failure); speakers 0 is automatic.
char *mc_import_create(const char *root, const char *title, int64_t started_at, int64_t utc_offset_secs, const char *file_name, const char *language, int32_t speakers, int64_t duration_secs);
// The Markdown of a transcript (mc_tx_finish's JSON), as transcript.md is written.
char *mc_tx_markdown(const char *title, const char *date, const char *transcript_json);
// Numbered speaker turns from raw stretches [[start_ms, end_ms, id]...], as [{"speaker","start","end"}] in seconds; speakers 0 is automatic.
char *mc_diarize_turns(const char *raw_json, int32_t speakers);
