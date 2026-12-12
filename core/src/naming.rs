//! Meeting folder and file names.

/// Replaces characters that cannot live in a file name and trims spaces and dots at the edges.
/// An empty result is "Meeting".
pub fn safe_name(text: &str) -> String {
    let cleaned: String = text
        .chars()
        .map(|c| if matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') { '-' } else { c })
        .collect();
    let trimmed = cleaned.trim_matches(|c| c == ' ' || c == '.');
    if trimmed.is_empty() {
        "Meeting".to_owned()
    } else {
        trimmed.to_owned()
    }
}

/// Calendar date and time of a Unix time shifted by a UTC offset (Howard Hinnant's civil-from-days).
pub fn civil(unix: i64, utc_offset_secs: i64) -> (i64, u32, u32, u32, u32) {
    let t = unix + utc_offset_secs;
    let days = t.div_euclid(86_400);
    let secs = t.rem_euclid(86_400);
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let year = yoe + era * 400 + i64::from(month <= 2);
    (year, month, day, (secs / 3600) as u32, (secs / 60 % 60) as u32)
}

/// Unix time of a local calendar time with the given UTC offset.
pub fn unix_from_civil(year: i64, month: u32, day: u32, hour: u32, minute: u32, utc_offset_secs: i64) -> i64 {
    let y = year - i64::from(month <= 2);
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let mp = if month > 2 { month - 3 } else { month + 9 } as i64;
    let doy = (153 * mp + 2) / 5 + i64::from(day) - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    days * 86_400 + i64::from(hour) * 3600 + i64::from(minute) * 60 - utc_offset_secs
}

/// `YYYYMMDDHHMM name`, in the local time given by the UTC offset.
pub fn folder_name(started_at: i64, utc_offset_secs: i64, title: &str) -> String {
    let (y, mo, d, h, mi) = civil(started_at, utc_offset_secs);
    format!("{y:04}{mo:02}{d:02}{h:02}{mi:02} {}", safe_name(title))
}

pub fn format_elapsed(secs: i64) -> String {
    let (h, m, s) = (secs / 3600, secs / 60 % 60, secs % 60);
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m:02}:{s:02}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unsafe_characters_become_dashes() {
        assert_eq!(safe_name(" Q3: plan/review. "), "Q3- plan-review");
    }

    #[test]
    fn empty_name_is_meeting() {
        assert_eq!(safe_name(" .. "), "Meeting");
    }

    #[test]
    fn folder_name_uses_local_minute() {
        // 2026-09-24 17:00 UTC is 14:00 in UTC-03:00.
        let utc = unix_from_civil(2026, 9, 24, 17, 0, 0);
        assert_eq!(folder_name(utc, -3 * 3600, "Weekly sync"), "202609241400 Weekly sync");
    }

    #[test]
    fn civil_conversion_round_trips_across_leap_days() {
        for (y, m, d) in [(2024, 2, 29), (1999, 12, 31), (2026, 3, 1), (1970, 1, 1)] {
            let t = unix_from_civil(y, m, d, 23, 59, 3600);
            assert_eq!(civil(t, 3600), (y, m, d, 23, 59));
        }
        assert_eq!(unix_from_civil(1970, 1, 1, 0, 0, 0), 0);
    }

    #[test]
    fn elapsed_shows_hours_only_when_needed() {
        assert_eq!(format_elapsed(65), "01:05");
        assert_eq!(format_elapsed(3725), "1:02:05");
    }
}
