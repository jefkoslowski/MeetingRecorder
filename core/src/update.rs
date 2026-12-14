//! Updates: what the update list says, whether it can be trusted, and the helper that swaps the app.
//!
//! The list is one JSON file, `{"stable": {"version", "url", "sha256", "notes"}}`, served beside `feed.json.sig`,
//! the Ed25519 signature of its exact bytes. Nothing in the list is read before the signature is checked, so the
//! version, the address, the notes and the DMG's hash all come from the owner of the key. Swift does the
//! network, mounting and relaunching; every decision is made here.

use base64::{engine::general_purpose::STANDARD, Engine};
use ed25519_dalek::{Signature, VerifyingKey};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::Read;
use std::path::Path;

/// A larger list is refused unread: the real one is a few hundred bytes.
pub const MAX_FEED_BYTES: usize = 256 * 1024;
/// A larger download is refused; the app's DMG is far below this.
pub const MAX_DOWNLOAD_BYTES: u64 = 700 * 1024 * 1024;
/// How long the helper waits for the new app to say it launched before it puts the old one back.
pub const CONFIRM_SECONDS: u32 = 60;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Release {
    pub version: String,
    pub url: String,
    /// Lowercase hex SHA-256 of the DMG, from the signed list.
    pub sha256: String,
    pub notes: Option<String>,
}

/// Why an update was refused. `code` is the stable name Swift turns into a sentence.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Problem {
    NotConfigured,
    TooLarge,
    Unreadable,
    BadSignature,
    InvalidEntry,
    PreRelease,
    WrongApp,
    WrongVersion,
    HashMismatch,
}

impl Problem {
    pub fn code(self) -> &'static str {
        match self {
            Problem::NotConfigured => "not_configured",
            Problem::TooLarge => "too_large",
            Problem::Unreadable => "unreadable",
            Problem::BadSignature => "bad_signature",
            Problem::InvalidEntry => "invalid_entry",
            Problem::PreRelease => "pre_release",
            Problem::WrongApp => "wrong_app",
            Problem::WrongVersion => "wrong_version",
            Problem::HashMismatch => "hash_mismatch",
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    UpToDate,
    Available(Release),
}

#[derive(Deserialize)]
struct Entry {
    version: String,
    url: String,
    sha256: String,
    notes: Option<String>,
}

#[derive(Deserialize)]
struct Feed {
    stable: Entry,
}

/// The numbers of a release version such as `0.2.0`, one to four of them. A suffix (`-beta.1`) makes it a pre-release, which
/// is never installed, so it has no value here.
fn numbers(version: &str) -> Option<Vec<u64>> {
    let parts: Vec<&str> = version.split('.').collect();
    if parts.is_empty() || parts.len() > 4 {
        return None;
    }
    parts.iter().map(|p| if !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()) { p.parse().ok() } else { None }).collect()
}

/// Whether `a` is a higher release than `b`: numbers compare by value ("0.10.0" is newer than "0.9.0"), missing numbers count as 0.
/// A version that is not plain dotted numbers is never newer.
pub fn is_newer(a: &str, b: &str) -> bool {
    let Some(na) = numbers(a) else { return false };
    // Build metadata ("+7") never changes the order; a suffix after "-" makes a pre-release.
    let b = b.split('+').next().unwrap_or(b);
    let (b_numbers, b_pre_release) = match b.split_once('-') {
        Some((n, _)) => (n, true),
        None => (b, false),
    };
    // A running version that cannot be read is never replaced: guessing 0.0.0 would allow a downgrade.
    let Some(nb) = numbers(b_numbers) else { return false };
    for i in 0..na.len().max(nb.len()) {
        let (x, y) = (na.get(i).copied().unwrap_or(0), nb.get(i).copied().unwrap_or(0));
        if x != y {
            return x > y;
        }
    }
    // A pre-release ranks below the release with the same numbers.
    b_pre_release
}

/// A feed or download address is https. A proof build also takes `file:` and `http:` so it can use scratch files.
pub fn address_allowed(url: &str, allow_local: bool) -> bool {
    url.starts_with("https://") && url.len() > 8 || (allow_local && (url.starts_with("file:///") || url.starts_with("http://")))
}

fn public_key(text: &str) -> Option<VerifyingKey> {
    let raw: [u8; 32] = STANDARD.decode(text.trim()).ok()?.try_into().ok()?;
    VerifyingKey::from_bytes(&raw).ok()
}

/// Whether an update can be looked for at all: a release build holds an address and a public key, a source build holds neither.
/// Only one of the two is a build that was made wrong, and it checks nothing either.
pub fn is_configured(feed: Option<&str>, key: Option<&str>, allow_local: bool) -> bool {
    matches!((feed, key), (Some(f), Some(k)) if address_allowed(f, allow_local) && public_key(k).is_some())
}

/// The address of a list's signature.
pub fn signature_url(feed: &str) -> String {
    format!("{feed}.sig")
}

/// Checks the list's signature, reads it and says whether a newer stable release is offered.
pub fn check(feed: &[u8], signature_b64: &str, key_b64: &str, current: &str, allow_local: bool) -> Result<Outcome, Problem> {
    if feed.len() > MAX_FEED_BYTES {
        return Err(Problem::TooLarge);
    }
    let key = public_key(key_b64).ok_or(Problem::NotConfigured)?;
    let signature = STANDARD.decode(signature_b64.trim()).ok().and_then(|b| Signature::from_slice(&b).ok()).ok_or(Problem::BadSignature)?;
    key.verify_strict(feed, &signature).map_err(|_| Problem::BadSignature)?;
    let entry = serde_json::from_slice::<Feed>(feed).map_err(|_| Problem::Unreadable)?.stable;
    let hash_ok = entry.sha256.len() == 64 && entry.sha256.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
    if !address_allowed(&entry.url, allow_local) || !hash_ok {
        return Err(Problem::InvalidEntry);
    }
    if numbers(&entry.version).is_none() {
        return Err(if entry.version.contains(['-', '+']) && numbers(entry.version.split(['-', '+']).next().unwrap_or("")).is_some() {
            Problem::PreRelease
        } else {
            Problem::InvalidEntry
        });
    }
    if !is_newer(&entry.version, current) {
        return Ok(Outcome::UpToDate);
    }
    Ok(Outcome::Available(Release { version: entry.version, url: entry.url, sha256: entry.sha256, notes: entry.notes.filter(|n| !n.trim().is_empty()) }))
}

/// The lowercase hex SHA-256 of a file, read in pieces.
pub fn sha256_file(path: &Path) -> Option<String> {
    let mut file = std::fs::File::open(path).ok()?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 1 << 20];
    loop {
        let n = file.read(&mut buffer).ok()?;
        if n == 0 {
            break;
        }
        hasher.update(&buffer[..n]);
    }
    Some(hasher.finalize().iter().map(|b| format!("{b:02x}")).collect())
}

/// Checks a downloaded DMG: a size that makes sense, and the hash the signed list named.
pub fn download_problem(path: &Path, expected_sha256: &str) -> Option<Problem> {
    // A file that cannot be read is a failed check, never a pass.
    let Ok(meta) = std::fs::metadata(path) else { return Some(Problem::HashMismatch) };
    if meta.len() == 0 || meta.len() > MAX_DOWNLOAD_BYTES {
        return Some(Problem::HashMismatch);
    }
    match sha256_file(path) {
        Some(hash) if hash == expected_sha256 => None,
        _ => Some(Problem::HashMismatch),
    }
}

/// Checks the app found inside the DMG: it is this app, at the version the signed list promised, and that version is newer than
/// the running one, so an old but validly built DMG cannot pass as a new one.
pub fn app_problem(found_bundle_id: &str, want_bundle_id: &str, found_version: &str, release_version: &str, current: &str) -> Option<Problem> {
    if found_bundle_id.is_empty() || found_bundle_id != want_bundle_id {
        return Some(Problem::WrongApp);
    }
    (found_version != release_version || !is_newer(release_version, current)).then_some(Problem::WrongVersion)
}

/// Why an update must wait, or nothing when it may go ahead. An update restarts the app, which would end a recording and stop a
/// transcription, so neither is ever interrupted.
pub fn install_blocker(recording: bool, transcribing: bool) -> Option<&'static str> {
    if recording {
        Some("recording")
    } else if transcribing {
        Some("transcribing")
    } else {
        None
    }
}

/// The line About shows for how this copy is signed. A Developer ID is Apple's, an own certificate is valid but not
/// notarized, and a copy built from source is signed ad hoc.
pub fn signing_kind(signature_valid: bool, ad_hoc: bool, developer_id: bool) -> &'static str {
    if developer_id {
        "developer_id"
    } else if !signature_valid {
        "unsigned"
    } else if ad_hoc {
        "ad_hoc"
    } else {
        "own_certificate"
    }
}

/// The install helper, run by `/bin/sh -c <script> sh <args>`. It waits for the app to quit, moves the old app aside, puts the new
/// one in its place and opens it. A failed swap puts the old app back and opens it, so the app is never left closed. After a swap
/// that opens the new app, the old one is kept until the new one writes its version into the confirmation file; without it within
/// `limit` seconds the new app is quit, the old one is put back and opened, and the failed version is written to the rollback file.
///
/// Arguments: 1 pid to wait for, 2 the installed app, 3 the new app, 4 `1` to open the app afterwards, 5 the stage folder to remove,
/// 6 the program that opens an app, 7 the confirmation file, 8 the version the new app must confirm, 9 seconds to wait,
/// 10 the rollback file. Exit: 0 installed, 1 the swap failed and the old app stayed, 2 rolled back, 3 rolled back and failed.
pub const HELPER_SCRIPT: &str = r#"
while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
old="$2"; new="$3"; bak="$(dirname "$old")/.Meeting-Recorder-old.app"; bad="$(dirname "$old")/.Meeting-Recorder-failed.app"
conf="$7"; want="$8"; limit="$9"; gone="${10}"
rm -rf "$bak" "$bad"; rm -f "$conf"
if mv "$old" "$bak" && mv "$new" "$old"; then
  rm -rf "$5"
  if [ "$4" != 1 ]; then rm -rf "$bak"; exit 0; fi
  "$6" "$old"
  t=0
  while [ "$t" -lt "$limit" ]; do
    [ "$(cat "$conf" 2>/dev/null)" = "$want" ] && { rm -rf "$bak"; exit 0; }
    sleep 1; t=$((t + 1))
  done
  pkill -f "$old/Contents/MacOS/" 2>/dev/null; sleep 1
  if mv "$old" "$bad" && mv "$bak" "$old"; then rm -rf "$bad"; printf '%s' "$want" > "$gone"; ok=2; else ok=3; fi
else
  [ -e "$bak" ] && mv "$bak" "$old"; rm -rf "$new"; ok=1
fi
[ "$4" = 1 ] && "$6" "$old"
exit $ok
"#;

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    const CURRENT: &str = "0.1.0";
    const HASH: &str = "3c9a1d2b4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f9";

    fn signing_key() -> SigningKey {
        SigningKey::from_bytes(&[7u8; 32])
    }

    fn key_text() -> String {
        STANDARD.encode(signing_key().verifying_key().to_bytes())
    }

    fn sign(bytes: &[u8]) -> String {
        STANDARD.encode(signing_key().sign(bytes).to_bytes())
    }

    fn feed(version: &str, url: &str, sha: &str) -> Vec<u8> {
        format!(r#"{{"stable":{{"version":"{version}","url":"{url}","sha256":"{sha}","notes":"Faster chapters."}}}}"#).into_bytes()
    }

    fn url(v: &str) -> String {
        format!("https://github.com/jefkoslowski/MeetingRecorder/releases/download/v{v}/Meeting-Recorder-{v}.dmg")
    }

    fn outcome(feed: &[u8]) -> Result<Outcome, Problem> {
        check(feed, &sign(feed), &key_text(), CURRENT, false)
    }

    #[test]
    fn a_newer_stable_release_is_offered_with_what_the_signed_list_says() {
        let f = feed("0.2.0", &url("0.2.0"), HASH);
        assert_eq!(
            outcome(&f),
            Ok(Outcome::Available(Release { version: "0.2.0".into(), url: url("0.2.0"), sha256: HASH.into(), notes: Some("Faster chapters.".into()) }))
        );
    }

    #[test]
    fn the_same_and_an_older_version_are_not_offered() {
        assert_eq!(outcome(&feed("0.1.0", &url("0.1.0"), HASH)), Ok(Outcome::UpToDate));
        assert_eq!(outcome(&feed("0.0.9", &url("0.0.9"), HASH)), Ok(Outcome::UpToDate));
    }

    #[test]
    fn versions_compare_by_number_not_by_text() {
        assert!(is_newer("0.10.0", "0.9.0"));
        assert!(is_newer("1.0", "0.9.9"));
        assert!(!is_newer("0.9.0", "0.10.0"));
        assert!(!is_newer("1.0.0", "1.0"));
    }

    #[test]
    fn a_pre_release_in_the_list_is_refused_even_when_its_numbers_are_higher() {
        assert_eq!(outcome(&feed("0.2.0-beta.1", &url("0.2.0"), HASH)), Err(Problem::PreRelease));
        assert_eq!(outcome(&feed("0.2.0+7", &url("0.2.0"), HASH)), Err(Problem::PreRelease));
    }

    #[test]
    fn a_version_that_is_not_numbers_is_an_invalid_entry() {
        assert_eq!(outcome(&feed("latest", &url("0.2.0"), HASH)), Err(Problem::InvalidEntry));
        assert_eq!(outcome(&feed("1.2.3.4.5", &url("0.2.0"), HASH)), Err(Problem::InvalidEntry));
    }

    #[test]
    fn a_running_pre_release_build_ranks_below_the_release_with_its_numbers() {
        let f = feed("0.2.0", &url("0.2.0"), HASH);
        assert!(matches!(check(&f, &sign(&f), &key_text(), "0.2.0-beta.1", false), Ok(Outcome::Available(_))));
        assert!(matches!(check(&f, &sign(&f), &key_text(), "0.2.1-beta.1", false), Ok(Outcome::UpToDate)));
    }

    #[test]
    fn a_list_changed_after_signing_is_refused() {
        let f = feed("0.2.0", &url("0.2.0"), HASH);
        let tampered = feed("0.9.0", &url("0.2.0"), HASH);
        assert_eq!(check(&tampered, &sign(&f), &key_text(), CURRENT, false), Err(Problem::BadSignature));
    }

    #[test]
    fn a_list_signed_by_another_key_is_refused() {
        let f = feed("0.2.0", &url("0.2.0"), HASH);
        let other = STANDARD.encode(SigningKey::from_bytes(&[9u8; 32]).sign(&f).to_bytes());
        assert_eq!(check(&f, &other, &key_text(), CURRENT, false), Err(Problem::BadSignature));
    }

    #[test]
    fn a_missing_or_garbled_signature_is_refused() {
        let f = feed("0.2.0", &url("0.2.0"), HASH);
        assert_eq!(check(&f, "", &key_text(), CURRENT, false), Err(Problem::BadSignature));
        assert_eq!(check(&f, "not base64!", &key_text(), CURRENT, false), Err(Problem::BadSignature));
        assert_eq!(check(&f, &STANDARD.encode([1u8; 10]), &key_text(), CURRENT, false), Err(Problem::BadSignature));
    }

    #[test]
    fn a_build_without_a_usable_key_checks_nothing() {
        let f = feed("0.2.0", &url("0.2.0"), HASH);
        assert_eq!(check(&f, &sign(&f), "", CURRENT, false), Err(Problem::NotConfigured));
        assert_eq!(check(&f, &sign(&f), &STANDARD.encode([1u8; 5]), CURRENT, false), Err(Problem::NotConfigured));
    }

    #[test]
    fn an_address_that_is_not_https_is_refused_unless_a_proof_allows_local_ones() {
        let f = feed("0.2.0", "http://example.com/a.dmg", HASH);
        assert_eq!(outcome(&f), Err(Problem::InvalidEntry));
        let local = feed("0.2.0", "file:///tmp/a.dmg", HASH);
        assert_eq!(outcome(&local), Err(Problem::InvalidEntry));
        assert!(matches!(check(&local, &sign(&local), &key_text(), CURRENT, true), Ok(Outcome::Available(_))));
    }

    #[test]
    fn a_hash_that_is_not_64_lowercase_hex_digits_is_refused() {
        assert_eq!(outcome(&feed("0.2.0", &url("0.2.0"), "abc")), Err(Problem::InvalidEntry));
        assert_eq!(outcome(&feed("0.2.0", &url("0.2.0"), &HASH.to_uppercase())), Err(Problem::InvalidEntry));
    }

    #[test]
    fn a_list_that_is_not_json_or_lacks_stable_is_unreadable() {
        for body in [&b"nonsense"[..], br#"{"beta":{}}"#, br#"{"stable":{"version":"0.2.0"}}"#] {
            assert_eq!(outcome(body), Err(Problem::Unreadable));
        }
    }

    #[test]
    fn a_list_over_the_size_limit_is_refused_before_anything_else() {
        let big = vec![b' '; MAX_FEED_BYTES + 1];
        assert_eq!(check(&big, &sign(&big), &key_text(), CURRENT, false), Err(Problem::TooLarge));
    }

    #[test]
    fn a_signature_made_by_the_update_tool_verifies() {
        // Made with `swift scripts/update-tool.swift` (CryptoKit), an implementation apart from this one.
        const KEY: &str = "ntKISszQzja8DEqlpL6E1fU+bhx6tZsVi+Crg5oyK20=";
        const FEED: &str = r#"{"stable":{"version":"0.2.0","url":"https://github.com/jefkoslowski/MeetingRecorder/releases/download/v0.2.0/Meeting-Recorder-0.2.0.dmg","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","notes":"Signed by the update tool."}}"#;
        const SIG: &str = "N8DQGOMbe7UXoOvqC+UgIF7rsa3qNVBG1ZyCN2O9cTAQRMF0sFS4Kv4Urwn5M5n+RZdHpjoJC0xjPF4k+opNAw==";
        assert!(matches!(check(FEED.as_bytes(), SIG, KEY, "0.1.0", false), Ok(Outcome::Available(_))));
    }

    #[test]
    fn configured_needs_both_an_address_and_a_good_key() {
        let good = key_text();
        let feed = "https://github.com/jefkoslowski/MeetingRecorder/releases/latest/download/feed.json";
        assert!(is_configured(Some(feed), Some(&good), false));
        assert!(!is_configured(None, None, false));
        assert!(!is_configured(Some(feed), None, false));
        assert!(!is_configured(None, Some(&good), false));
        assert!(!is_configured(Some("http://example.com/feed.json"), Some(&good), false));
        assert!(!is_configured(Some(feed), Some("bm9wZQ=="), false));
    }

    #[test]
    fn the_signature_sits_beside_the_list() {
        assert_eq!(signature_url("https://example.com/feed.json"), "https://example.com/feed.json.sig");
    }

    fn scratch(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("mr-update-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_download_is_checked_against_the_hash_in_the_signed_list() {
        let dir = scratch("dl");
        let file = dir.join("a.dmg");
        std::fs::write(&file, b"abc").unwrap();
        // SHA-256 of "abc", from FIPS 180-2's test vectors.
        let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
        assert_eq!(download_problem(&file, abc), None);
        assert_eq!(download_problem(&file, HASH), Some(Problem::HashMismatch));
        std::fs::write(&file, b"abd").unwrap();
        assert_eq!(download_problem(&file, abc), Some(Problem::HashMismatch));
        std::fs::write(&file, b"").unwrap();
        assert_eq!(download_problem(&file, abc), Some(Problem::HashMismatch));
    }

    #[test]
    fn a_download_that_is_missing_is_refused_not_passed() {
        let dir = scratch("missing");
        assert_eq!(download_problem(&dir.join("none.dmg"), HASH), Some(Problem::HashMismatch));
    }

    #[test]
    fn a_running_version_with_build_metadata_or_unreadable_is_never_downgraded() {
        assert!(!is_newer("0.2.0", "0.2.0+7"));
        assert!(is_newer("0.3.0", "0.2.0+7"));
        assert!(!is_newer("0.0.1", "garbage"));
        assert!(!is_newer("0.2.0", ""));
    }

    #[test]
    fn an_app_must_be_this_app_at_the_promised_newer_version() {
        let id = "io.github.jefkoslowski.meetingrecorder";
        assert_eq!(app_problem(id, id, "0.2.0", "0.2.0", "0.1.0"), None);
        assert_eq!(app_problem("com.example.other", id, "0.2.0", "0.2.0", "0.1.0"), Some(Problem::WrongApp));
        assert_eq!(app_problem("", id, "0.2.0", "0.2.0", "0.1.0"), Some(Problem::WrongApp));
        assert_eq!(app_problem(id, id, "0.1.5", "0.2.0", "0.1.0"), Some(Problem::WrongVersion));
        // The list promised 0.1.0 and the running app is 0.1.0: an old DMG replayed under a new signature.
        assert_eq!(app_problem(id, id, "0.1.0", "0.1.0", "0.1.0"), Some(Problem::WrongVersion));
    }

    #[test]
    fn nothing_is_installed_during_a_recording_or_a_transcription() {
        assert_eq!(install_blocker(true, false), Some("recording"));
        assert_eq!(install_blocker(false, true), Some("transcribing"));
        assert_eq!(install_blocker(true, true), Some("recording"));
        assert_eq!(install_blocker(false, false), None);
    }

    #[test]
    fn the_signing_line_names_the_three_kinds_of_copy() {
        assert_eq!(signing_kind(true, false, true), "developer_id");
        assert_eq!(signing_kind(true, false, false), "own_certificate");
        assert_eq!(signing_kind(true, true, false), "ad_hoc");
        assert_eq!(signing_kind(false, false, false), "unsigned");
    }

    // The helper, run for real over scratch folders: a folder holds the old app, another holds the new one.
    struct Run {
        dir: std::path::PathBuf,
    }

    impl Run {
        fn new(name: &str) -> Run {
            let dir = scratch(name);
            for (app, version) in [("Apps/Meeting Recorder.app", "old"), ("stage/new.app", "new")] {
                std::fs::create_dir_all(dir.join(app)).unwrap();
                std::fs::write(dir.join(app).join("version"), version).unwrap();
            }
            // The opener stands in for /usr/bin/open: it records which app it opened and, when told to, confirms like a new app that launched.
            let opener = dir.join("open.sh");
            let body = format!(
                "#!/bin/sh\necho \"$(cat \"$1/version\")\" >> '{d}/opened.txt'\n[ \"$(cat \"$1/version\")\" = new ] && [ -e '{d}/confirms' ] && printf 0.2.0 > '{d}/confirmed'\nexit 0\n",
                d = dir.display()
            );
            std::fs::write(&opener, body).unwrap();
            std::process::Command::new("chmod").arg("+x").arg(&opener).status().unwrap();
            Run { dir }
        }

        fn helper(&self, relaunch: bool, seconds: u32) -> i32 {
            let gone = std::process::Command::new("true").spawn().and_then(|mut c| c.wait().map(|_| c.id())).unwrap();
            let d = &self.dir;
            std::process::Command::new("/bin/sh")
                .arg("-c")
                .arg(HELPER_SCRIPT)
                .args(["sh", &gone.to_string()])
                .arg(d.join("Apps/Meeting Recorder.app"))
                .arg(d.join("stage/new.app"))
                .arg(if relaunch { "1" } else { "0" })
                .arg(d.join("stage"))
                .arg(d.join("open.sh"))
                .arg(d.join("confirmed"))
                .arg("0.2.0")
                .arg(seconds.to_string())
                .arg(d.join("rolled-back"))
                .status()
                .unwrap()
                .code()
                .unwrap()
        }

        fn installed(&self) -> String {
            std::fs::read_to_string(self.dir.join("Apps/Meeting Recorder.app/version")).unwrap()
        }

        fn opened(&self) -> Vec<String> {
            std::fs::read_to_string(self.dir.join("opened.txt")).unwrap_or_default().lines().map(String::from).collect()
        }

        fn beside_the_app(&self) -> Vec<String> {
            let mut names: Vec<String> = std::fs::read_dir(self.dir.join("Apps")).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
            names.sort();
            names
        }
    }

    #[test]
    fn the_helper_swaps_in_the_new_app_and_keeps_it_once_it_confirms() {
        let run = Run::new("swap");
        std::fs::write(run.dir.join("confirms"), "").unwrap();
        assert_eq!(run.helper(true, 5), 0);
        assert_eq!(run.installed(), "new");
        assert_eq!(run.opened(), ["new"]);
        assert_eq!(run.beside_the_app(), ["Meeting Recorder.app"]);
        assert!(!run.dir.join("stage").exists(), "the stage folder is removed");
    }

    #[test]
    fn the_helper_puts_the_old_app_back_when_the_new_one_never_confirms() {
        let run = Run::new("rollback");
        assert_eq!(run.helper(true, 2), 2);
        assert_eq!(run.installed(), "old");
        assert_eq!(run.opened(), ["new", "old"]);
        assert_eq!(run.beside_the_app(), ["Meeting Recorder.app"]);
        assert_eq!(std::fs::read_to_string(run.dir.join("rolled-back")).unwrap(), "0.2.0");
    }

    #[test]
    fn the_helper_leaves_the_old_app_and_opens_it_when_the_swap_fails() {
        use std::os::unix::fs::PermissionsExt;
        let run = Run::new("blocked");
        let apps = run.dir.join("Apps");
        std::fs::set_permissions(&apps, std::fs::Permissions::from_mode(0o555)).unwrap();
        let code = run.helper(true, 2);
        std::fs::set_permissions(&apps, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(code, 1);
        assert_eq!(run.installed(), "old");
        assert_eq!(run.opened(), ["old"]);
        assert!(!run.dir.join("rolled-back").exists());
    }

    #[test]
    fn the_helper_installs_without_opening_when_asked_not_to() {
        let run = Run::new("quiet");
        assert_eq!(run.helper(false, 2), 0);
        assert_eq!(run.installed(), "new");
        assert!(run.opened().is_empty());
        assert_eq!(run.beside_the_app(), ["Meeting Recorder.app"]);
    }

    #[test]
    fn the_confirmation_wait_is_sixty_seconds() {
        assert_eq!(CONFIRM_SECONDS, 60);
    }
}
