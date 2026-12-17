# Architecture

Meeting Recorder has the same shape as [Qwerky](https://github.com/jefkoslowski/Qwerky): a Rust core, with a native Swift and SwiftUI shell. All app logic lives in the Rust core. Swift holds only what needs Apple frameworks: capture, playback, system services and the interface. Transcription, the library, chapters and notes keep their logic in the Rust core too.

## The core: `core/`

The crate `meeting-core` builds a static library, `libmeeting_core.a`. It has no network code. It holds:

- file layouts, the `.meeting-recorder` manifest (written by serde_json, keys sorted, byte-identical to the original's), naming, meters and wave history, the gain-share mixer, speech leveling, the timeline and silence fill
- the raw track writer and reader, the capture-side `RecTrack`, and the crash-recovery session store
- the export plan, microphone choice and language list
- `support`: the static Pix BR Code with its CRC16, where Pix is offered, and the one 14-day reminder
- `transcript`: transcript.md parse, edit, find and trim; `transcript`, `diarize`, `result`, `languages` and `stt_models` build the lines, speakers, markdown and manifest from the engines' words and times
- `library`: folder scan, rename, speakers, trim and import staging; `waveform`: peaks
- `webcam`: camera choice, and the `webcam.mp4` plan (parts joined, or padded with black)
- `notes`: paragraphs, the lit one, next and previous
- `chapters`: splits a transcript into parts, asks a model for one title per part through a callback, and cleans, merges and caps them; the pinned chapters model; `actions`: the Shortcut and script runner, and the action list
- `update`: the signed update list, version order, SHA-256 and bundle checks, the install gate, the signing line, and the helper script that swaps the app and rolls back
- Release scripts: `scripts/make-dmg.sh` builds the universal app and `build/Meeting-Recorder.dmg` (no version in the name) in three modes: dry (ad hoc), `--sign` (own certificate, writes `feed.json` and `feed.json.sig`) and `--notarize` (the release: Developer ID from a secret store in a throwaway keychain, the app and the image notarized and stapled, the same feed files). `scripts/release-checks.sh` holds its refusals (version, lipo, resources, runtime flag, Authority), `scripts/check-entitlements.sh` requires exactly audio-input and camera, and `scripts/check-notarized.sh` requires a stapled, notarized Developer ID signature that Gatekeeper accepts. `scripts/hardened-proof.sh` runs the features the hardened runtime could block. [docs/releasing.md](docs/releasing.md) is the whole release.

Tests are `cargo test` next to the code.

### The C interface

`core/src/ffi.rs` is the C interface (`mc_*`). Every function except `mc_free`, `mc_take_panic`, `mc_wave_free`, `mc_track_free` and `mc_tx_free` runs inside a guard, so a Rust panic never unwinds into Swift. Each signature sits on one line and is mirrored in `Packages/CCore/include/meeting_core.h`; a test fails when the two declare different function names. Strings are JSON in and out and are freed with `mc_free`. `Packages/CCore` is the C header as a Swift module, and `App/Core/Core.swift` is the only Swift file that calls it.

## The Swift app: `App/`

- `App/` holds the SwiftUI app and AppKit where needed: AVAudioEngine capture, the Core Audio process tap, MenuBarExtra, the compact panel, App Intents and the views. Logic that parses, mixes, ranks, names, schedules or decides belongs in `core/`.
- `App/Library` (the library model, the folder watcher, Spotlight, the trimmer and `LlamaTitler`, which runs the chapters model in a short-lived worker) and `App/Player` (AVAudioEngine playback and waveform loading) hold the meeting window's Apple-framework parts.
- `App/Support` is the Support window: GitHub Sponsors, Ko-fi, and Pix on a Brazil-region Mac, with the QR drawn by CoreImage, and the 14-day notice. Links open in the browser; nothing is sent.
- `App/Update` holds the update side: the download, mounting, the helper launch and the dialog.
- `App/Transcription` holds the speech engines: whisper.cpp through `CWhisper`, Apple's SpeechAnalyzer, and Parakeet v3 through FluidAudio. It also holds the speaker model (FluidAudio), the model downloads, audio decoding (AVFoundation, and Ogg Opus through `COpus`) and `TranscriptionService`. Engines only turn audio into words with times; the core builds everything else.
- `App/Resources/Localizable.xcstrings` holds the English and Brazilian Portuguese strings.

### Audio encoding

`Packages/AudioEncoder` encodes AAC and FLAC and the webcam video (the part writer, the join, the black fill and the cut) through AVFoundation, because Rust has no good AAC encoder. The core plans an export, as levelled Int16 stems and a list of jobs; Swift encodes the jobs.

## Audio format

Audio is mono Int16 at 48 kHz on disk. Tracks are appended as they arrive and kept in step by `Timeline` in the core. System audio is a Core Audio process tap (`CATapDescription`, excluding the app's own process), not ScreenCaptureKit.

## Build

- `project.yml` is the XcodeGen project. `MeetingRecorder.xcodeproj` is generated and not committed.
- A pre-build script builds the Rust core into one object with `rust_eh_personality` made local, and the app links it with `-no_compact_unwind`. FluidAudio ships a Rust library of its own, and without these two steps the link fails.
- `Demo` is a build configuration (flag `DEMO_MODE`) that compiles `App/Demo`. `scripts/test.sh` fails when a Release app carries any of that code.
- `bench/` holds the transcription regression test, driven through the app's own command line (`transcribe`, `transcribe-file`, `diarize`). Thresholds per engine are in `bench/thresholds-<engine>.json`.

## Licenses

`LICENSE` is the verbatim GNU General Public License, version 3. `App/Resources/OriginalLicense.txt` is the original project's MIT notice. `App/Resources/ThirdPartyNotices.txt` is generated by `scripts/gen-notices.sh` from `core/Cargo.lock` and `core/notices/`.
