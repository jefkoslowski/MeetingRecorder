# Meeting Recorder for macOS

A native macOS port of [omarchy-meeting-recorder](https://github.com/jankeesvw/omarchy-meeting-recorder)
1.9.0 by Jankees van Woezik (MIT). The folder naming and the `.meeting-recorder` manifest are the
original's, byte for byte. Audio is saved as `.m4a` (AAC) instead of Ogg Opus, so the original,
which looks only for `audio.ogg` and `.tracks/*.ogg`, does not play these meetings.

This covers the recorder and the meeting window (library, player, transcript editing). Transcription,
chapters and webcam notes come in other parts.

## What it does

- Records one or several microphones (several are mixed by gain sharing, as the original's
  `audio.rs` does) and, as its own track, the audio the Mac plays, through a Core Audio
  process tap that excludes this app. The tap follows the default output device.
- Writes every track to disk as it arrives. After a crash the next launch offers Save, Later or Discard.
- On Stop, levels each track to the same speech loudness and saves
  `~/Documents/Meetings/YYYYMMDDHHMM name/` with the manifest, the audio and hidden `.tracks/mic.m4a` and `.tracks/computer.m4a` mono copies (AAC).
  With the Separate format and several microphones, each microphone is also kept as FLAC under `mics/`,
  named after its device.
- Menu bar item, floating compact panel and App Intents (Start, Pause or Resume, Stop, Toggle Compact Panel).
- Main window in the style of Voice Memos: a sidebar library of every folder in `~/Documents/Meetings`
  grouped by day (Finder changes appear live), the meeting in the detail and an inspector (Option-Command-I)
  with the name (renaming renames the folder and the transcript heading), one field per speaker (two speakers
  given one name merge; your own name is remembered for new meetings), chapters and the language.
- Player: two-lane waveform (microphone above the line, the Mac's audio below), click to seek, Space plays or
  pauses, the playing line is highlighted and followed. Separate-files meetings are mixed on the fly.
- Transcript rows (time, speaker, text): click to play from a line; hover to edit in place, give a line to the
  next speaker or delete it. Every change is undoable (Command-Z). Command-F finds, Return and Shift-Return step
  between matches. Copy transcript (Shift-Command-C), Share, Show in Finder.
- Drag across the waveform and Save as New Meeting cuts audio, video, transcript and chapters (as the
  original's `trim.rs`) and leaves the original untouched. Only `.m4a`, `.flac` and `.mp4` files are cut;
  Ogg Opus meetings from the original cannot be played.
- Double-clicking a `.meeting-recorder` file opens that meeting; Command-N opens another window; transcripts are
  indexed by Spotlight. Closing or quitting while recording or transcribing asks first.
- English and Brazilian Portuguese.

Requires macOS 26 or later. Microphone and system-audio permissions are asked for in the first-run
onboarding. macOS has no public way to check the system-audio permission; if the computer-audio track
stays digitally silent the app explains how to allow it in System Settings.

## Build

The logic is a Rust core (`core/`, a static library) linked into a native Swift app, as in
[Qwerky](https://github.com/jefkoslowski/Qwerky). Requires Rust (rustup), XcodeGen and Xcode 26 or later.

```sh
brew install xcodegen
scripts/test.sh        # cargo tests, encoder tests, full app build
```

The build is signed ad hoc, so macOS forgets granted permissions after each rebuild.

## Credits and license

MIT. See [LICENSE](LICENSE), which also carries the original project's license.
The reverse-engineering skill under `.claude/skills` is [morluto/rea](https://github.com/morluto/rea) (MIT).
