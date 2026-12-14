//! The Support window's logic: the static Pix BR Code, where Pix is offered, and the one reminder
//! that appears fourteen days after first use. Swift draws the QR and the notice; it decides nothing.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// Fourteen days, in seconds.
pub const REMINDER_AFTER_SECS: i64 = 14 * 24 * 60 * 60;
/// Kept beside the recordings, not in the app's defaults: a reset of the settings must not bring the notice back.
const FILE_NAME: &str = "support-reminder.json";

/// Pix is offered only on a Mac whose region is Brazil, and only when a key is set.
pub fn shows_pix(region: &str, key: &str) -> bool {
    region == "BR" && !key.trim().is_empty()
}

fn field(id: &str, value: &str) -> String {
    format!("{id}{:02}{value}", value.len())
}

/// CRC-16/CCITT-FALSE: polynomial 0x1021, initial 0xFFFF, no reflection, as Pix and EMVCo require.
fn crc16(bytes: &[u8]) -> u16 {
    let mut crc: u16 = 0xFFFF;
    for &b in bytes {
        crc ^= u16::from(b) << 8;
        for _ in 0..8 {
            crc = if crc & 0x8000 != 0 { (crc << 1) ^ 0x1021 } else { crc << 1 };
        }
    }
    crc
}

/// Keeps ASCII only and cuts to `max` bytes: the EMV merchant fields are ASCII, and a length written in two digits cannot say more than 99.
fn ascii(text: &str, max: usize) -> String {
    text.chars().filter(char::is_ascii).take(max).collect()
}

/// A static Pix BR Code (EMV merchant-presented). No amount field, so the bank app asks the payer; field 01 is 11,
/// which marks the code static. The CRC covers every byte before it, including the "6304" that introduces it.
pub fn pix_payload(key: &str, name: &str, city: &str) -> String {
    let account = field("00", "br.gov.bcb.pix") + &field("01", key);
    let body = field("00", "01")
        + &field("01", "11")
        + &field("26", &account)
        + &field("52", "0000")
        + &field("53", "986")
        + &field("58", "BR")
        + &field("59", &ascii(name, 25))
        + &field("60", &ascii(city, 15))
        + &field("62", &field("05", "***"))
        + "6304";
    format!("{body}{:04X}", crc16(body.as_bytes()))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Record {
    pub first_used: i64,
    pub shown: bool,
}

/// Whether the notice is due now. Never while a recording or a transcription is running, and never after it was shown.
pub fn due(record: Record, now: i64, busy: bool) -> bool {
    !busy && !record.shown && now - record.first_used >= REMINDER_AFTER_SECS
}

fn file(dir: &Path) -> PathBuf {
    dir.join(FILE_NAME)
}

fn save(dir: &Path, record: Record) {
    if std::fs::create_dir_all(dir).is_err() {
        return;
    }
    let Ok(text) = serde_json::to_string(&record) else { return };
    let temp = dir.join(format!("{FILE_NAME}.tmp"));
    if std::fs::write(&temp, text).is_ok() {
        let _ = std::fs::rename(&temp, file(dir));
    }
}

/// A missing or unreadable file starts the fourteen days now: showing at once on a damaged file would nag on every launch.
fn load(dir: &Path, now: i64) -> Record {
    if let Some(record) = std::fs::read_to_string(file(dir)).ok().and_then(|t| serde_json::from_str(&t).ok()) {
        return record;
    }
    let record = Record { first_used: now, shown: false };
    save(dir, record);
    record
}

/// Reads the record in `dir` (starting it on the first call) and says whether the notice is due.
pub fn reminder_due(dir: &Path, now: i64, busy: bool) -> bool {
    due(load(dir, now), now, busy)
}

/// Writes down that the notice was shown, so it never returns.
pub fn mark_shown(dir: &Path, now: i64) {
    let record = load(dir, now);
    save(dir, Record { shown: true, ..record });
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: &str = "fef93b35-3484-42a4-ad4a-1e6c669568b6";
    const DAY: i64 = 24 * 60 * 60;

    // Worked out by hand from the EMV field layout, with the CRC from an independent implementation.
    #[test]
    fn the_static_code_for_the_pix_key_is_the_known_string() {
        assert_eq!(
            pix_payload(KEY, "JEFERSON KOSLOWSKI", "SAO PAULO"),
            "00020101021126580014br.gov.bcb.pix0136fef93b35-3484-42a4-ad4a-1e6c669568b65204000053039865802BR5918JEFERSON KOSLOWSKI6009SAO PAULO62070503***63044724"
        );
    }

    #[test]
    fn the_crc_is_the_standard_check_value() {
        assert_eq!(crc16(b"123456789"), 0x29B1);
    }

    /// The top-level EMV fields as (id, value), read back from the string the way a bank app does.
    fn fields(code: &str) -> Vec<(String, String)> {
        let mut out = Vec::new();
        let mut rest = code;
        while rest.len() >= 4 {
            let len: usize = rest[2..4].parse().unwrap();
            out.push((rest[..2].to_string(), rest[4..4 + len].to_string()));
            rest = &rest[4 + len..];
        }
        out
    }

    #[test]
    fn the_code_has_no_amount_field_and_is_marked_static() {
        let f = fields(&pix_payload(KEY, "A", "B"));
        assert!(f.iter().all(|(id, _)| id != "54"), "field 54 is the amount");
        assert!(f.contains(&("01".to_string(), "11".to_string())), "01 = 11 marks a static code");
    }

    #[test]
    fn long_or_non_ascii_names_are_cut_to_what_the_fields_allow() {
        let p = pix_payload(KEY, "JOSÉ DA SILVA SANTOS PEREIRA DE OLIVEIRA", "SÃO PAULO DO NORTE ALTO");
        assert!(p.contains("5925JOS DA SILVA SANTOS PEREI"));
        assert!(p.contains("6015SO PAULO DO NOR"));
    }

    #[test]
    fn pix_shows_only_in_brazil() {
        assert!(shows_pix("BR", KEY));
        assert!(!shows_pix("US", KEY));
        assert!(!shows_pix("", KEY));
        assert!(!shows_pix("BR", "  "));
    }

    fn fresh() -> Record {
        Record { first_used: 1_000_000, shown: false }
    }

    #[test]
    fn the_notice_is_due_at_fourteen_days_and_not_a_second_before() {
        let r = fresh();
        assert!(!due(r, r.first_used + 14 * DAY - 1, false));
        assert!(due(r, r.first_used + 14 * DAY, false));
    }

    #[test]
    fn the_notice_waits_while_a_recording_or_transcription_runs() {
        let r = fresh();
        assert!(!due(r, r.first_used + 30 * DAY, true));
        assert!(due(r, r.first_used + 30 * DAY, false));
    }

    #[test]
    fn the_notice_never_returns_once_shown() {
        let r = Record { shown: true, ..fresh() };
        assert!(!due(r, r.first_used + 400 * DAY, false));
    }

    #[test]
    fn the_first_call_starts_the_clock_and_the_shown_mark_survives_a_relaunch() {
        let scratch = crate::testutil::Scratch::new();
        let dir = scratch.dir("support");
        assert!(!reminder_due(&dir, 5_000, false));
        assert!(!reminder_due(&dir, 5_000 + 13 * DAY, false));
        assert!(reminder_due(&dir, 5_000 + 14 * DAY, false));
        mark_shown(&dir, 5_000 + 15 * DAY);
        assert!(!reminder_due(&dir, 5_000 + 60 * DAY, false));
    }

    #[test]
    fn a_damaged_file_restarts_the_days_instead_of_showing_at_once() {
        let scratch = crate::testutil::Scratch::new();
        let dir = scratch.dir("damaged");
        std::fs::write(file(&dir), "not json").unwrap();
        assert!(!reminder_due(&dir, 9_000_000, false));
        assert!(!reminder_due(&dir, 9_000_000 + 13 * DAY, false));
    }
}
