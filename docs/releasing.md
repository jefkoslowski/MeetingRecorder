# Releasing Meeting Recorder

A release is a version bump, a universal disk image signed with an Apple Developer ID and notarized by Apple, a tag, a
GitHub release with three assets, and two follow-up edits (the Homebrew cask and the website footer). Do it from a clean
checkout of `main`.

The release needs two kinds of material, both kept outside the repository:

- The update key, `update-signing.key`, in the signing folder; see "Signing and releases" in
  [CONTRIBUTING.md](../CONTRIBUTING.md) for how it is made. Keep a copy of it: a lost update key means every installed
  copy has to be updated by hand once.
- From a secret store, as environment variables: the Developer ID Application certificate and its private key as a
  `.p12` in base64 (`DEVELOPER_ID_P12`), the `.p12`'s password (`DEVELOPER_ID_P12_PASSWORD`), and the text of an App
  Store Connect team API key's `.p8` file (`NOTARY_KEY`). The API key's Key ID and Issuer ID are not secret and go in
  `NOTARY_KEY_ID` and `NOTARY_ISSUER`. The key needs the Developer role, and only the team's Account Holder can create
  a Developer ID Application certificate.

Set these once per shell. `X.Y.Z` stands for the new version, with no `v` and no suffix.

```sh
export UPDATE_SIGNING_KEY=~/MeetingRecorderRelease/update-signing.key
export NOTARY_KEY_ID=... NOTARY_ISSUER=...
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

## 4. Build the signed and notarized image

Set `RELEASE_NOTES` to the release's short notes in English, taken from its changelog section. A release refuses empty
notes, because `feed.json` carries them to every installed copy. Run the script with the three secrets in its
environment, handed over by your secret store, never typed on the command line:

```sh
RELEASE_NOTES="..." scripts/make-dmg.sh --notarize
```

This builds the app for arm64 and x86_64, fails unless `lipo` lists both for every binary in the app, signs it with the
Developer ID, Apple's timestamp, the hardened runtime and the two device entitlements (audio-input and camera), and
checks the entitlements, the runtime flag, the signing authority and the Team ID. Apple notarizes the app, and its
ticket is stapled. The script then lays out the 660 x 400 window, signs the image, has Apple notarize it and staples
that ticket too. `scripts/check-notarized.sh` must accept both the app and the image: Developer ID signed, timestamped,
ticket stapled, and judged "Notarized Developer ID" by Gatekeeper. The script writes `build/Meeting-Recorder.dmg`,
`build/feed.json` and `build/feed.json.sig`. The SHA-256 in `feed.json` is taken after the image is stapled, and the
signature is verified against the public key before the script ends. It needs a desktop session, because Finder writes
the window layout, and a network connection for Apple's timestamp and notary services. Apple usually answers each
notarization within a few minutes.

The certificate goes into a throwaway keychain in a temporary folder, deleted when the script ends. That keychain is on
your keychain search list only while a command needs it. The `.p12` password reaches the importer through its
environment, and the API key is written to the temporary folder only after the build.

Open the image and check the window: the app on the left, Applications on the right, the arrow between them.

`scripts/make-dmg.sh --sign` still builds the same image signed with your own certificate (`SIGN_KEYCHAIN`, made by
`scripts/release-keys.sh`), with no Apple timestamp or notarization. macOS then asks the user to choose Open Anyway the
first time, so it is not for a release.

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
a scratch copy, download the image from the release page, open the app and confirm it opens with no Open Anyway step and
reports that it is up to date.
