//! The languages of the picker and of each engine. The built-in list is the original recorder's; any other
//! language whisper knows can be added in Settings by code or English name.

/// (code, label) in the order of the picker. "auto" lets the engine detect it.
pub const BUILT_IN: [(&str, &str); 8] = [
    ("auto", "Auto-detect"),
    ("en", "English"),
    ("nl", "Dutch"),
    ("de", "German"),
    ("fr", "French"),
    ("es", "Spanish"),
    ("it", "Italian"),
    ("pt", "Portuguese"),
];

/// Every language whisper's multilingual models know, as (code, lower-case English name): whisper.cpp's table.
pub const WHISPER: [(&str, &str); 100] = [
    ("en", "english"),
    ("zh", "chinese"),
    ("de", "german"),
    ("es", "spanish"),
    ("ru", "russian"),
    ("ko", "korean"),
    ("fr", "french"),
    ("ja", "japanese"),
    ("pt", "portuguese"),
    ("tr", "turkish"),
    ("pl", "polish"),
    ("ca", "catalan"),
    ("nl", "dutch"),
    ("ar", "arabic"),
    ("sv", "swedish"),
    ("it", "italian"),
    ("id", "indonesian"),
    ("hi", "hindi"),
    ("fi", "finnish"),
    ("vi", "vietnamese"),
    ("he", "hebrew"),
    ("uk", "ukrainian"),
    ("el", "greek"),
    ("ms", "malay"),
    ("cs", "czech"),
    ("ro", "romanian"),
    ("da", "danish"),
    ("hu", "hungarian"),
    ("ta", "tamil"),
    ("no", "norwegian"),
    ("th", "thai"),
    ("ur", "urdu"),
    ("hr", "croatian"),
    ("bg", "bulgarian"),
    ("lt", "lithuanian"),
    ("la", "latin"),
    ("mi", "maori"),
    ("ml", "malayalam"),
    ("cy", "welsh"),
    ("sk", "slovak"),
    ("te", "telugu"),
    ("fa", "persian"),
    ("lv", "latvian"),
    ("bn", "bengali"),
    ("sr", "serbian"),
    ("az", "azerbaijani"),
    ("sl", "slovenian"),
    ("kn", "kannada"),
    ("et", "estonian"),
    ("mk", "macedonian"),
    ("br", "breton"),
    ("eu", "basque"),
    ("is", "icelandic"),
    ("hy", "armenian"),
    ("ne", "nepali"),
    ("mn", "mongolian"),
    ("bs", "bosnian"),
    ("kk", "kazakh"),
    ("sq", "albanian"),
    ("sw", "swahili"),
    ("gl", "galician"),
    ("mr", "marathi"),
    ("pa", "punjabi"),
    ("si", "sinhala"),
    ("km", "khmer"),
    ("sn", "shona"),
    ("yo", "yoruba"),
    ("so", "somali"),
    ("af", "afrikaans"),
    ("oc", "occitan"),
    ("ka", "georgian"),
    ("be", "belarusian"),
    ("tg", "tajik"),
    ("sd", "sindhi"),
    ("gu", "gujarati"),
    ("am", "amharic"),
    ("yi", "yiddish"),
    ("lo", "lao"),
    ("uz", "uzbek"),
    ("fo", "faroese"),
    ("ht", "haitian creole"),
    ("ps", "pashto"),
    ("tk", "turkmen"),
    ("nn", "nynorsk"),
    ("mt", "maltese"),
    ("sa", "sanskrit"),
    ("lb", "luxembourgish"),
    ("my", "myanmar"),
    ("bo", "tibetan"),
    ("tl", "tagalog"),
    ("mg", "malagasy"),
    ("as", "assamese"),
    ("tt", "tatar"),
    ("haw", "hawaiian"),
    ("ln", "lingala"),
    ("ha", "hausa"),
    ("ba", "bashkir"),
    ("jw", "javanese"),
    ("su", "sundanese"),
    ("yue", "cantonese"),
];

/// The 25 European languages NVIDIA Parakeet TDT 0.6B v3 transcribes, as codes.
pub const PARAKEET_V3: [&str; 25] = [
    "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk",
];

fn capitalize(text: &str) -> String {
    let mut chars = text.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

/// The code of a language given by code or by English name ("th", "Thai", "thai"), as whisper knows it.
pub fn resolve(name: &str) -> Option<&'static str> {
    let name = name.trim().to_lowercase();
    WHISPER.iter().find(|(code, full)| *code == name || *full == name).map(|(code, _)| *code)
}

/// The English name of a language by its code: "th" is "Thai". Unknown codes come back as they are.
pub fn name(code: &str) -> String {
    BUILT_IN
        .iter()
        .find(|(c, _)| *c == code)
        .map(|(_, label)| (*label).to_owned())
        .or_else(|| WHISPER.iter().find(|(c, _)| *c == code).map(|(_, full)| capitalize(full)))
        .unwrap_or_else(|| code.to_owned())
}

/// The picker's languages: the built-in ones, then the added ones (codes or English names; unknown names are skipped).
pub fn list(added: &[String]) -> Vec<(String, String)> {
    let mut out: Vec<(String, String)> = BUILT_IN.iter().map(|(c, l)| ((*c).to_owned(), (*l).to_owned())).collect();
    for entry in added {
        if let Some(code) = resolve(entry) {
            if !out.iter().any(|(c, _)| c == code) {
                out.push((code.to_owned(), name(code)));
            }
        }
    }
    out
}

/// Whether the multilingual whisper models can transcribe `code` ("auto" always).
pub fn whisper_supports(code: &str) -> bool {
    code == "auto" || WHISPER.iter().any(|(c, _)| *c == code)
}

/// Whether Parakeet v3 can transcribe `code`; it detects the language itself, so "auto" works.
pub fn parakeet_supports(code: &str) -> bool {
    code == "auto" || PARAKEET_V3.contains(&code)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn languages_added_by_code_or_name_follow_the_built_in_ones() {
        // The original's config test: ["th", "Japanese", "en", "xx"] adds Thai and Japanese, skips the known and the unknown.
        let added: Vec<String> = ["th", "Japanese", "en", "xx"].iter().map(|s| s.to_string()).collect();
        let languages = list(&added);
        assert_eq!(languages.len(), BUILT_IN.len() + 2);
        assert_eq!(&languages[BUILT_IN.len()..], &[("th".to_owned(), "Thai".to_owned()), ("ja".to_owned(), "Japanese".to_owned())]);
    }

    #[test]
    fn no_added_languages_is_the_built_in_list() {
        assert_eq!(list(&[]).len(), BUILT_IN.len());
        assert_eq!(list(&[])[7], ("pt".to_owned(), "Portuguese".to_owned()));
    }

    #[test]
    fn engines_name_what_they_cannot_transcribe() {
        assert!(whisper_supports("th") && !parakeet_supports("th"));
        assert!(parakeet_supports("pt") && parakeet_supports("auto"));
        assert!(!whisper_supports("xx"));
        assert_eq!(name("haw"), "Hawaiian");
    }
}
