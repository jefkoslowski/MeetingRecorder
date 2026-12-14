# Changelog

All notable changes to Meeting Recorder are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- The release build is universal: it runs natively on Apple silicon and on Intel Macs. The Rust core, whisper.cpp and Opus are built for both, and the build fails unless every binary in the app lists both.
- The disk image is named `Meeting-Recorder.dmg`, with no version, so `releases/latest/download/Meeting-Recorder.dmg` is a permanent link. Its window is 660 x 400 with a drawn background and an arrow from the app to Applications.
- `scripts/make-dmg.sh` has three modes: a dry run (ad hoc signature), `--sign` (your own certificate, writes the signed update list) and `--notarize` (Developer ID, ready for when an Apple account exists).
- A release refuses to build when the version has a suffix or differs between `project.yml`, `core/Cargo.toml` and `core/Cargo.lock`, when the license notices are stale or miss a library, when the app lacks `LICENSE`, when its entitlements are not exactly audio-input and camera, or when the hardened runtime flag or the expected signing authority is missing.
- `scripts/hardened-proof.sh` runs the features the hardened runtime could block in a build signed with the release entitlements: microphone, system audio, camera, Shortcut and script actions, the coding agent, model download and transcription.
- `docs/releasing.md` lists every step of a release.
