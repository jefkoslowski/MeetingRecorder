# Releasing Meeting Recorder

A release is a version bump, a signed universal disk image, a tag, a GitHub release with three assets, and two follow-up
edits (the Homebrew cask and the website footer). Do it from a clean checkout of `main`. The signing folder
(`release.keychain-db`, `keychain.password`, `MeetingRecorderRelease.p12` and `update-signing.key`) lives outside the
repository; see "Signing and releases" in [CONTRIBUTING.md](../CONTRIBUTING.md) for how it is made. Keep a copy of it: a new certificate is a new
identity to macOS, and a lost update key means every installed copy has to be updated by hand once.

Set these once per shell. `X.Y.Z` stands for the new version, with no `v` and no suffix.

```sh
export SIGN_KEYCHAIN=~/MeetingRecorderRelease/release.keychain-db
export UPDATE_SIGNING_KEY=~/MeetingRecorderRelease/update-signing.key
```

## 1. Bump the version

The version is written in three places, and a release refuses to build when they differ or carry a suffix.

1. `project.yml`: `CFBundleShortVersionString` (and raise `CFBundleVersion` by one).
2. `core/Cargo.toml`: `version`.
3. `core/Cargo.lock`: run `cargo build --release` in `core`, which rewrites the `meeting-core` entry.

Then run `xcodegen generate`, which rewrites `App/Resources/Info.plist` from `project.yml`, and commit all of them.

## 2. Date the changelog

In `CHANGELOG.md`, rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD` and put a fresh empty `## [Unreleased]` above it.
Make sure the entries say what a person using the app notices. Commit with the version bump.

## 3. Run the gate

```sh
scripts/test.sh
```

This runs the Rust and encoder tests, the app's tests, the notices check, and the release-check tests
(`scripts/check-entitlements-test.sh` and `scripts/release-checks-test.sh`). Fix anything that fails before building.

## 4. Build the signed image

Set `RELEASE_NOTES` to the release's short notes in English, taken from its changelog section. `--sign` refuses empty
notes, because `feed.json` carries them to every installed copy.

```sh
RELEASE_NOTES="..." scripts/make-dmg.sh --sign
```

This builds the app for arm64 and x86_64, fails unless `lipo` lists both for every binary in the app, signs it with the
hardened runtime and the two device entitlements (audio-input and camera), checks the entitlements, the runtime flag and
the signing authority, lays out the 660 x 400 window, signs the image, and writes `build/Meeting-Recorder.dmg`,
`build/feed.json` and `build/feed.json.sig`. The SHA-256 in `feed.json` is taken after the image is signed, and the
signature is verified against the public key before the script ends. It needs a desktop session, because Finder writes
the window layout.

Open the image and check the window: the app on the left, Applications on the right, the arrow between them.

When an Apple Developer account exists, `scripts/make-dmg.sh --notarize` does the same with a Developer ID identity
(`SIGN_IDENTITY`) and a `notarytool` keychain profile (`NOTARY_PROFILE`), submits the image and staples the ticket. Until
then the release is signed with your own certificate and macOS asks the user to choose Open Anyway the first time.

Before a release that touches capture, speech or actions, run `scripts/hardened-proof.sh`. It proves the microphone,
system audio, camera, Shortcut and script actions, the chapters model (downloaded and run for real), the model download and transcription in a build signed
with the release entitlements.

## 5. Tag

```sh
git tag -a vX.Y.Z -m "Meeting Recorder X.Y.Z"
```

The tag is made on the commit that holds the bump.

## 6. Push and watch CI

Push before creating the release: a release made for a tag the remote does not have would tag the remote's older `main`.

```sh
git push origin main vX.Y.Z
gh run watch
```

CI runs on Apple silicon and on Intel. A red run after a release is fixed with a new patch release, never by moving the tag.

## 7. Create the GitHub release

Upload exactly three assets, and use the changelog section as the notes:

```sh
awk '/^## \[/ { if (found) exit; if (index($0, "## [X.Y.Z]") == 1) { found = 1; next } } found' CHANGELOG.md > build/notes.md
gh release create vX.Y.Z build/Meeting-Recorder.dmg build/feed.json build/feed.json.sig \
  --title "Meeting Recorder X.Y.Z" --notes-file build/notes.md
```

The app reads `https://github.com/jefkoslowski/MeetingRecorder/releases/latest/download/feed.json`, so the release must be the
latest one and must not be a draft or a pre-release. Do not rename the assets.

## 8. Bump the Homebrew cask

In the tap repository, set the cask's `version` to `X.Y.Z` and its `sha256` to the SHA-256 in `feed.json`
(`shasum -a 256 build/Meeting-Recorder.dmg`). Keep quarantine on, and keep the `zap` stanza away from
`~/Documents/Meetings`. Commit and push the tap.

## 9. Update the website footer

The website is this repository's `gh-pages` branch. Change the version in its footer to `X.Y.Z` and push that branch. The
download button needs no change: it points at `releases/latest/download/Meeting-Recorder.dmg`.

## 10. Check the result

On a Mac with the previous version installed, choose Check for Updates… and confirm it offers `X.Y.Z`. On a clean Mac, or
a scratch copy, download the image from the release page, open the app (Open Anyway the first time) and confirm it reports
that it is up to date.
