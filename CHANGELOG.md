# Changelog

All notable changes to Meeting Recorder are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.0] - 2026-12-16

### Changed

- The download is signed with an Apple Developer ID and notarized by Apple, so macOS opens it after the usual question for an app from the internet, with no Open Anyway steps in System Settings. The app inside the disk image carries its own notarization ticket too. The README's install steps and the disk image window no longer mention an extra first-open step.
- After updating from 0.1.1 or earlier, macOS asks once more for access to the microphone, the audio the Mac plays and the camera, because the app is now signed by a different certificate.
- `scripts/make-dmg.sh --notarize` takes the Developer ID certificate and an App Store Connect API key from a secret store, signs in a throwaway keychain, has Apple notarize the app and then the disk image, and staples both. `scripts/check-notarized.sh` refuses an app or image that Gatekeeper would not accept as notarized Developer ID code.

## [0.1.1] - 2026-12-15

### Changed

- Chapters are made by a small language model that runs only on your Mac (Qwen3.5-2B, a 1.28 GB download from Settings, Chapters), not by Claude Code or Codex. The transcript is never sent anywhere, and making chapters uses no network. The transcript is cut into parts of 5 minutes or a twelfth of the meeting, each part gets one title, and neighbours with the same title are joined, for at most 12 chapters.
- `scripts/hardened-proof.sh` proves the chapters feature with the real model in place of the coding agent.

### Added

- Settings > Chapters has a switch, Make chapters after each transcript, on by default. When it is off, no chapters are made automatically and the inspector's Make Chapters button still works. When the model cannot run, Settings says why and the inspector shows no button.

### Removed

- The coding agent picker in Settings > Chapters, the Claude Code and Codex integration, and the `chaptersAgent` setting.

### Fixed

- The app's own words match what it does. The Updates footer in Settings says Meeting Recorder checks GitHub for a newer version shortly after it starts and then every 24 hours while it is open (it said once a day), and the welcome sheet says the microphone and the Mac's audio are recorded as separate tracks. The Brazilian Portuguese texts and `docs/how-it-works.md` say the same.
- Transcribe File in Shortcuts runs chapters and automatic actions once. It ran both twice, so a Shortcut or script action could fire two times for one file.
- Wait for Meeting returns after a recording's transcript, chapters and automatic actions are done, instead of after about 3 seconds without a transcript. When the transcription fails, is stopped or never starts, the Shortcut stops with a message saying so.
- VoiceOver reads the launch check's fixes: range and reorder controls work without dragging, the waveform is a slider, the menu bar item is named for the app and says paused or recording, transcript rows have a default action, welcome icons are hidden, and the Allow, Download, Remove, Notes and Inspector controls say what they act on.
- A recording keeps its last few milliseconds of audio. Converting a device's audio to 48 kHz holds some frames back, up to about 10 ms, and those frames were lost when the recording stopped; each input now hands them to its track before the file closes.

## [0.1.0] - 2026-12-14

First public version. Earlier work is not listed.

### Added

- The release build is universal: it runs natively on Apple silicon and on Intel Macs. The Rust core, whisper.cpp and Opus are built for both, and the build fails unless every binary in the app lists both.
- The disk image is named `Meeting-Recorder.dmg`, with no version, so `releases/latest/download/Meeting-Recorder.dmg` is a permanent link. Its window is 660 x 400 with a drawn background and an arrow from the app to Applications.
- `scripts/make-dmg.sh` has three modes: a dry run (ad hoc signature), `--sign` (your own certificate, writes the signed update list) and `--notarize` (Developer ID, ready for when an Apple account exists).
- A release refuses to build when the version has a suffix or differs between `project.yml`, `core/Cargo.toml` and `core/Cargo.lock`, when the license notices are stale or miss a library, when the app lacks `LICENSE`, when its entitlements are not exactly audio-input and camera, or when the hardened runtime flag or the expected signing authority is missing.
- `scripts/hardened-proof.sh` runs the features the hardened runtime could block in a build signed with the release entitlements: microphone, system audio, camera, Shortcut and script actions, the coding agent, model download and transcription.
- `docs/releasing.md` lists every step of a release.
- Records one or several microphones and the audio the Mac plays, as separate tracks, through a Core Audio process tap that leaves out the app itself. Each track is written to disk as it arrives, and a crash leaves a recording the next launch can save.
- Saves each meeting in `~/Documents/Meetings` with the `.meeting-recorder` manifest, as the original project does, with AAC audio.
- Transcribes on the Mac with whisper.cpp, Apple's speech engine or Parakeet v3, and labels the speakers with a speaker model.
- A main window with a library of every meeting folder, a player with a two-lane waveform, and transcript editing with undo.
- Chapters from Claude Code or Codex for meetings of three minutes or longer, with no tools turned on for the agent.
- Actions: Shortcuts and shell scripts that run after a meeting or from the start view.
- Optional `webcam.mp4` with the picture from a camera.
- Menu bar item, a compact panel, and App Intents for Shortcuts, Spotlight and Siri.
- Automatic updates from a signed update list, with rollback if the new version does not start within 60 seconds. Turn them off in Settings.
- A Support window with GitHub Sponsors and Ko-fi, and Pix on a Mac set to Brazil.
- English and Brazilian Portuguese.

### Notes

- The disk image is signed with the project's own certificate and is not notarized by Apple. See the README for the first-open steps.

[Unreleased]: https://github.com/jefkoslowski/MeetingRecorder/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/jefkoslowski/MeetingRecorder/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/jefkoslowski/MeetingRecorder/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/jefkoslowski/MeetingRecorder/releases/tag/v0.1.0
