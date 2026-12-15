# How Meeting Recorder works

This page describes each behaviour in detail. The [README](../README.md) is the short version.

## Recording

- Records one or several microphones, and, as its own track, the audio the Mac plays, through a Core Audio
  process tap that excludes Meeting Recorder. The tap follows the default output device.
- Several microphones are mixed by gain sharing, as the original's `audio.rs` does.
- Writes every track to disk as it arrives. After a crash the next launch offers Save, Later or Discard.
- On Stop, levels each track to the same speech loudness and saves
  `~/Documents/Meetings/YYYYMMDDHHMM name/` with the manifest, the audio and hidden `.tracks/mic.m4a` and
  `.tracks/computer.m4a` mono copies (AAC).
- With the Separate format and several microphones, each microphone is also kept as FLAC under `mics/`, named after its device.
- A menu bar item, a floating compact panel and App Intents (Start, Pause or Resume, Stop, Toggle Compact Panel).

Requires macOS 26 or later. Microphone and system-audio permissions are asked for in the first-run onboarding.
macOS has no public way to check the system-audio permission; if the computer-audio track stays digitally silent
the app explains how to allow it in System Settings.

## Meetings

- The main window is a sidebar library of every folder in `~/Documents/Meetings`, grouped by day. Finder changes appear live.
- The meeting is in the detail, with an inspector (Option-Command-I) for the name (renaming renames the folder and
  the transcript heading), one field per speaker (two speakers given one name merge; your own name is remembered for
  new meetings), chapters and the language.
- Player: two-lane waveform (microphone above the line, the Mac's audio below), click to seek, Space plays or pauses,
  the playing line is highlighted and followed. Separate-files meetings are mixed on the fly.
- Transcript rows (time, speaker, text): click to play from a line; hover to edit in place, give a line to the next
  speaker or delete it. Every change is undoable (Command-Z). Command-F finds, Return and Shift-Return step between
  matches. Copy transcript (Shift-Command-C), Share, Show in Finder.
- Drag across the waveform and Save as New Meeting cuts audio, video, transcript and chapters (as the original's
  `trim.rs`) and leaves the original untouched. Only `.m4a`, `.flac` and `.mp4` files are cut; Ogg Opus meetings from
  the original cannot be played.
- Double-clicking a `.meeting-recorder` file opens that meeting; Command-N opens another window; transcripts are
  indexed by Spotlight. Closing or quitting while recording or transcribing asks first.

## Transcription

- Three engines turn the audio into words with times: whisper.cpp, Apple's SpeechAnalyzer, and Parakeet v3 (through
  FluidAudio). Choose one in Settings, Transcription. The whisper.cpp engine offers ten models, from tiny to large-v3,
  and uses large-v3-turbo unless you pick another.
- A speech model is downloaded in two ways (the chapters model is downloaded from Settings, Chapters). You can start its download in Settings, Transcription, or from the banner in the
  recording window. A transcription also downloads a missing model or the Apple language assets itself, the first time it needs
  them, with its size and progress shown. The speaker model is fetched the same way when speakers are worked out.
  Updates are the only other download.
- Speakers come from NVIDIA's Nemotron 3 Diarization on the Neural Engine, through FluidAudio. When its model is not on
  your Mac yet, it is fetched from Hugging Face before the speakers are worked out.
- The transcript is written as `transcript.md`, with a `## Chapters` list at the top when chapters exist.

## Chapters

For meetings of 3 minutes or longer, a small language model (Qwen3.5-2B, Apache-2.0, 1.28 GB) divides the transcript. It
runs only on your Mac, through llama.cpp on the GPU, and making chapters never uses the network: the transcript goes
nowhere. The model is a file you download once, from Settings, Chapters, and the app checks it against a pinned SHA-256.
The core cuts the transcript into consecutive parts of 5 minutes or one twelfth of the meeting, whichever is longer, and
more when a part would not fit the model's context (counted in UTF-8 bytes, so Chinese, Russian and other scripts are cut as well). It asks the model for one title of 2 to 6 words per part, cleans each
title (markdown, numbering and quotes removed), joins neighbouring parts with the same title, joins a short last part to the
one before it, and keeps at most 12 chapters. Each chapter starts at its part's first line. The titles are written in the
language of the transcript. `chapters_by` in the manifest names the model.

Settings, Chapters has a switch, Make chapters after each transcript, on by default. When it is on, chapters are made
as soon as a transcript is finished. When it is off, none are, and the Make Chapters button in the inspector still works.
When the model is not on your Mac, or the Mac has too little memory to run it, Settings says why in one sentence and the
inspector shows no Make Chapters button. Chapters show in the inspector, as headings in the transcript, as markers on the
waveform (the title on hover) and as a `## Chapters` list at the top of `transcript.md`. Under 3 minutes the button does
not appear either.

## Actions

Settings, Actions tab: each is a Shortcut from your library or a shell script. Scripts run in the meeting folder with
the folder as `$1` and `MEETING_AUDIO`, `MEETING_DATE`, `MEETING_DIR`, `MEETING_DURATION`, `MEETING_LANGUAGE`,
`MEETING_MANIFEST`, `MEETING_SPEAKERS`, `MEETING_STARTED_AT`, `MEETING_TITLE` and `MEETING_TRANSCRIPT` set; a Shortcut
gets the folder as its input. The last line printed is shown, with an Open button for a link, and a transcript or
manifest the action changed is read again. Copy Transcript, Show in Finder and Copy Path come first in the Actions menu.
Run after each transcript runs an action once the transcript and chapters are done; Show on start view adds it to the
start view, where it runs in your home folder with no meeting.

App Intents work with Shortcuts, Spotlight and Siri: Start, Pause or Resume, Stop, Transcribe File, Get Last Meeting
Folder and Wait for Meeting (returns the folder, optionally as soon as the audio is saved).

## Webcam

An optional `webcam.mp4` holds the picture from a camera, with no sound. It needs camera permission, and it is cut
with the meeting when you save a trimmed copy.

## Permissions

The app asks in its first-run screen, with the reason, before macOS shows its own prompt.

| Permission | Why | Where to change it |
| --- | --- | --- |
| Microphone | Your side of the meeting | System Settings > Privacy & Security > Microphone |
| System audio recording | The other people in a call, as its own track | System Settings > Privacy & Security > Screen & System Audio Recording |
| Camera | Optional `webcam.mp4`, picture only | System Settings > Privacy & Security > Camera |
| Documents folder | Meetings are saved in `~/Documents/Meetings` | System Settings > Privacy & Security > Files and Folders |

The app is not sandboxed. Its only entitlements are microphone and camera access; system-audio access comes from the usage
description alone.

## Updates

A release build checks GitHub for a newer version shortly after it starts and then every 24 hours while it is open, and when you choose Check for Updates. The switch is in
Settings, Updates, and is on by default. A build from source has no update address and never checks.

The update list (`feed.json`, with `feed.json.sig` beside it) names one stable version, its disk image address and the
disk image's SHA-256. The app checks the signature first, then the disk image's hash, then that the app inside is
Meeting Recorder at the promised, newer version with an intact code signature. It never installs during a recording or
a transcription, and puts the old version back if the new one does not confirm that it started within 60 seconds.

## Support

The menu bar item has Support Meeting Recorder…, which opens a window with GitHub Sponsors and Ko-fi. On a Mac whose
region is Brazil it also shows Pix, drawn on the Mac with a Copy button for its code. Sponsors and Ko-fi open in your
browser; Pix opens nothing. The app sends nothing. One reminder appears after 14 days.

## Settings and languages

Settings has four panes: Transcription (the engine and its models), Actions, Chapters (the switch and the chapters model) and Updates.
Microphones and computer audio are chosen in the Recording options menu beside the Record button in the toolbar. The app is in English and Brazilian Portuguese.

## Accessibility

VoiceOver reads the waveform's position, each input's level while recording, every transcript line with actions for
play, edit, give and delete, and the player controls. Everything is reachable from the keyboard. Reduce Motion,
Reduce Transparency and Increase Contrast are followed: highlights, waveform strokes and the live waves get stronger
when Increase Contrast is on, and the glass controls turn opaque with Reduce Transparency.

## Keyboard

- Press Command-R (Recording > Start Recording), or use the menu bar item or the compact panel (Control-Command-J).
- Pause with Control-Command-P, stop with Command-period. Discard asks first.
- In the transcript, Tab to a line, then Return plays from it, E edits, N gives it to the next speaker and Delete
  removes it. In the waveform, Left and Right Arrow move 5 seconds and Space plays or pauses.
