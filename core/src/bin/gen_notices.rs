//! Generates App/Resources/ThirdPartyNotices.txt: the copyright notice and license text of every library built into
//! Meeting Recorder, which their licenses ask to travel with each copy of the app, and the attribution the models it
//! downloads ask for. The app's Licenses sheet shows it, and the app bundle carries it.
//!   gen_notices                    writes it
//!   gen_notices --check            fails when it differs from what Cargo.lock and core/notices say
//!   gen_notices --covers <binary>...  fails when the binaries hold code from a crate the notices leave out
//! The notices come from four places:
//!   - the crates cargo links into the core for macOS, each with the license text in its own package;
//!   - core/notices/rust-std.txt: the Rust standard library and the crates it is built from, which no Cargo.lock names;
//!   - core/notices/external.txt: code outside Cargo (FluidAudio, whisper.cpp and ggml, libogg, libopus, opusfile);
//!   - core/notices/models.txt: attribution for the models the app downloads.
//! Every linked crate is offered under MIT, alone or as one of its choices, and is used under MIT, or is offered under
//! BSD-3-Clause alone and used under that. Any other license is refused instead of guessed at, so its license, and what
//! that license asks of a copy, is read before it ships.

use serde::Deserialize;
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

/// The targets the app's Rust library is built for (project.yml, "Build Rust core"); a dependency limited to another
/// platform is not in the app.
const MACOS: [&str; 2] = ["aarch64-apple-darwin", "x86_64-apple-darwin"];
const MIT_GRANT: &str = "Permission is hereby granted, free of charge";
const UNICODE_GRANT: &str = "UNICODE LICENSE V3";

#[derive(Debug, Clone, PartialEq)]
struct Library {
    /// What a reader looks for, with the version when there is one: "serde 1.0.229".
    title: String,
    /// The license the library's authors offer it under, as they wrote it.
    offered: String,
    /// The license Meeting Recorder uses it under.
    used: String,
    source: String,
    note: Option<String>,
    text: String,
    /// The folder name its source paths carry inside a compiled binary.
    crate_name: Option<String>,
}

#[derive(Deserialize)]
struct Metadata {
    packages: Vec<Package>,
}

#[derive(Deserialize)]
struct Package {
    name: String,
    version: String,
    license: Option<String>,
    license_file: Option<String>,
    manifest_path: PathBuf,
    repository: Option<String>,
}

impl Package {
    fn dir(&self) -> &Path {
        self.manifest_path.parent().unwrap_or(Path::new("."))
    }
}

/// Line endings and trailing spaces differ between packages and say nothing; the words and line breaks stay as written.
fn tidy(text: &str) -> String {
    let lines: Vec<&str> = text.lines().map(str::trim_end).collect();
    let start = lines.iter().position(|l| !l.is_empty()).unwrap_or(lines.len());
    let end = lines.iter().rposition(|l| !l.is_empty()).map_or(start, |i| i + 1);
    lines[start..end].join("\n")
}

/// The license a crate is used under: MIT when it is one of the choices, or BSD-3-Clause when that is the only license.
fn license_used(expr: &str) -> Result<&'static str, String> {
    if expr.contains(" AND ") || expr.contains(" WITH ") || expr.contains('(') {
        return Err(format!("`{expr}` combines licenses; read what each part asks of a copy and teach gen_notices"));
    }
    if expr.split(" OR ").flat_map(|p| p.split('/')).any(|p| p.trim() == "MIT") {
        Ok("MIT")
    } else if expr.trim() == "BSD-3-Clause" {
        Ok("BSD-3-Clause")
    } else {
        Err(format!("`{expr}` does not offer MIT and is not BSD-3-Clause; read what it asks of a copy and teach gen_notices"))
    }
}

/// A phrase the license's own text always holds, so a notice file cannot pair a name with the wrong license. A license
/// with no phrase here (an attribution that links to its terms) must name a link, which `parse_entries` checks.
fn grant_of(used: &str) -> Option<&'static [&'static str]> {
    let first = used.split(" AND ").next().unwrap_or(used);
    match first {
        "MIT" => Some(&[MIT_GRANT]),
        "Unicode-3.0" => Some(&[UNICODE_GRANT]),
        "Apache-2.0" => Some(&["Apache License", "Version 2.0, January 2004", "TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION"]),
        "BSD-2-Clause" => Some(&["Redistributions in binary form must reproduce"]),
        "BSD-3-Clause" => Some(&["Neither the name"]),
        _ => None,
    }
}

/// Entries of a notices file: `@@@ title`, `key: value` lines, a blank line and the text, up to the next `@@@ `.
/// Lines before the first entry are comments.
fn parse_entries(file: &str, content: &str) -> Result<Vec<Library>, String> {
    let mut out = Vec::new();
    // A file may begin with its first entry, so the marker is also accepted at the very start.
    let content = format!("\n{content}");
    let mut chunks = content.split("\n@@@ ");
    let before = chunks.next().unwrap_or("");
    if before.lines().any(|l| !l.is_empty() && !l.starts_with('#')) {
        return Err(format!("{file}: text before the first `@@@ ` entry"));
    }
    for chunk in chunks {
        let (title, rest) = chunk.split_once('\n').ok_or_else(|| format!("{file}: an entry has no body"))?;
        let (header, text) = rest.split_once("\n\n").ok_or_else(|| format!("{file}: {title} has no blank line before its text"))?;
        let (mut offered, mut used, mut source, mut note, mut crate_name) = (None, None, None, None, None);
        for line in header.lines() {
            let (k, v) = line.split_once(": ").ok_or_else(|| format!("{file}: {title}: `{line}` is not `key: value`"))?;
            let slot = match k {
                "offered" => &mut offered,
                "used" => &mut used,
                "source" => &mut source,
                "note" => &mut note,
                "crate" => &mut crate_name,
                _ => return Err(format!("{file}: {title}: unknown key `{k}`")),
            };
            *slot = Some(v.to_string());
        }
        let need = |v: Option<String>, k: &str| v.ok_or_else(|| format!("{file}: {title} has no `{k}:` line"));
        let text = tidy(text);
        let (offered, used) = (need(offered, "offered")?, need(used, "used")?);
        match grant_of(&used) {
            Some(grants) if !grants.iter().all(|g| text.contains(g)) => return Err(format!("{file}: {title}: its text is not the {used} license")),
            Some(_) => {}
            // A license with no known grant is an attribution: its text must at least name the license's link.
            None if text.contains("https://") => {}
            None => return Err(format!("{file}: {title}: gen_notices knows no way to check a `{used}` text, and it names no link")),
        }
        out.push(Library { title: title.to_string(), offered, used, source: need(source, "source")?, note, text, crate_name });
    }
    if out.is_empty() {
        return Err(format!("{file}: no entries"));
    }
    Ok(out)
}

fn run(cargo: &str, core: &Path, args: &[&str]) -> Result<String, String> {
    let out = Command::new(cargo).args(args).current_dir(core).output().map_err(|e| format!("cargo {}: {e}", args[0]))?;
    if !out.status.success() {
        return Err(format!("cargo {} failed:\n{}", args[0], String::from_utf8_lossy(&out.stderr)));
    }
    String::from_utf8(out.stdout).map_err(|e| format!("cargo {}: {e}", args[0]))
}

/// (name, version) of every crate linked into the core for macOS: normal dependencies, without proc macros,
/// which run inside the compiler and leave nothing in the library.
fn linked_crates(cargo: &str, core: &Path) -> Result<BTreeSet<(String, String)>, String> {
    let mut args = vec!["tree", "--locked", "-e", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}"];
    for t in MACOS {
        args.extend(["--target", t]);
    }
    let mut out = BTreeSet::new();
    for line in run(cargo, core, &args)?.lines().filter(|l| !l.is_empty()) {
        let line = line.trim_end_matches(" (*)");
        let (name, rest) = line.split_once(" v").ok_or_else(|| format!("cargo tree line `{line}` is not `name vX.Y.Z`"))?;
        // The root package is printed with its path: `meeting-core v0.1.0 (/…/core)`.
        if rest.ends_with(')') {
            continue;
        }
        out.insert((name.to_string(), rest.to_string()));
    }
    Ok(out)
}

/// The text of `used` in the crate's package, recognised by the phrases `grant_of` names for that license.
fn license_text(p: &Package, used: &str) -> Result<String, String> {
    let grants = grant_of(used).ok_or_else(|| format!("{} {}: gen_notices knows no phrase for {used}", p.name, p.version))?;
    let read = |path: PathBuf| std::fs::read_to_string(&path).ok().map(|t| tidy(&t)).filter(|t| grants.iter().all(|g| t.contains(g)));
    if let Some(f) = &p.license_file {
        return read(p.dir().join(f)).ok_or_else(|| format!("{} {}: its license_file {f} holds no {used} text", p.name, p.version));
    }
    for f in ["LICENSE-MIT", "LICENSE-MIT.md", "LICENSE-MIT.txt", "LICENSE", "LICENSE.md", "LICENSE.txt"] {
        if let Some(t) = read(p.dir().join(f)) {
            return Ok(t);
        }
    }
    Err(format!("{} {}: no {used} license text in its package; teach gen_notices where its license file is", p.name, p.version))
}

struct Generated {
    path: PathBuf,
    text: String,
    libraries: Vec<Library>,
}

fn generate(core: &Path) -> Result<Generated, String> {
    let cargo = std::env::var("CARGO").unwrap_or_else(|_| "cargo".into());
    let linked = linked_crates(&cargo, core)?;
    let mut args = vec!["metadata", "--locked", "--format-version", "1"];
    for t in MACOS {
        args.extend(["--filter-platform", t]);
    }
    let meta: Metadata = serde_json::from_str(&run(&cargo, core, &args)?).map_err(|e| format!("cargo metadata: {e}"))?;
    let find = |name: &str, version: &str| meta.packages.iter().find(|p| p.name == name && p.version == version);

    let mut crates = Vec::new();
    for (name, version) in &linked {
        let p = find(name, version).ok_or_else(|| format!("{name} {version} is in cargo tree but not in cargo metadata"))?;
        let offered = p.license.clone().ok_or_else(|| format!("{name} {version} names no license"))?;
        let used = license_used(&offered).map_err(|e| format!("{name} {version}: {e}"))?;
        crates.push(Library {
            title: format!("{name} {version}"),
            used: used.into(),
            source: p.repository.clone().unwrap_or_else(|| format!("https://crates.io/crates/{name}")),
            note: None,
            text: license_text(p, used)?,
            crate_name: Some(name.clone()),
            offered,
        });
    }
    crates.sort_by_key(|l| l.title.to_lowercase());

    let read = |file: &str| -> Result<Vec<Library>, String> {
        let path = core.join("notices").join(file);
        let content = std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
        parse_entries(&path.display().to_string(), &content)
    };
    let std_libs = read("rust-std.txt")?;
    let external = read("external.txt")?;
    let models = read("models.txt")?;

    let mut libraries = crates.clone();
    libraries.extend(std_libs.clone());
    libraries.extend(external.clone());
    let path = core.parent().ok_or("core has no parent folder")?.join("App/Resources/ThirdPartyNotices.txt");
    let text = render(&[
        ("Libraries in Meeting Recorder's core", &crates),
        ("The Rust standard library and what it is built from", &std_libs),
        ("Libraries built into the app", &external),
        ("Models the app downloads (not part of the app)", &models),
    ]);
    Ok(Generated { path, text, libraries })
}

fn render(sections: &[(&str, &[Library])]) -> String {
    let rule = "─".repeat(80);
    let mut s = String::from(
        "Third-party software in Meeting Recorder\n\n\
         Meeting Recorder is built with the open source software listed below. For each\n\
         one, this file names the license Meeting Recorder uses it under and repeats the\n\
         copyright notices and license text that come with it. The models at the end are\n\
         downloaded when you ask for them; this file gives their attribution.\n",
    );
    let width = sections.iter().flat_map(|(_, libs)| libs.iter()).map(|l| l.title.chars().count()).max().unwrap_or(0) + 2;
    for (heading, libs) in sections {
        s += &format!("\n{heading}\n");
        for l in *libs {
            s += &format!("  {:<width$}{}\n", l.title, l.used);
        }
    }
    for l in sections.iter().flat_map(|(_, libs)| libs.iter()) {
        s += &format!("\n\n{rule}\n{}\n", l.title);
        if l.offered == l.used {
            s += &format!("License: {}\n", l.used);
        } else {
            s += &format!("License: {}, chosen from {}\n", l.used, l.offered);
        }
        if let Some(n) = &l.note {
            s += &wrap(n);
        }
        s += &format!("{}\n\n{}\n", l.source, l.text);
    }
    s
}

/// License texts come hard-wrapped at about 80 columns; notes are wrapped to match, so the file reads evenly in a
/// fixed-width view.
fn wrap(text: &str) -> String {
    let mut out = String::new();
    let mut line = String::new();
    for word in text.split_whitespace() {
        if !line.is_empty() && line.chars().count() + 1 + word.chars().count() > 80 {
            out += &line;
            out.push('\n');
            line.clear();
        }
        if !line.is_empty() {
            line.push(' ');
        }
        line += word;
    }
    out + &line + "\n"
}

/// Crate folder names in the source paths a compiled binary carries for panic messages and assertions, such as
/// `/.cargo/registry/src/index.crates.io-…/serde_json-1.0.154/src/de.rs` or `/cargo/registry/…/gimli-0.34.0/src/read/line.rs`.
fn crates_in(binary: &[u8]) -> BTreeSet<String> {
    let mut found = BTreeSet::new();
    let marker = b"registry/";
    let mut i = 0;
    while let Some(at) = binary[i..].windows(marker.len()).position(|w| w == marker) {
        let start = i + at + marker.len();
        let end = binary[start..].iter().position(|b| !b.is_ascii_graphic() || *b == b'"').map_or(binary.len(), |n| start + n);
        let path = String::from_utf8_lossy(&binary[start..end]);
        // The registry's own folders (`src`, `index.crates.io-1949cf8c6b5b557f`) carry no version, so the first
        // `name-1.2.3` folder is the crate's.
        if let Some(name) = path.split('/').find_map(crate_folder) {
            found.insert(name.to_string());
        }
        i = start;
    }
    found
}

/// `rustc-demangle-0.1.28` is crate `rustc-demangle`; names may hold dashes, versions start with a digit.
fn crate_folder(folder: &str) -> Option<&str> {
    folder.match_indices('-').map(|(i, _)| i).find_map(|i| {
        let mut parts = folder[i + 1..].splitn(3, '.');
        let numeric = |p: Option<&str>| p.is_some_and(|p| p.chars().next().is_some_and(|c| c.is_ascii_digit()));
        (numeric(parts.next()) && numeric(parts.next()) && numeric(parts.next())).then(|| &folder[..i])
    })
}

/// The crates of `binary` that no listed library names. A binary with no crate paths at all is refused: it is not
/// the app's binary, or was stripped of the paths this check reads, and an empty answer would pass it unchecked.
fn uncovered(binary: &[u8], libraries: &[Library]) -> Result<Vec<String>, String> {
    let found = crates_in(binary);
    if found.is_empty() {
        return Err("it holds no Rust crate source paths, so there is nothing to compare; is it the app's binary?".into());
    }
    let listed: BTreeSet<&str> = libraries.iter().filter_map(|l| l.crate_name.as_deref()).collect();
    Ok(found.into_iter().filter(|c| !listed.contains(c.as_str())).collect())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().collect();
    let check = args.iter().any(|a| a == "--check");
    // A Debug build keeps the code in a `.debug.dylib` beside the executable, so the paths of every file are read together.
    let covers = args.iter().position(|a| a == "--covers").map(|i| args[i + 1..].iter().take_while(|a| !a.starts_with("--")).cloned().collect::<Vec<_>>());
    let core = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let Generated { path, text, libraries } = match generate(&core) {
        Ok(g) => g,
        Err(e) => {
            eprintln!("gen_notices: {e}");
            return ExitCode::FAILURE;
        }
    };
    if let Some(binaries) = covers {
        if binaries.is_empty() {
            eprintln!("gen_notices: --covers needs the path of a binary");
            return ExitCode::FAILURE;
        }
        let mut bytes = Vec::new();
        for binary in &binaries {
            match std::fs::read(binary) {
                Ok(b) => bytes.extend(b),
                Err(e) => {
                    eprintln!("gen_notices: {binary}: {e}");
                    return ExitCode::FAILURE;
                }
            }
        }
        let binary = binaries.join(", ");
        match uncovered(&bytes, &libraries) {
            Err(e) => {
                eprintln!("gen_notices: {binary}: {e}");
                return ExitCode::FAILURE;
            }
            Ok(missing) if !missing.is_empty() => {
                eprintln!(
                    "gen_notices: {binary} holds code from {}, which ThirdPartyNotices.txt does not list; add the crate's notice \
                     (a standard library crate goes in core/notices/rust-std.txt) and run scripts/gen-notices.sh",
                    missing.join(", ")
                );
                return ExitCode::FAILURE;
            }
            Ok(_) => return ExitCode::SUCCESS,
        }
    }
    if check {
        if std::fs::read_to_string(&path).map_or(true, |on_disk| on_disk != text) {
            eprintln!("gen_notices: {} is out of date; run scripts/gen-notices.sh and commit the result", path.display());
            return ExitCode::FAILURE;
        }
    } else if let Err(e) = std::fs::write(&path, text) {
        eprintln!("gen_notices: {}: {e}", path.display());
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    // Intent: every library ships with its full license text, so a crate whose license gen_notices cannot satisfy
    // with an MIT text stops the build instead of shipping with the wrong notice.
    #[test]
    fn only_licenses_offering_mit_are_accepted() {
        for offered in ["MIT", "MIT OR Apache-2.0", "Apache-2.0 OR MIT", "Unlicense OR MIT", "MIT/Apache-2.0", "MIT OR Zlib OR Apache-2.0"] {
            assert_eq!(license_used(offered), Ok("MIT"), "{offered}");
        }
        for offered in ["Apache-2.0", "MPL-2.0", "(MIT OR Apache-2.0) AND Unicode-3.0", "Apache-2.0 WITH LLVM-exception", "MIT-0"] {
            assert!(license_used(offered).is_err(), "{offered}");
        }
    }

    // Intent: the updater links the dalek crates and subtle, which are BSD-3-Clause alone; that license is accepted and used
    // as it is, and a BSD license that is not the 3-clause one, or one combined with another, is still refused.
    #[test]
    fn bsd_3_clause_alone_is_used_under_bsd_3_clause() {
        assert_eq!(license_used("BSD-3-Clause"), Ok("BSD-3-Clause"));
        for offered in ["BSD-2-Clause", "BSD-3-Clause OR Apache-2.0", "BSD-3-Clause AND MIT", "0BSD", "BSD-1-Clause"] {
            assert!(license_used(offered).is_err(), "{offered}");
        }
        assert_eq!(license_used("MIT OR BSD-3-Clause"), Ok("MIT"));
    }

    // Intent: a BSD-3-Clause crate's notice is its own license text, never an MIT file or a text of another license.
    #[test]
    fn a_license_text_is_taken_only_when_it_is_the_license_used() {
        let dir = std::env::temp_dir().join(format!("gen_notices_text_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let bsd = "Copyright (c) A\n\nRedistributions in binary form must reproduce the above.\n\nNeither the name of the holder.\n";
        std::fs::write(dir.join("LICENSE"), bsd).unwrap();
        let p = Package { name: "dalek".into(), version: "1.0.0".into(), license: Some("BSD-3-Clause".into()), license_file: None, manifest_path: dir.join("Cargo.toml"), repository: None };
        assert!(license_text(&p, "BSD-3-Clause").unwrap().contains("Neither the name"));
        assert!(license_text(&p, "MIT").unwrap_err().contains("no MIT license text"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    // Intent: the gate names a crate whose code reached the app without a notice. These paths are the shapes a release
    // build of this core carries: a crates.io crate on a developer's machine, and a standard library crate.
    #[test]
    fn crates_are_read_from_the_source_paths_a_binary_carries() {
        let binary = b"\0\0/Users/someone/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/serde_json-1.0.157/src/de.rs\0\
            /cargo/registry/25cdd57fae9f0462/rustc-demangle-0.1.28/src/v0.rs\0\
            /rustc/20ddd01716a87c0fcf06ae4752d85a4abc15bcdf/library/std/src/thread/mod.rs\0";
        let found: Vec<String> = crates_in(binary).into_iter().collect();
        assert_eq!(found, ["rustc-demangle", "serde_json"]);
    }

    fn lib(crate_name: &str) -> Library {
        Library { title: crate_name.into(), offered: "MIT".into(), used: "MIT".into(), source: String::new(), note: None, text: String::new(), crate_name: Some(crate_name.into()) }
    }

    // Intent: --covers fails when the app holds a crate the notices leave out, and does not pass a binary it cannot read
    // crates from.
    #[test]
    fn a_binary_with_an_unlisted_crate_or_none_is_refused() {
        let binary = b"/root/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/serde-1.0.230/src/lib.rs\0\
            /root/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/zmij-1.0.23/src/lib.rs\0";
        assert_eq!(uncovered(binary, &[lib("serde"), lib("zmij")]), Ok(vec![]));
        assert_eq!(uncovered(binary, &[lib("serde")]), Ok(vec!["zmij".to_string()]));
        assert!(uncovered(b"no paths here", &[lib("serde")]).is_err());
    }

    const MIT_TEXT: &str = "Copyright (c) A\n\nPermission is hereby granted, free of charge, to any person";

    // Intent: a notices file keeps its entries, their keys and their text, and refuses a text that is not the license
    // its entry names.
    #[test]
    fn entries_are_read_and_a_wrong_license_text_is_refused() {
        let file = format!("# comment\n\n@@@ foo 1.0\noffered: MIT\nused: MIT\nsource: https://example.com/foo\nnote: A note.\ncrate: foo\n\n{MIT_TEXT}\n\n@@@ bar\noffered: CC-BY-4.0\nused: CC-BY-4.0\nsource: https://example.com/bar\n\nSee https://creativecommons.org/licenses/by/4.0/\n");
        let libs = parse_entries("f", &file).unwrap();
        assert_eq!(libs.len(), 2);
        assert_eq!((libs[0].title.as_str(), libs[0].crate_name.as_deref(), libs[0].note.as_deref()), ("foo 1.0", Some("foo"), Some("A note.")));
        assert_eq!(libs[0].text, MIT_TEXT);
        assert_eq!(libs[1].text, "See https://creativecommons.org/licenses/by/4.0/");

        let wrong = file.replacen("used: MIT", "used: Apache-2.0", 1);
        assert!(parse_entries("f", &wrong).unwrap_err().contains("not the Apache-2.0 license"));
        let unknown = "@@@ baz\noffered: Zlib\nused: Zlib\nsource: https://example.com\n\nplain text\n";
        assert!(parse_entries("f", unknown).unwrap_err().contains("knows no way to check a `Zlib` text"));
        let summary = "@@@ qux\noffered: Apache-2.0\nused: Apache-2.0\nsource: https://example.com\n\nLicensed under the Apache License, Version 2.0.\n";
        assert!(parse_entries("f", summary).unwrap_err().contains("not the Apache-2.0 license"));
    }

    // Intent: the checked-in notice files are the ones the app ships, so every entry in them parses and each names the
    // libraries and models the plan lists.
    #[test]
    fn the_checked_in_notices_parse_and_name_what_the_app_ships() {
        let core = Path::new(env!("CARGO_MANIFEST_DIR"));
        let titles = |file: &str| -> Vec<String> {
            let path = core.join("notices").join(file);
            parse_entries(file, &std::fs::read_to_string(path).unwrap()).unwrap().into_iter().map(|l| l.title).collect()
        };
        let external = titles("external.txt").join("|");
        for name in ["FluidAudio 0.18.7", "NemoTextProcessing", "LuxTTS English G2P", "Kokoro ANE v3", "whisper.cpp 1.9.6, llama.cpp b13335 and ggml", "libogg", "libopus", "opusfile"] {
            assert!(external.contains(name), "{name} is missing from external.txt");
        }
        let models = titles("models.txt").join("|");
        for name in ["Whisper models", "Parakeet TDT 0.6B v3", "Nemotron 3 Diarization", "Qwen3.5-2B"] {
            assert!(models.contains(name), "{name} is missing from models.txt");
        }
    }
}
