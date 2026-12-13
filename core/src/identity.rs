//! The move from the first bundle ID to the permanent one. The Swift side reads and writes the
//! defaults domains; this module decides which keys to carry over.

/// The bundle ID before the permanent name; its defaults domain is read once.
pub const OLD_BUNDLE_ID: &str = "com.meetingrecorder.app";

/// The keys of the old defaults domain to copy into the new one: every old key the new domain does
/// not already have, and none once the copy has been made. Copying never overwrites a setting made
/// under the new ID. Keys keep the old domain's order.
pub fn settings_to_copy(old_keys: &[String], new_keys: &[String], already_done: bool) -> Vec<String> {
    if already_done {
        return Vec::new();
    }
    old_keys.iter().filter(|k| !new_keys.contains(k)).cloned().collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keys(list: &[&str]) -> Vec<String> {
        list.iter().map(|k| k.to_string()).collect()
    }

    // The settings the app saves: keys RecorderController saves (format, language, mics, computerAudio, webcam, onboardingDone).
    const OLD: &[&str] = &["format", "language", "mics", "computerAudio", "webcam", "webcamCamera", "onboardingDone"];

    #[test]
    fn first_launch_copies_every_old_key() {
        assert_eq!(settings_to_copy(&keys(OLD), &[], false), keys(OLD));
    }

    #[test]
    fn a_key_set_under_the_new_id_is_not_overwritten() {
        let copied = settings_to_copy(&keys(OLD), &keys(&["language"]), false);
        assert_eq!(copied, keys(&["format", "mics", "computerAudio", "webcam", "webcamCamera", "onboardingDone"]));
    }

    #[test]
    fn nothing_is_copied_a_second_time() {
        assert!(settings_to_copy(&keys(OLD), &[], true).is_empty());
    }

    #[test]
    fn an_empty_old_domain_copies_nothing() {
        assert!(settings_to_copy(&[], &keys(&["language"]), false).is_empty());
    }
}
