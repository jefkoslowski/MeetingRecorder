# Meeting Recorder (macOS)

Native port of omarchy-meeting-recorder 1.9.0 (MIT). Rust core, Swift 6 and SwiftUI with AppKit where needed,
Liquid Glass, deployment target macOS 26. XcodeGen generates the project; `MeetingRecorder.xcodeproj` is not committed.

## Architecture (same as Qwerky): a Rust core in a native Swift/SwiftUI shell

All app logic lives in the Rust core; Swift holds only what needs Apple frameworks. Later parts (transcription, library, chapters, notes) put their logic in the Rust core too, and add Swift only for capture, playback, system services and UI.

- `core/` (crate `meeting-core`, static library `libmeeting_core.a`, no network code): file layouts, the `.meeting-recorder` manifest (written by serde_json, keys sorted, byte-identical to the original's), naming, meters and wave history, gain-share mixer, speech leveling, timeline and silence fill, raw track writer/reader, the capture-side `RecTrack`, the crash-recovery session store, the export plan, microphone choice, language list. Tests are `cargo test` next to the code.
- Also in `core/`: `transcript` (transcript.md parse, edit, find, trim), `library` (folder scan, rename, speakers, trim and import staging), `waveform` (peaks), `webcam` (camera choice, the webcam.mp4 plan: parts joined up or padded with black), `notes` (paragraphs, the lit one, next and previous), `agent` (runs Claude Code or Codex with every tool off), `chapters` and `actions` (Shortcut and script runner, action list).
- `core/src/ffi.rs`: the C interface (`mc_*`). Every function except `mc_free`, `mc_take_panic`, `mc_wave_free` and `mc_track_free` runs inside `guard`, so a Rust panic never unwinds into Swift. Keep each signature on one line and mirror it in `Packages/CCore/include/meeting_core.h`; a test fails when the two declare different function names (it does not compare types, so check those by hand). Strings are JSON in and out and are freed with `mc_free`.
- `Packages/CCore`: the C header as a Swift module. `App/Core/Core.swift` is the only Swift file that calls it.
- `Packages/AudioEncoder`: AAC and FLAC encoding, and the webcam video (part writer, join, black fill, cut), through AVFoundation, because Rust has no good AAC encoder. The core plans an export (levelled Int16 stems and a list of jobs); Swift encodes the jobs.
- `App/Library` (library model, folder watcher, Spotlight, trimmer) and `App/Player` (AVAudioEngine playback, waveform loading) hold the meeting window's Apple-framework parts.
- `App/`: SwiftUI app and AppKit where needed: AVAudioEngine capture, the Core Audio process tap, MenuBarExtra, the compact panel, App Intents, views. No logic that does not need Apple frameworks: if it parses, mixes, ranks, names, schedules or decides, it belongs in `core/`.
- `App/Resources/Localizable.xcstrings`: English and pt-BR. Every user-visible string goes in both.
- `App/Transcription/`: the speech engines (whisper.cpp through `CWhisper`, Apple's SpeechAnalyzer, Parakeet v3 through FluidAudio), the speaker model (FluidAudio), model downloads, audio decoding (AVFoundation, and Ogg Opus through `COpus`), and `TranscriptionService`. Engines only turn audio into words with times; the core (`transcript.rs`, `diarize.rs`, `result.rs`, `languages.rs`, `stt_models.rs`) builds the lines, speakers, markdown and manifest.
- `bench/`: the original's transcription regression test (`bench/run.py --engine whisper|apple|parakeet --check`), driven through the app's own command line (`transcribe`, `transcribe-file`, `diarize`). Thresholds per engine are in `bench/thresholds-<engine>.json`; see `bench/README.md`.
- `.claude/skills/reverse-engineer-anything`: the REA skill (morluto/rea, MIT). Use it for shipped binaries, not for this source.

Adding to the core: write the function and its test in `core/src`, expose it in `ffi.rs` and the header, wrap it in `Core.swift`.

## Gate (run before every commit)

```sh
scripts/test.sh
```

It needs `cmake` on PATH (whisper.cpp and libopus are built from pinned sources into `build/` on the first build, by `scripts/build-whisper.sh` and `scripts/build-opus.sh`). It runs `cargo test --release` (warnings are errors), `swift test` for the encoder, `xcodegen generate` and a full `xcodebuild`, which builds the Rust library through a pre-build script. All must pass with no new warnings. `MeetingRecorder.xcodeproj` and `core/target` are not committed.

## Apple HIG rules

- Use system controls, SF Symbols and semantic colors; no custom chrome. Liquid Glass (`glassEffect`, `.glass` button styles) only on controls that float above content, grouped in a `GlassEffectContainer`.
- One prominent action per view (Start, Stop). Destructive actions use `role: .destructive` and a confirmation alert.
- Standard menus and shortcuts: Cmd-M stays Minimize; app commands live in the Recording menu.
- Every control has a label for VoiceOver; waves are decorative and hidden. Support Dynamic Type sizes the platform offers, Reduce Motion and light/dark appearance.
- Sentence-case text, no exclamation points. Permission prompts explain why before the system asks.
- Never block the main thread with audio or file work.

## Rules for the recorder

- Audio is mono Int16 at 48 kHz on disk; tracks are appended as they arrive and kept in step by `Timeline` (core).
- System audio is a Core Audio process tap (`CATapDescription` excluding our own process), not ScreenCaptureKit.
- The app is not sandboxed (hardened runtime, `audio-input` entitlement). Ad hoc signing loses permissions on every rebuild; do not touch the keychain or real signing identities without the captain's consent.
- The manifest is version 1 of the original's `meeting.rs`; do not change its fields.

## Notes on the transcription build

- The Rust library is merged into one object with `rust_eh_personality` made local (project.yml, "Build Rust core"), and linked with `-no_compact_unwind`: FluidAudio ships a Rust library of its own, and both carry std. Without it the link fails with a duplicate symbol, then with too many personality routines.
- ggml's Metal device aborts at process exit while a whisper context is alive: `WhisperEngine.releaseAll()` runs at quit and at the end of a command-line run.
- Apple's `SpeechTranscriber` serves one analyzer once, and the system allows five locales at a time: a pass gets a new transcriber and releases the locales it reserved.
