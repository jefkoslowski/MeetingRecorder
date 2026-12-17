# Contributing to Meeting Recorder

Thank you for helping make Meeting Recorder better. Meeting Recorder is a native macOS app for recording meetings and keeping them on the Mac. It is free and open source under the [GNU General Public License](LICENSE), version 3 or later. Everyone taking part in the project follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## Where to start

- **Found a bug?** Open an issue with the bug form. Give the Meeting Recorder version (the Meeting Recorder menu, About), your macOS version and the steps that show the problem.
- **Have an idea?** Open an issue with the feature form and describe the job you are trying to do.
- **Have a question?** Ask in [Discussions](https://github.com/jefkoslowski/MeetingRecorder/discussions), not in issues.
- **Found a security problem?** Do not open a public issue, discussion or pull request. Report it through the process in [SECURITY.md](SECURITY.md).

Before you start a large change, open an issue or a discussion first, so the work is not wasted if it does not fit the project's direction.

## Build and test

Meeting Recorder needs macOS 26 or later. Building it needs Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen), CMake, and a Rust toolchain from [rustup](https://rustup.rs):

```sh
brew install xcodegen cmake
scripts/test.sh      # Rust tests, encoder tests, notices and the app builds
```

The first build compiles whisper.cpp, llama.cpp and libopus from pinned sources into `build/`, which takes a while. Run `scripts/test.sh` before you send a change.

## Generated files

Some files are generated. Do not edit them by hand:

- `MeetingRecorder.xcodeproj` comes from `xcodegen generate` and is not committed.
- `App/Resources/ThirdPartyNotices.txt` comes from `scripts/gen-notices.sh`. `scripts/test.sh` fails when it is stale.

`Packages/CCore/include/meeting_core.h` is not generated: it is written by hand. When you add or rename a function in `core/src/ffi.rs`, change the header to match. A test checks the function names only, so check the types yourself.

## Design

The interface follows Apple's Human Interface Guidelines, so new screens should look and behave like native macOS. [ARCHITECTURE.md](ARCHITECTURE.md) explains how the Rust core and the Swift app fit together, and [docs/how-it-works.md](docs/how-it-works.md) describes each behaviour.

## Pull requests

- Keep a pull request to one change. Describe what it does for people using Meeting Recorder and how you checked it.
- Update the documentation and the [CHANGELOG](CHANGELOG.md) when your change alters behaviour a user can see.
- Write commit messages and pull request titles as `type(scope): summary`, using `feat`, `fix`, `docs`, `test`, `chore`, `refactor` or `perf`. For example: `fix(library): keep the selected meeting after a rename`.
- Add or update tests for the behaviour you change.

## Recording and privacy

A change must not make the recorder send anything over the network, and must not change where recordings and transcripts are kept. If a change adds a network use, name it in the Privacy section of the [README](README.md) and in [docs/how-it-works.md](docs/how-it-works.md).

## Licensing of contributions

Meeting Recorder is licensed under the GNU General Public License, version 3 or later. By submitting a change, you agree to license your contribution under the same license. Keep third-party code out of a change unless its license allows it, and say where it came from.

## Signing and releases

A disk image built without a certificate is signed ad hoc, and macOS then forgets the granted permissions after each update. Releases are signed with an Apple Developer ID and notarized by Apple, so a downloaded copy opens without a warning, and the update list is signed with an update key of the project's own, kept outside the repository:

```sh
swift scripts/update-tool.swift keygen ~/MeetingRecorderRelease/update-signing.key   # once; prints the public key
RELEASE_NOTES="..." UPDATE_SIGNING_KEY=~/MeetingRecorderRelease/update-signing.key scripts/make-dmg.sh --notarize
```

`scripts/make-dmg.sh --notarize` takes the Developer ID certificate and an App Store Connect API key from a secret store, through environment variables. It builds the universal app, signs it, has Apple notarize the app and then the disk image, staples both tickets, checks them with `scripts/check-notarized.sh`, and writes `build/Meeting-Recorder.dmg`, `build/feed.json` and `build/feed.json.sig`. Without an Apple Developer account, `scripts/release-keys.sh` makes a certificate of your own and `scripts/make-dmg.sh --sign` signs with it, with no notarization. The whole release, from the version bump to the Homebrew cask, is in [docs/releasing.md](docs/releasing.md). Back up `update-signing.key`: copies already installed trust only that key, so a lost key means every installed copy has to be updated by hand once.
