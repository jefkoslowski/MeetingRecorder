# Meeting Recorder (macOS)

Native port of omarchy-meeting-recorder 1.9.0 (MIT). Swift 6, SwiftUI with AppKit where needed,
Liquid Glass, deployment target macOS 26. XcodeGen generates the project; `MeetingRecorder.xcodeproj` is not committed.

## Layout

- `Packages/MeetingKit`: all logic that needs no UI (manifest, naming, meters, gain sharing, speech leveling, timeline, sessions, export). Tests use swift-testing.
- `App/`: SwiftUI app, audio capture (`App/Audio`), views, App Intents.
- `App/Resources/Localizable.xcstrings`: English and pt-BR. Every user-visible string goes in both.
- `.claude/skills/reverse-engineer-anything`: the REA skill (morluto/rea, MIT). Use it for shipped binaries, not for this source.

## Gate (run before every commit)

```sh
swift test --package-path Packages/MeetingKit
xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Debug -derivedDataPath build/dd build
```

Both must pass with no new warnings.

## Apple HIG rules

- Use system controls, SF Symbols and semantic colors; no custom chrome. Liquid Glass (`glassEffect`, `.glass` button styles) only on controls that float above content, grouped in a `GlassEffectContainer`.
- One prominent action per view (Start, Stop). Destructive actions use `role: .destructive` and a confirmation alert.
- Standard menus and shortcuts: Cmd-M stays Minimize; app commands live in the Recording menu.
- Every control has a label for VoiceOver; waves are decorative and hidden. Support Dynamic Type sizes the platform offers, Reduce Motion and light/dark appearance.
- Sentence-case text, no exclamation points. Permission prompts explain why before the system asks.
- Never block the main thread with audio or file work.

## Rules for the recorder

- Audio is mono Int16 at 48 kHz on disk (`PCM`); tracks are appended as they arrive and kept in step by `Timeline`.
- System audio is a Core Audio process tap (`CATapDescription` excluding our own process), not ScreenCaptureKit.
- The app is not sandboxed (hardened runtime, `audio-input` entitlement). Ad hoc signing loses permissions on every rebuild; do not touch the keychain or real signing identities without the captain's consent.
- The manifest is version 1 of the original's `meeting.rs`; do not change its fields.
