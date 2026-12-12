//! Which microphones to record, and the transcript languages the ready view offers.

/// The microphones to record: the chosen ones that are present, else the default one, else the
/// first. An explicitly empty choice records none.
pub fn pick(present: &[String], default_id: Option<&str>, chosen: Option<&[String]>) -> Vec<String> {
    if chosen.is_some_and(<[String]>::is_empty) {
        return Vec::new();
    }
    let chosen = chosen.unwrap_or_default();
    let picked: Vec<String> = present.iter().filter(|id| chosen.contains(id)).cloned().collect();
    if !picked.is_empty() {
        return picked;
    }
    present.iter().find(|id| Some(id.as_str()) == default_id).or(present.first()).map(|id| vec![id.clone()]).unwrap_or_default()
}

/// The language codes of the original's dropdown; "auto" detects.
pub const LANGUAGES: [&str; 8] = ["auto", "en", "nl", "de", "fr", "es", "it", "pt"];

#[cfg(test)]
mod tests {
    use super::*;

    fn present() -> Vec<String> {
        vec!["a".into(), "b".into()]
    }
    fn ids(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn chosen_and_present_win() {
        assert_eq!(pick(&present(), Some("a"), Some(&ids(&["b", "gone"]))), ids(&["b"]));
    }
    #[test]
    fn nothing_chosen_uses_the_default() {
        assert_eq!(pick(&present(), Some("b"), None), ids(&["b"]));
    }
    #[test]
    fn chosen_but_all_gone_falls_back() {
        assert_eq!(pick(&present(), Some("zz"), Some(&ids(&["gone"]))), ids(&["a"]));
    }
    #[test]
    fn explicitly_empty_means_no_mic() {
        assert!(pick(&present(), Some("a"), Some(&[])).is_empty());
    }
}
