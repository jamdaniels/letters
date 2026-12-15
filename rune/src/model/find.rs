use rune::TextEdit;

fn find_matches_unicode_chunk(
    chunk: &str,
    base: usize,
    needle: &str,
    lowered: &mut String,
    byte_to_orig: &mut Vec<(usize, usize)>,
    matches: &mut Vec<(usize, usize)>,
) {
    lowered.clear();
    byte_to_orig.clear();
    for (orig_start, ch) in chunk.char_indices() {
        let orig_end = orig_start + ch.len_utf8();
        for lch in ch.to_lowercase() {
            let before = lowered.len();
            lowered.push(lch);
            for _ in before..lowered.len() {
                byte_to_orig.push((orig_start, orig_end));
            }
        }
    }

    let mut search_from = 0;
    while search_from < lowered.len() {
        let Some(rel) = lowered[search_from..].find(needle) else {
            break;
        };
        let l_start = search_from + rel;
        let l_end = l_start + needle.len();
        let orig_start = byte_to_orig[l_start].0;
        let orig_end = byte_to_orig[l_end - 1].1;
        if orig_start < orig_end
            && chunk.is_char_boundary(orig_start)
            && chunk.is_char_boundary(orig_end)
        {
            matches.push((base + orig_start, base + orig_end));
        }
        search_from = l_end;
    }
}

/// Case-insensitive substring search returning non-overlapping UTF-8 byte ranges `(start, end)`
/// guaranteed to fall on valid `char` boundaries of `haystack`.
pub fn find_matches(haystack: &str, query: &str) -> Vec<(usize, usize)> {
    if query.is_empty() || haystack.is_empty() {
        return Vec::new();
    }

    if haystack.is_ascii() && query.is_ascii() {
        let h_bytes = haystack.as_bytes();
        let q_bytes = query.as_bytes();
        let q_len = q_bytes.len();
        if q_len > h_bytes.len() {
            return Vec::new();
        }
        let mut matches = Vec::new();
        let mut i = 0;
        while i + q_len <= h_bytes.len() {
            if h_bytes[i..i + q_len].eq_ignore_ascii_case(q_bytes) {
                matches.push((i, i + q_len));
                i += q_len;
            } else {
                i += 1;
            }
        }
        return matches;
    }

    // Unicode-safe path: map each lowercased byte back to its original UTF-8 character span.
    // Single-line queries scan line-by-line so peak memory stays O(longest line).
    let needle: String = query.chars().flat_map(char::to_lowercase).collect();
    if needle.is_empty() {
        return Vec::new();
    }

    let mut matches = Vec::new();
    if !query.contains('\n') && !query.contains('\r') {
        let mut lowered = String::new();
        let mut byte_to_orig = Vec::new();
        let mut line_base = 0;
        for line in haystack.split_inclusive('\n') {
            find_matches_unicode_chunk(
                line,
                line_base,
                &needle,
                &mut lowered,
                &mut byte_to_orig,
                &mut matches,
            );
            line_base += line.len();
        }
    } else {
        let mut lowered = String::with_capacity(haystack.len());
        let mut byte_to_orig = Vec::with_capacity(haystack.len());
        find_matches_unicode_chunk(
            haystack,
            0,
            &needle,
            &mut lowered,
            &mut byte_to_orig,
            &mut matches,
        );
    }
    matches
}

#[derive(Clone, Debug, Default)]
pub struct FindState {
    pub open: bool,
    pub query: TextEdit,
    pub matches: Vec<(usize, usize)>,
    pub active: Option<usize>,
}

impl FindState {
    /// Applies precomputed matches, anchoring the active match near `prefer_offset` (or clamping).
    pub fn apply_matches(&mut self, matches: Vec<(usize, usize)>, prefer_offset: Option<usize>) {
        self.matches = matches;
        if self.matches.is_empty() {
            self.active = None;
            return;
        }
        if let Some(offset) = prefer_offset {
            let idx = self
                .matches
                .iter()
                .position(|&(s, _)| s >= offset)
                .unwrap_or(0);
            self.active = Some(idx);
        } else {
            self.active = Some(self.active.map_or(0, |i| i.min(self.matches.len() - 1)));
        }
    }

    pub fn recompute(&mut self, haystack: &str, prefer_offset: Option<usize>) {
        let matches = find_matches(haystack, &self.query.text);
        self.apply_matches(matches, prefer_offset);
    }

    pub fn step(&mut self, forward: bool) -> Option<(usize, usize)> {
        let len = self.matches.len();
        if len == 0 {
            self.active = None;
            return None;
        }
        let next = match self.active {
            None => {
                if forward {
                    0
                } else {
                    len - 1
                }
            }
            Some(cur) => {
                if forward {
                    (cur + 1) % len
                } else if cur == 0 {
                    len - 1
                } else {
                    cur - 1
                }
            }
        };
        self.active = Some(next);
        Some(self.matches[next])
    }

    pub fn active_range(&self) -> Option<(usize, usize)> {
        self.active.and_then(|i| self.matches.get(i).copied())
    }

    pub fn status_label(&self) -> String {
        if self.query.text.is_empty() {
            return String::new();
        }
        if self.matches.is_empty() {
            return "0 matches".to_owned();
        }
        let cur = self.active.map_or(1, |i| i + 1);
        format!("{cur} / {}", self.matches.len())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn find_matches_case_insensitive_ascii_and_unicode() {
        let text = "Here's to the crazy ones. The misfits. The crazy rebels.";
        let hits = find_matches(text, "CRAZY");
        assert_eq!(hits.len(), 2);
        assert_eq!(&text[hits[0].0..hits[0].1], "crazy");
        assert_eq!(&text[hits[1].0..hits[1].1], "crazy");

        assert_eq!(find_matches("aaaa", "aa"), vec![(0, 2), (2, 4)]);
        assert!(find_matches("hello", "").is_empty());
        assert!(find_matches("", "hello").is_empty());

        let uni = "Café résumé CAFÉ";
        let uni_hits = find_matches(uni, "café");
        assert_eq!(uni_hits.len(), 2);
        assert_eq!(&uni[uni_hits[0].0..uni_hits[0].1], "Café");
        assert_eq!(&uni[uni_hits[1].0..uni_hits[1].1], "CAFÉ");
    }

    #[test]
    fn find_state_steps_forward_and_backward_with_wrap() {
        let mut find = FindState::default();
        find.query.replace_text("the");
        let text = "The quick brown fox jumps over the lazy dog near THE river.";
        find.recompute(text, Some(0));
        assert_eq!(find.matches.len(), 3);
        assert_eq!(find.active, Some(0));
        assert_eq!(find.status_label(), "1 / 3");

        let r1 = find.step(true).unwrap();
        assert_eq!(&text[r1.0..r1.1], "the");
        assert_eq!(find.status_label(), "2 / 3");

        let r2 = find.step(true).unwrap();
        assert_eq!(&text[r2.0..r2.1], "THE");
        assert_eq!(find.status_label(), "3 / 3");

        let r0 = find.step(true).unwrap();
        assert_eq!(&text[r0.0..r0.1], "The");
        assert_eq!(find.status_label(), "1 / 3");

        let r2_back = find.step(false).unwrap();
        assert_eq!(&text[r2_back.0..r2_back.1], "THE");
        assert_eq!(find.status_label(), "3 / 3");

        find.query.replace_text("nonexistent");
        find.recompute(text, Some(0));
        assert_eq!(find.status_label(), "0 matches");
        assert_eq!(find.step(true), None);
    }

    #[test]
    fn find_matches_unicode_line_by_line_and_multiline_fallback() {
        let text = concat!(
            "First line — “Straße” and ‘STRASSE’\n",
            "Second line: İstanbul vs i\u{0307}stanbul and Café\n",
            "Third line: “STRAẞE” — résumé CAFÉ\n",
        );

        let sharp_s = find_matches(text, "straße");
        assert_eq!(sharp_s.len(), 2);
        assert_eq!(&text[sharp_s[0].0..sharp_s[0].1], "Straße");
        assert_eq!(&text[sharp_s[1].0..sharp_s[1].1], "STRAẞE");

        let istanbul = find_matches(text, "i\u{0307}stanbul");
        assert_eq!(istanbul.len(), 2);
        assert_eq!(&text[istanbul[0].0..istanbul[0].1], "İstanbul");
        assert_eq!(&text[istanbul[1].0..istanbul[1].1], "i\u{0307}stanbul");

        let cafe = find_matches(text, "CAFÉ");
        assert_eq!(cafe.len(), 2);
        assert_eq!(&text[cafe[0].0..cafe[0].1], "Café");
        assert_eq!(&text[cafe[1].0..cafe[1].1], "CAFÉ");

        let em_dash = find_matches(text, "—");
        assert_eq!(em_dash.len(), 2);
        for &(s, e) in &em_dash {
            assert_eq!(&text[s..e], "—");
        }

        let cross_line = find_matches(text, "café\nthird line");
        assert_eq!(cross_line.len(), 1);
        assert_eq!(&text[cross_line[0].0..cross_line[0].1], "Café\nThird line");

        let long_query = "a".repeat(80);
        let long_haystack = format!("prefix {} middle {} suffix", "A".repeat(80), "a".repeat(80));
        let long_hits = find_matches(&long_haystack, &long_query);
        assert_eq!(long_hits.len(), 2);
        assert_eq!(long_hits[0].1 - long_hits[0].0, 80);
        assert_eq!(long_hits[1].1 - long_hits[1].0, 80);
    }
}
