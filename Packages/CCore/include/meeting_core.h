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
