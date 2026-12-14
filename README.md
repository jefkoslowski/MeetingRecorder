# Meeting Recorder for macOS

A native macOS port of [omarchy-meeting-recorder](https://github.com/jankeesvw/omarchy-meeting-recorder)
1.9.0 by Jankees van Woezik (MIT). The folder naming and the `.meeting-recorder` manifest are the
original's, byte for byte. Audio is saved as `.m4a` (AAC) instead of Ogg Opus, so the original,
which looks only for `audio.ogg` and `.tracks/*.ogg`, does not play these meetings.

This covers the recorder, the meeting window (library, player, transcript editing), chapters, actions and
App Intents. Transcription and webcam notes come in other parts.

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
- Chapters: for meetings of 3 minutes or longer, your coding agent (Claude Code or Codex, as in the original)
  divides the transcript. It runs headless with every tool turned off, because the transcript is untrusted text.
  They show in the inspector, as headings in the transcript, as markers on the waveform (the title on hover) and
  as a `## Chapters` list at the top of `transcript.md`. Without an agent, or under 3 minutes, the Make Chapters
  control does not appear. Choose the agent in Settings.
- Actions (Settings, Actions tab): each is a Shortcut from your library or a shell script. Scripts run in the meeting
  folder with the folder as `$1` and `MEETING_AUDIO`, `MEETING_DATE`, `MEETING_DIR`, `MEETING_DURATION`,
  `MEETING_LANGUAGE`, `MEETING_MANIFEST`, `MEETING_SPEAKERS`, `MEETING_STARTED_AT`, `MEETING_TITLE` and
  `MEETING_TRANSCRIPT` set; a Shortcut gets the folder as its input. The last line printed is shown, with an Open
  button for a link, and a transcript or manifest the action changed is read again. Copy Transcript, Show in Finder and Copy Path come
  first in the Actions menu. Run after each transcript runs an action once the transcript and chapters are done; Show on start
  view adds it to the start view, where it runs in your home folder with no meeting.
- App Intents for Shortcuts, Spotlight and Siri: Start, Pause or Resume, Stop, Transcribe File, Get Last Meeting
  Folder and Wait for Meeting (returns the folder, optionally as soon as the audio is saved).
- English and Brazilian Portuguese.

Requires macOS 26 or later. Microphone and system-audio permissions are asked for in the first-run
onboarding. macOS has no public way to check the system-audio permission; if the computer-audio track
stays digitally silent the app explains how to allow it in System Settings.

## Install

Requires macOS 26 or later on Apple silicon.

### From the disk image

The app is signed ad hoc, or with a self-made certificate when the disk image was made with one. It has no Apple
Developer ID and is not notarized, so macOS blocks it the first time. This is expected.

1. Open `Meeting-Recorder-<version>.dmg` and drag Meeting Recorder onto Applications.
2. Open Meeting Recorder from Applications. macOS says it cannot verify the app; choose Done.
3. Open System Settings > Privacy & Security, scroll to Security, and choose Open Anyway next to Meeting Recorder.
   Confirm with your password or Touch ID, then choose Open Anyway on the next prompt. You do this once per downloaded copy.

If you prefer the Terminal, remove the download flag instead and open the app normally:

```sh
xattr -dr com.apple.quarantine "/Applications/Meeting Recorder.app"
```

Each new version is a new signature for macOS, so allow microphone and system audio again after updating
unless the build was signed with the same certificate as before.

### Making the disk image

```sh
scripts/make-dmg.sh      # build/Meeting-Recorder-<version>.dmg, signed ad hoc
```

An ad hoc signature changes with every build, so macOS asks for microphone and system-audio access again after each
update. To keep those permissions, sign every release with the same self-made certificate:

```sh
scripts/release-keys.sh ~/MeetingRecorderRelease      # once: certificate, keychain and password in that folder
SIGN_KEYCHAIN=~/MeetingRecorderRelease/release.keychain-db scripts/make-dmg.sh
```

`release-keys.sh` makes a 10-year certificate named "Meeting Recorder Release" in a keychain of its own, kept off your
login keychain and its search list. Keep the folder outside the repository and back it up: a new certificate is a new
identity to macOS. `make-dmg.sh` puts that keychain on the search list only while `codesign` runs and then puts the list
back. `SIGN_IDENTITY="Name or SHA-1" scripts/make-dmg.sh` signs with a certificate already in your own keychains instead.

The script builds Release with the hardened runtime and no debugger entitlement, signs the app and the disk image
(no timestamp server, no notarization), checks the signature and packs the app with an Applications link. It stops if the
named certificate is missing or expired. It reads no keychain unless you give `SIGN_KEYCHAIN` or `SIGN_IDENTITY`.

### Updates

A release build looks for a newer version once a day and when you choose Check for Updates…. The switch is in Settings, Updates,
and is on by default. The build holds an update address and the public half of an Ed25519 key; a build from source holds
neither and never checks. The update list (`feed.json`, with `feed.json.sig` beside it) names one stable version, its DMG
address and the DMG's SHA-256. The app checks the signature first, then the DMG's hash, then that the app inside is Meeting
Recorder at the promised, newer version with an intact code signature. It never installs during a recording or a
transcription, and puts the old version back if the new one does not confirm that it started within 60 seconds.

```sh
swift scripts/update-tool.swift keygen ~/MeetingRecorderRelease/update-signing.key   # once; prints the public key
SIGN_KEYCHAIN=~/MeetingRecorderRelease/release.keychain-db scripts/make-dmg.sh   # embeds the update address and key when update-signing.key sits beside the keychain (or pass UPDATE_SIGNING_KEY)
scripts/make-feed.sh build/Meeting-Recorder-0.1.0.dmg 0.1.0 <dmg-download-url> ~/MeetingRecorderRelease/update-signing.key build/feed "Release notes."
scripts/update-restart-proof.sh                      # installs an update into a scratch copy, then proves the rollback
```

Back up `update-signing.key` with the rest of the signing folder: copies already installed trust only that key, so a lost
key means every installed copy has to be updated by hand once.

### From source

```sh
xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release -derivedDataPath build/rel build
ditto "build/rel/Build/Products/Release/Meeting Recorder.app" "/Applications/Meeting Recorder.app"
```

A build you made yourself carries no download flag, so it opens without the steps above. It is signed ad hoc,
so copying a new build over the old one makes macOS forget the permissions below; allow them again.

## Permissions

The app asks in its first-run screen, with the reason, before macOS shows its own prompt.

| Permission | Why | Where to change it |
| --- | --- | --- |
| Microphone | Your side of the meeting | System Settings > Privacy & Security > Microphone |
| System audio recording | The other people in a call, as its own track | System Settings > Privacy & Security > Screen & System Audio Recording |
| Camera | Optional `webcam.mp4`, picture only | System Settings > Privacy & Security > Camera |
| Documents folder | Meetings are saved in `~/Documents/Meetings` | System Settings > Privacy & Security > Files and Folders |

The app is not sandboxed. Its only entitlements are microphone and camera access; system-audio access comes from
the usage description alone. Nothing is sent over the network by the recorder.

## Usage

1. Press Command-R (Recording > Start Recording), or use the menu bar item or the compact panel (Control-Command-J).
2. Pause with Control-Command-P, stop with Command-period. Discard asks first.
3. The meeting appears in the sidebar. Select it to play, read and edit the transcript, and use the inspector
   (Option-Command-I) for the name, speakers and chapters.
4. Settings (Command-comma) holds microphones, the coding agent for chapters, and actions.

Keyboard: in the transcript, Tab to a line, then Return plays from it, E edits, N gives it to the next speaker and
Delete removes it. In the waveform, Left and Right Arrow move 5 seconds and Space plays or pauses.

## Accessibility

VoiceOver reads the waveform's position, each input's level while recording, every transcript line with
actions for play, edit, give and delete, and the player controls. Everything is reachable from the keyboard.
Reduce Motion, Reduce Transparency and Increase Contrast are followed: highlights, waveform strokes and
the live waves get stronger when Increase Contrast is on, and the glass controls turn opaque with Reduce Transparency.

## Build

The logic is a Rust core (`core/`, a static library) linked into a native Swift app, as in
[Qwerky](https://github.com/jefkoslowski/Qwerky). Requires Rust (rustup), XcodeGen and Xcode 26 or later.

```sh
brew install xcodegen
scripts/test.sh        # cargo tests, encoder tests, full app build
```

The build is signed ad hoc, so macOS forgets granted permissions after each rebuild.

## Credits and license

GNU General Public License, version 3 or any later version. See [LICENSE](LICENSE). The original project is MIT licensed; its notice is in [App/Resources/OriginalLicense.txt](App/Resources/OriginalLicense.txt), and the libraries' notices are in [App/Resources/ThirdPartyNotices.txt](App/Resources/ThirdPartyNotices.txt).
The reverse-engineering skill under `.claude/skills` is [morluto/rea](https://github.com/morluto/rea) (MIT).
