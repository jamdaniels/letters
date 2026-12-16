//! Case-insensitive in-note Find returning exact UTF-16 code-unit ranges.

/// Half-open UTF-16 range matching `NSRange` (`location`, `length`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Utf16Range {
    pub location: usize,
    pub length: usize,
}

impl Utf16Range {
    pub const fn new(location: usize, length: usize) -> Self {
        Self { location, length }
    }

    pub const fn end(self) -> usize {
        self.location + self.length
    }
}

/// Snapshot of a Find operation with optional active match index.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FindResult {
    pub query: String,
    pub matches: Vec<Utf16Range>,
    pub active_index: Option<usize>,
}

impl FindResult {
    pub fn empty() -> Self {
        Self {
            query: String::new(),
            matches: Vec::new(),
            active_index: None,
        }
    }

    pub fn active_range(&self) -> Option<Utf16Range> {
        self.active_index
            .and_then(|idx| self.matches.get(idx).copied())
    }

    pub fn counter_label(&self) -> String {
        if self.query.is_empty() {
            return String::new();
        }
        if self.matches.is_empty() {
            return "0 matches".to_owned();
        }
        format!(
            "{} / {}",
            self.active_index.unwrap_or(0) + 1,
            self.matches.len()
        )
    }
}

/// Finds all non-overlapping, case-insensitive occurrences of `query` in `text`,
/// returning exact UTF-16 code-unit `(location, length)` ranges.
pub fn find_matches(text: &str, query: &str) -> Vec<Utf16Range> {
    if query.is_empty() || text.is_empty() {
        return Vec::new();
    }

    // Fast path: when both strings are pure ASCII, UTF-16 offsets equal byte offsets
    // and ASCII case folding is identical to Unicode `to_lowercase`.
    if text.is_ascii() && query.is_ascii() {
        let hay = text.as_bytes();
        let needle = query.as_bytes();
        let n = needle.len();
        if n > hay.len() {
            return Vec::new();
        }
        let mut results = Vec::new();
        let mut i = 0;
        while i + n <= hay.len() {
            if hay[i..i + n].eq_ignore_ascii_case(needle) {
                results.push(Utf16Range::new(i, n));
                i += n;
            } else {
                i += 1;
            }
        }
        return results;
    }

    let needle: Vec<char> = query.to_lowercase().chars().collect();
    let n = needle.len();
    if n == 0 {
        return Vec::new();
    }

    // Map each lowercased haystack char back to the original char's UTF-16 span.
    let mut lower_chars = Vec::with_capacity(text.len());
    let mut lower_spans: Vec<(usize, usize)> = Vec::with_capacity(text.len());
    let mut utf16_pos = 0usize;
    for ch in text.chars() {
        let ch_utf16_len = ch.len_utf16();
        let start = utf16_pos;
        let end = utf16_pos + ch_utf16_len;
        utf16_pos = end;
        for lc in ch.to_lowercase() {
            lower_chars.push(lc);
            lower_spans.push((start, end));
        }
    }

    if n > lower_chars.len() {
        return Vec::new();
    }

    let mut results = Vec::new();
    let mut i = 0;
    while i + n <= lower_chars.len() {
        if lower_chars[i..i + n] == needle[..] {
            let match_start = lower_spans[i].0;
            let match_end = lower_spans[i + n - 1].1;
            if match_end > match_start {
                results.push(Utf16Range::new(match_start, match_end - match_start));
            }
            i += n;
            // If an original char expanded into multiple lowercase chars, advance past it so
            // subsequent matches never overlap in UTF-16 coordinates.
            while i < lower_chars.len() && lower_spans[i].0 < match_end {
                i += 1;
            }
        } else {
            i += 1;
        }
    }

    results
}

/// Searches `text` for `query` and activates the first match at or after `preferred_caret_utf16`
/// (wrapping to match `0` when all matches precede the caret).
pub fn search(text: &str, query: &str, preferred_caret_utf16: usize) -> FindResult {
    if query.is_empty() {
        return FindResult::empty();
    }
    let matches = find_matches(text, query);
    if matches.is_empty() {
        return FindResult {
            query: query.to_owned(),
            matches,
            active_index: None,
        };
    }
    let initial = matches
        .iter()
        .position(|r| r.location >= preferred_caret_utf16)
        .unwrap_or(0);
    FindResult {
        query: query.to_owned(),
        matches,
        active_index: Some(initial),
    }
}

/// Steps `active_index` forward or backward through `result.matches` with wrap-around.
pub fn step(result: &mut FindResult, forward: bool) {
    let count = result.matches.len();
    if count == 0 {
        return;
    }
    let next = match result.active_index {
        Some(idx) => {
            if forward {
                (idx + 1) % count
            } else {
                (idx + count - 1) % count
            }
        }
        None => {
            if forward {
                0
            } else {
                count - 1
            }
        }
    };
    result.active_index = Some(next);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn utf16_slice(text: &str, range: Utf16Range) -> String {
        let units: Vec<u16> = text.encode_utf16().collect();
        String::from_utf16(&units[range.location..range.end()]).unwrap()
    }

    #[test]
    fn case_insensitive_unicode_and_emoji_utf16_offsets() {
        let text = "Letters makes letters fast. Café and CAFÉ are equal. 👋🏽 Letters!";
        let matches = find_matches(text, "letters");
        assert_eq!(matches.len(), 3);
        for m in &matches {
            assert_eq!(utf16_slice(text, *m).to_lowercase(), "letters");
        }
        // Verify the third match accounts for surrogate pairs in 👋🏽 (4 UTF-16 code units).
        assert_eq!(utf16_slice(text, matches[2]), "Letters");

        let cafe = find_matches(text, "café");
        let extracted: Vec<String> = cafe.into_iter().map(|r| utf16_slice(text, r)).collect();
        assert_eq!(extracted, vec!["Café", "CAFÉ"]);
    }

    #[test]
    fn non_overlapping_matches() {
        let matches = find_matches("aaaa", "aa");
        assert_eq!(matches, vec![Utf16Range::new(0, 2), Utf16Range::new(2, 2)]);
    }

    #[test]
    fn wrap_navigation_and_counter_labels() {
        let text = "alpha beta ALPHA gamma alpha";
        let empty = search(text, "", 0);
        assert!(empty.matches.is_empty());
        assert_eq!(empty.counter_label(), "");

        let zero = search(text, "delta", 0);
        assert!(zero.matches.is_empty());
        assert_eq!(zero.active_index, None);
        assert_eq!(zero.counter_label(), "0 matches");

        let mut res = search(text, "alpha", 0);
        assert_eq!(res.matches.len(), 3);
        assert_eq!(res.active_index, Some(0));
        assert_eq!(res.counter_label(), "1 / 3");
        step(&mut res, true);
        assert_eq!(res.counter_label(), "2 / 3");
        step(&mut res, true);
        assert_eq!(res.counter_label(), "3 / 3");
        step(&mut res, true);
        assert_eq!(res.active_index, Some(0));
        step(&mut res, false);
        assert_eq!(res.active_index, Some(2));

        assert_eq!(search(text, "alpha", 7).active_index, Some(1));
        assert_eq!(search(text, "alpha", 100).active_index, Some(0));
    }

    #[test]
    fn emoji_query_search() {
        let text = "hi 👋🏽 there 👋🏽!";
        let matches = find_matches(text, "👋🏽");
        assert_eq!(matches.len(), 2);
        assert_eq!(matches[0], Utf16Range::new(3, 4));
        assert_eq!(utf16_slice(text, matches[0]), "👋🏽");
        assert_eq!(utf16_slice(text, matches[1]), "👋🏽");
    }
}
