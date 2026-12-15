use rune::time::{LocalTime, SystemTime, UNIX_EPOCH};

pub fn count_words(text: &str) -> usize {
    text.split_whitespace().count()
}

pub fn format_word_count(text: &str) -> String {
    let words = count_words(text);
    if words == 1 {
        "1 word".to_owned()
    } else {
        format!("{words} words")
    }
}

pub fn system_time_to_unix_secs(at: SystemTime) -> i64 {
    match at.duration_since(UNIX_EPOCH) {
        Ok(after) => i64::try_from(after.as_secs()).unwrap_or(i64::MAX),
        Err(err) => {
            let d = err.duration();
            let secs = i64::try_from(d.as_secs()).unwrap_or(i64::MAX);
            if d.subsec_nanos() > 0 {
                secs.saturating_add(1).saturating_neg()
            } else {
                secs.saturating_neg()
            }
        }
    }
}

const WEEKDAYS_SHORT: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const WEEKDAYS_LONG: [&str; 7] = [
    "Sunday",
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
];
const MONTHS_SHORT: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];
const MONTHS_LONG: [&str; 12] = [
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];

/// Proleptic Gregorian days since Unix epoch (`1970-01-01`), Howard Hinnant's `days_from_civil`.
fn days_from_civil(year: i32, month: u32, day: u32) -> i64 {
    let y = i64::from(year) - i64::from(month <= 2);
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let m = i64::from(month);
    let d = i64::from(day);
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// Weekday index (`0` = Sunday .. `6` = Saturday) for a day count since `1970-01-01` (Thursday).
fn weekday_index(days_since_epoch: i64) -> usize {
    (days_since_epoch + 4).rem_euclid(7) as usize
}

/// Compact relative last-edited label: `HH:MM` (today), `Yesterday, HH:MM`, `Tue, HH:MM` (2–6d),
/// or `6 Dec 2026` (7+ days or future clock skew).
pub fn format_edited_short(edited: LocalTime, now: LocalTime) -> String {
    let edited_days = days_from_civil(edited.year, edited.month, edited.day);
    let now_days = days_from_civil(now.year, now.month, now.day);
    let days_ago = now_days - edited_days;

    match days_ago {
        0 => format!("{:02}:{:02}", edited.hour, edited.minute),
        1 => format!("Yesterday, {:02}:{:02}", edited.hour, edited.minute),
        2..=6 => {
            let wd = WEEKDAYS_SHORT[weekday_index(edited_days)];
            format!("{wd}, {:02}:{:02}", edited.hour, edited.minute)
        }
        _ => {
            let mon = MONTHS_SHORT[(edited.month.clamp(1, 12) - 1) as usize];
            format!("{} {mon} {}", edited.day, edited.year)
        }
    }
}

pub fn format_edited_full(edited: LocalTime) -> String {
    let edited_days = days_from_civil(edited.year, edited.month, edited.day);
    let wd = WEEKDAYS_LONG[weekday_index(edited_days)];
    let mon = MONTHS_LONG[(edited.month.clamp(1, 12) - 1) as usize];
    format!(
        "Edited {wd}, {} {mon} {}, {:02}:{:02}",
        edited.day, edited.year, edited.hour, edited.minute
    )
}

pub fn format_edited_indicator(edited_secs: i64, now_ms: i64) -> (String, String) {
    let edited = LocalTime::at(edited_secs.saturating_mul(1000));
    let now = LocalTime::at(now_ms);
    (format_edited_short(edited, now), format_edited_full(edited))
}

/// Next local midnight in Unix milliseconds, adjusted for DST transitions, so relative date labels
/// roll over automatically without polling.
pub fn next_local_midnight_unix_ms(now_ms: i64) -> i64 {
    let now_local = LocalTime::at(now_ms);
    let sod = i64::from(now_local.hour) * 3600
        + i64::from(now_local.minute) * 60
        + i64::from(now_local.second);
    let secs_until_midnight = 86_400 - sod;
    let approx_midnight_ms = now_ms
        .div_euclid(1000)
        .saturating_add(secs_until_midnight)
        .saturating_mul(1000);
    let at_approx = LocalTime::at(approx_midnight_ms);
    let offset_diff_secs = i64::from(now_local.offset) - i64::from(at_approx.offset);
    approx_midnight_ms
        .saturating_add(offset_diff_secs.saturating_mul(1000))
        .max(now_ms.saturating_add(1_000))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn word_counting_handles_empty_whitespace_singular_and_unicode() {
        assert_eq!(count_words(""), 0);
        assert_eq!(count_words("   \n\t  "), 0);
        assert_eq!(count_words("Hello, world!\nSecond line."), 4);
        assert_eq!(count_words("café naïve ✨"), 3);

        assert_eq!(format_word_count(""), "0 words");
        assert_eq!(format_word_count("hello"), "1 word");
        assert_eq!(format_word_count("one two three"), "3 words");
    }

    #[test]
    fn edited_timestamp_formatting_covers_today_yesterday_week_and_older() {
        const CET: i32 = 3600;
        let epoch_ms = |year: i32, month: u32, day: u32, hour: u32, minute: u32| -> i64 {
            let days = days_from_civil(year, month, day);
            let local_secs = days * 86_400 + i64::from(hour) * 3600 + i64::from(minute) * 60;
            (local_secs - i64::from(CET)) * 1000
        };
        let local = |year, month, day, hour, minute| {
            LocalTime::at_offset(epoch_ms(year, month, day, hour, minute), CET)
        };

        let now = local(2026, 12, 13, 15, 1);

        let today = local(2026, 12, 13, 9, 5);
        assert_eq!(format_edited_short(today, now), "09:05");
        assert_eq!(
            format_edited_full(today),
            "Edited Sunday, 13 December 2026, 09:05"
        );

        let yesterday = local(2026, 12, 12, 21, 45);
        assert_eq!(format_edited_short(yesterday, now), "Yesterday, 21:45");
        assert_eq!(
            format_edited_full(yesterday),
            "Edited Saturday, 12 December 2026, 21:45"
        );

        let friday = local(2026, 12, 11, 10, 0);
        assert_eq!(format_edited_short(friday, now), "Fri, 10:00");
        assert_eq!(
            format_edited_full(friday),
            "Edited Friday, 11 December 2026, 10:00"
        );

        let tuesday = local(2026, 12, 8, 18, 15);
        assert_eq!(format_edited_short(tuesday, now), "Tue, 18:15");
        assert_eq!(
            format_edited_full(tuesday),
            "Edited Tuesday, 8 December 2026, 18:15"
        );

        let monday = local(2026, 12, 7, 8, 30);
        assert_eq!(format_edited_short(monday, now), "Mon, 08:30");
        assert_eq!(
            format_edited_full(monday),
            "Edited Monday, 7 December 2026, 08:30"
        );

        let last_sunday = local(2026, 12, 6, 11, 20);
        assert_eq!(format_edited_short(last_sunday, now), "6 Dec 2026");
        assert_eq!(
            format_edited_full(last_sunday),
            "Edited Sunday, 6 December 2026, 11:20"
        );

        let older = local(2025, 3, 14, 16, 45);
        assert_eq!(format_edited_short(older, now), "14 Mar 2025");
        assert_eq!(
            format_edited_full(older),
            "Edited Friday, 14 March 2025, 16:45"
        );

        let future = local(2026, 12, 15, 7, 10);
        assert_eq!(format_edited_short(future, now), "15 Dec 2026");
        assert_eq!(
            format_edited_full(future),
            "Edited Tuesday, 15 December 2026, 07:10"
        );
    }
}
