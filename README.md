<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.svg">
  <img src="docs/brand/logo-light.svg" alt="Meeting Recorder" width="360">
</picture>

### Record meetings. Keep them on your Mac.

[![Latest release](https://img.shields.io/github/v/release/jefkoslowski/MeetingRecorder)](https://github.com/jefkoslowski/MeetingRecorder/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/jefkoslowski/MeetingRecorder/total)](https://github.com/jefkoslowski/MeetingRecorder/releases)
[![License: GPL-3.0](https://img.shields.io/github/license/jefkoslowski/MeetingRecorder)](LICENSE)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black)](#install)

Compared with meeting bots and cloud notetakers: free, no account, no bot joins the call, recordings and transcripts stay on the Mac.

[Website](https://jefkoslowski.github.io/MeetingRecorder/) · [Download](https://github.com/jefkoslowski/MeetingRecorder/releases/latest) · [Build from source](#build-from-source)

<img src="docs/brand/demo.gif" alt="Meeting Recorder started from the menu bar, a transcript with speakers and chapters, and a click on a line that plays from it" width="800">

</div>

## What it does

Meeting Recorder records your microphone and the audio your Mac plays, in the same meeting, and keeps everything in a folder on your Mac.

- **Both sides of the call.** Your microphones and the other people's audio are recorded as separate tracks, through a Core Audio process tap that leaves out the app itself.
- **Transcripts on your Mac.** Whisper, Apple's speech engine or Parakeet turns the audio into words, with speakers and times. You edit the transcript in place.
- **Chapters made on your Mac.** For meetings of three minutes or longer, a small language model that runs only on your Mac divides the transcript into chapters. Nothing is sent anywhere, and a switch in Settings turns the automatic step off.
- **A library that reads your folder.** Meetings live in `~/Documents/Meetings`; the app shows them in a sidebar and Finder changes appear at once.
- **Menu bar, shortcuts and Siri.** Start, pause and stop from the menu bar, a compact panel or App Intents.

Details are in [How Meeting Recorder works](docs/how-it-works.md).

## Install

Meeting Recorder needs macOS 26 or later, on Apple silicon or an Intel Mac. It is free and open source. The download is one universal disk image, signed by the developer and not notarized by Apple. It is never distributed through the App Store.

1. Download the disk image from the [latest release](https://github.com/jefkoslowski/MeetingRecorder/releases/latest) and drag Meeting Recorder to Applications.
2. Open Meeting Recorder. macOS says it could not verify the app. Click Done.
3. Open System Settings > Privacy & Security, scroll to Security and click Open Anyway. Enter your Mac password or use Touch ID if macOS asks.
4. On the next warning, click Open Anyway again. Then follow the short first-run setup.

If you use Homebrew, install from the tap and follow the first-open steps it prints:

```sh
brew install --cask jefkoslowski/tap/meeting-recorder
```

If you prefer the Terminal, clear the download flag and then open Meeting Recorder from Applications:

```sh
xattr -dr com.apple.quarantine "/Applications/Meeting Recorder.app"
```

### Build from source

To build it yourself you need Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen), CMake and a Rust toolchain from [rustup](https://rustup.rs):

```sh
brew install xcodegen cmake
xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release -derivedDataPath build/rel build
ditto "build/rel/Build/Products/Release/Meeting Recorder.app" "/Applications/Meeting Recorder.app"
```

A build you made yourself carries no download flag, so it opens without the steps above. It has no update address and never checks for updates. [CONTRIBUTING.md](CONTRIBUTING.md) has the test script and the rest of the build.

## Privacy

The recorder sends nothing. Recording, saving, the library and transcription all run on your Mac, and the app holds no account. Meeting Recorder uses the network for these things only:

- **Speech and speaker models.** A speech model comes from Hugging Face when you start its download in Settings or in the recording window's banner, and also when a transcription needs a model that is not on your Mac yet. The speaker model is fetched from Hugging Face the same way, when speakers are needed and it is missing.
- **Apple's speech assets.** The Apple engine downloads a language's speech assets from Apple when a transcription needs them and they are not installed.
- **Update checks.** A release build checks shortly after it starts and then every 24 hours while it is open, and when you choose Check for Updates, for a newer version on GitHub Releases. A newer version's disk image is downloaded from GitHub Releases. You can turn the check off in Settings > Updates.
- **The chapters model.** Chapters are made by a model that runs only on your Mac: the transcript is never sent anywhere, and making chapters uses no network. The model file (1.28 GB, Qwen3.5-2B from Hugging Face) is downloaded when you ask for it in Settings > Chapters.
- **Support links.** Sponsors and Ko-fi open in your browser. Pix is drawn on your Mac and its code is copied to the clipboard; nothing is sent for it. The app sends nothing for any of them.

## Learn more

- [How Meeting Recorder works](docs/how-it-works.md): every behaviour in detail
- [Architecture](ARCHITECTURE.md): how the Rust core and the Swift app fit together
- [Changelog](CHANGELOG.md): changes from the first public version, 0.1.0
- [Brand guide](docs/brand/README.md): logo files, colours and type

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first and follow the [Code of Conduct](CODE_OF_CONDUCT.md). Use the bug and feature forms. Questions go to [Discussions](https://github.com/jefkoslowski/MeetingRecorder/discussions), not to issues. Report a vulnerability through the process in [SECURITY.md](SECURITY.md). Run `scripts/test.sh` before you send a change.

## Sponsorship

Meeting Recorder is free, open source and independent. If it saves you time every week, consider sponsoring its development on [GitHub Sponsors](https://github.com/sponsors/jefkoslowski), or give once on [Ko-fi](https://ko-fi.com/jefkoslowski). In the app, Support Meeting Recorder lists both, and on a Mac set to Brazil, Pix.

## License

Copyright © 2026 Jeferson Koslowski.

Meeting Recorder is free software under the [GNU General Public License](LICENSE), version 3 or any later version. You may use, share and change it; if you distribute a changed version, you must share its source under the same license. It comes with no warranty.

It is a native port of [omarchy-meeting-recorder](https://github.com/jankeesvw/omarchy-meeting-recorder) 1.9.0, which is MIT licensed. Its notice is in [App/Resources/OriginalLicense.txt](App/Resources/OriginalLicense.txt). The libraries built into the app keep their own licenses, listed in [App/Resources/ThirdPartyNotices.txt](App/Resources/ThirdPartyNotices.txt).

## Credits

Meeting Recorder is a native macOS port of omarchy-meeting-recorder 1.9.0 by Jankees van Woezik (MIT). The folder naming and the `.meeting-recorder` manifest are the original's, byte for byte.

Built with [FluidAudio](https://github.com/FluidInference/FluidAudio) for Parakeet and speaker diarization, [whisper.cpp](https://github.com/ggml-org/whisper.cpp) for the Whisper engine, [llama.cpp](https://github.com/ggml-org/llama.cpp) for the chapters model, and [Opus](https://opus-codec.org) for the Ogg Opus reader. Space Grotesk and Manrope (SIL Open Font License) are used in the brand. The reverse-engineering skill under `.claude/skills` is [morluto/rea](https://github.com/morluto/rea) (MIT).
