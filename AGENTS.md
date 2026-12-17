# Meeting Recorder (macOS)

Native port of omarchy-meeting-recorder 1.9.0 (MIT). Rust core, Swift 6 and SwiftUI with AppKit where needed,
Liquid Glass, deployment target macOS 26. XcodeGen generates the project; `MeetingRecorder.xcodeproj` is not committed.

## Architecture (same as Qwerky): a Rust core in a native Swift/SwiftUI shell

All app logic lives in the Rust core; Swift holds only what needs Apple frameworks. Transcription, the library, chapters and notes keep their logic in the Rust core too, and add Swift only for capture, playback, system services and UI.

- `core/` (crate `meeting-core`, static library `libmeeting_core.a`, no network code): file layouts, the `.meeting-recorder` manifest (written by serde_json, keys sorted, byte-identical to the original's), naming, meters and wave history, gain-share mixer, speech leveling, timeline and silence fill, raw track writer/reader, the capture-side `RecTrack`, the crash-recovery session store, the export plan, microphone choice, language list. Tests are `cargo test` next to the code.
- Also in `core/`: `support` (the static Pix BR Code with its CRC16, where Pix is offered, and the one 14-day reminder: its record file and the decision), `transcript` (transcript.md parse, edit, find, trim), `library` (folder scan, rename, speakers, trim and import staging), `waveform` (peaks), `webcam` (camera choice, the webcam.mp4 plan: parts joined up or padded with black), `notes` (paragraphs, the lit one, next and previous), `chapters` (parts, one title per part through a callback, cleaning, merging, the cap, and the pinned chapters model) and `actions` (Shortcut and script runner, action list).
- Release scripts: `scripts/make-dmg.sh` builds the universal app and `build/Meeting-Recorder.dmg` (no version in the name) in three modes: dry (ad hoc), `--sign` (own certificate, writes `feed.json` and `feed.json.sig`) and `--notarize` (the release: Developer ID `.p12` and notary API key from a secret store, a throwaway keychain, the app and DMG notarized and stapled; `scripts/import-identity.swift` imports the `.p12`). `scripts/release-checks.sh` holds its refusals (version, lipo, resources, runtime flag, Authority), `scripts/check-entitlements.sh` requires exactly audio-input and camera, and `scripts/check-notarized.sh` requires a stapled, notarized Developer ID signature; `scripts/test.sh` runs `check-entitlements-test.sh` and `release-checks-test.sh`. `scripts/hardened-proof.sh` runs the features the hardened runtime could block in a build with the `HARDENED_PROOF` hooks (`App/Update/HardenedProof.swift`). `docs/releasing.md` is the whole release.
- Also in `core/`: `update` (the signed update list, version order, SHA-256 and bundle checks, the install gate, the signing line, and the helper script that swaps the app and rolls back). `App/Update` holds the Swift side: download, mounting, the helper launch, the dialog. A build without the `MeetingRecorderUpdateFeed` and `MeetingRecorderUpdatePublicKey` Info.plist keys never checks. `scripts/update-restart-proof.sh` proves an install and a rollback on scratch copies; `scripts/update-tool.swift` makes and uses the signing key.
- `core/src/ffi.rs`: the C interface (`mc_*`). Every function except `mc_free`, `mc_take_panic`, `mc_wave_free`, `mc_track_free` and `mc_tx_free` runs inside `guard`, so a Rust panic never unwinds into Swift. Keep each signature on one line and mirror it in `Packages/CCore/include/meeting_core.h`; a test fails when the two declare different function names (it does not compare types, so check those by hand). Strings are JSON in and out and are freed with `mc_free`.
- `Packages/CCore`: the C header as a Swift module. `App/Core/Core.swift` is the only Swift file that calls it.
- `Packages/AudioEncoder`: AAC and FLAC encoding, and the webcam video (part writer, join, black fill, cut), through AVFoundation, because Rust has no good AAC encoder. The core plans an export (levelled Int16 stems and a list of jobs); Swift encodes the jobs.
- `App/Support`: the Support window (GitHub Sponsors, Ko-fi, and Pix on a Brazil-region Mac with the QR drawn by CoreImage in whole-pixel modules) and the 14-day notice. Links go to the browser and nothing is sent. The `supportRegion` default overrides the Mac's region for checking the Brazil variant.
- `App/Library` (library model, folder watcher, Spotlight, trimmer, and `LlamaTitler`, which runs the chapters model through llama.cpp in a worker: chapters never leave the Mac, so nothing outside the Mac may be called for them) and `App/Player` (AVAudioEngine playback, waveform loading) hold the meeting window's Apple-framework parts.
- `App/`: SwiftUI app and AppKit where needed: AVAudioEngine capture, the Core Audio process tap, MenuBarExtra, the compact panel, App Intents, views. No logic that does not need Apple frameworks: if it parses, mixes, ranks, names, schedules or decides, it belongs in `core/`.
- `App/Resources/Localizable.xcstrings`: English and pt-BR. Every user-visible string goes in both.
- `App/Transcription/`: the speech engines (whisper.cpp through `CWhisper`, Apple's SpeechAnalyzer, Parakeet v3 through FluidAudio), the speaker model (FluidAudio), model downloads, audio decoding (AVFoundation, and Ogg Opus through `COpus`), and `TranscriptionService`. Engines only turn audio into words with times; the core (`transcript.rs`, `diarize.rs`, `result.rs`, `languages.rs`, `stt_models.rs`) builds the lines, speakers, markdown and manifest.
- `bench/`: the original's transcription regression test (`bench/run.py --engine whisper|apple|parakeet --check`), driven through the app's own command line (`transcribe`, `transcribe-file`, `diarize`). Thresholds per engine are in `bench/thresholds-<engine>.json`; see `bench/README.md`.
- License: GPL-3.0-or-later. `LICENSE` is the verbatim gnu.org text (the gate checks its SHA-256), and `App/Resources/OriginalLicense.txt` is the original's MIT notice. `App/Resources/ThirdPartyNotices.txt` is generated by `scripts/gen-notices.sh` (Rust bin `core/src/bin/gen_notices.rs`) from Cargo.lock plus `core/notices/` (the standard library, code outside Cargo, model attribution); a new library or model goes in `core/notices/`. The gate runs it with `--check` (stale file) and `--covers <app binary>` (a crate the file lacks). The app bundle carries all three files and About > Licenses… shows them.
- `App/Demo/` (compiled only by the `Demo` configuration, flag `DEMO_MODE`) and `scripts/demo/`: the launch demo, the real app over a scratch folder (`MEETING_DEMO_DIR`) with the bench's `call` fixture as its two inputs; see `docs/brand/README.md`. All paths go through `App/Core/AppPaths.swift`. `scripts/test.sh` builds Demo and Release and runs `scripts/check-demo-symbols.sh`, which fails when a Release app carries demo code. Never let a Release build reference anything in `App/Demo`.
- `.claude/skills/reverse-engineer-anything`: the REA skill (morluto/rea, MIT). Use it for shipped binaries, not for this source.

Adding to the core: write the function and its test in `core/src`, expose it in `ffi.rs` and the header, wrap it in `Core.swift`.

## Gate (run before every commit)

```sh
scripts/test.sh
```

It needs `cmake` on PATH (whisper.cpp, llama.cpp and libopus are built from pinned sources into `build/` on the first build, by `scripts/build-whisper.sh` and `scripts/build-opus.sh`). It runs `cargo test --release` (warnings are errors), `swift test` for the encoder, `xcodegen generate` and a full `xcodebuild`, which builds the Rust library through a pre-build script. All must pass with no new warnings. `MeetingRecorder.xcodeproj` and `core/target` are not committed.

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
- The app is not sandboxed (hardened runtime, `audio-input` and `camera` entitlements). Ad hoc signing loses permissions on every rebuild; do not touch the keychain or real signing identities without the maintainer's consent.
- The manifest is version 1 of the original's `meeting.rs`; do not change its fields.

## Notes on the transcription build

- whisper.cpp and llama.cpp share ONE ggml (llama.cpp's, `scripts/build-whisper.sh`): whisper.cpp's two source files (the library and its ANE encoder) are compiled against llama.cpp's headers. Two ggml copies would define the same symbols and Objective-C classes. A bump of either tag needs the bench (`bench/run.py --engine whisper --check`) and a chapters run.

- The Rust library is merged into one object with `rust_eh_personality` made local (project.yml, "Build Rust core"), and linked with `-no_compact_unwind`: FluidAudio ships a Rust library of its own, and both carry std. Without it the link fails with a duplicate symbol, then with too many personality routines.
- ggml's Metal device aborts at process exit while a whisper context is alive: `WhisperEngine.releaseAll()` runs at quit and at the end of a command-line run. The chapters model runs in a short-lived `chapters-worker` process (`TranscriptionWorker.makeChapters`), one at a time, which calls `LlamaTitler.releaseAll()` before it exits.
- Apple's `SpeechTranscriber` serves one analyzer once, and the system allows five locales at a time: a pass gets a new transcriber and releases the locales it reserved.
