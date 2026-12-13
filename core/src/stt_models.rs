//! The speech models the app downloads: the original's whisper model list with the SHA-256 of each file at a
//! fixed revision (a download that differs is thrown away), and Parakeet's.

use serde::Serialize;

pub const DEFAULT: &str = "large-v3-turbo";

/// A fixed revision, so a later change upstream never reaches the app unseen.
pub const REPO: &str = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1";

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Model {
    pub name: &'static str,
    /// Download size in MB, for the text in the app.
    pub size_mb: u32,
    /// Of the file at `REPO`'s revision.
    pub sha256: &'static str,
    /// Whether the model knows English only.
    pub english_only: bool,
    /// whisper.cpp's name for the attention heads that align word times (`WHISPER_AHEADS_*`).
    pub aheads: &'static str,
}

impl Model {
    pub fn file(&self) -> String {
        format!("ggml-{}.bin", self.name)
    }
    pub fn url(&self) -> String {
        format!("{REPO}/{}", self.file())
    }
}

macro_rules! model {
    ($name:expr, $size:expr, $sha:expr, $en:expr, $aheads:expr) => {
        Model { name: $name, size_mb: $size, sha256: $sha, english_only: $en, aheads: $aheads }
    };
}

pub const MODELS: [Model; 10] = [
    model!("tiny", 75, "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21", false, "TINY"),
    model!("tiny.en", 75, "921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f", true, "TINY_EN"),
    model!("base", 142, "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe", false, "BASE"),
    model!("base.en", 142, "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002", true, "BASE_EN"),
    model!("small", 466, "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b", false, "SMALL"),
    model!("small.en", 466, "c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d", true, "SMALL_EN"),
    model!("medium", 1500, "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208", false, "MEDIUM"),
    model!("medium.en", 1500, "cc37e93478338ec7700281a7ac30a10128929eb8f427dda2e865faa8f6da4356", true, "MEDIUM_EN"),
    model!("large-v3", 3100, "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2", false, "LARGE_V3"),
    model!("large-v3-turbo", 1600, "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69", false, "LARGE_V3_TURBO"),
];

pub fn find(name: &str) -> Option<&'static Model> {
    MODELS.iter().find(|m| m.name == name)
}

/// The word-time alignment heads of a model file by its name; unknown names get none (plain token times).
pub fn aheads(name: &str) -> &'static str {
    find(name).map_or("", |m| m.aheads)
}

/// Whether a language can be transcribed by a model: English-only models know English only.
pub fn supports(model: &Model, language: &str) -> bool {
    !model.english_only || language == "en" || language == "auto"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_original_list_is_here_with_its_pinned_hashes() {
        // The original's models.rs, which the hashes were copied from: ten models, large-v3-turbo the default at 1600 MB.
        assert_eq!(MODELS.len(), 10);
        let turbo = find(DEFAULT).unwrap();
        assert_eq!(turbo.size_mb, 1600);
        assert_eq!(turbo.sha256, "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69");
        assert!(MODELS.iter().all(|m| m.sha256.len() == 64 && m.sha256.chars().all(|c| c.is_ascii_hexdigit())));
        assert_eq!(turbo.url(), "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo.bin");
    }

    #[test]
    fn english_only_models_refuse_other_languages() {
        let small_en = find("small.en").unwrap();
        assert!(supports(small_en, "en") && !supports(small_en, "pt"));
        assert!(supports(find("small").unwrap(), "pt"));
    }
}
