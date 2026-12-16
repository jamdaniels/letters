//! Unicode-aware text statistics.

/// Counts whitespace-delimited words in `text` using Unicode `White_Space` semantics.
pub fn word_count(text: &str) -> usize {
    let mut words = 0usize;
    let mut in_word = false;
    for ch in text.chars() {
        if ch.is_whitespace() {
            in_word = false;
        } else if !in_word {
            words += 1;
            in_word = true;
        }
    }
    words
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_and_whitespace() {
        assert_eq!(word_count(""), 0);
        assert_eq!(word_count("   \t\n\r\n  "), 0);
        assert_eq!(word_count("\u{00A0}\u{2003}\u{3000}"), 0);
    }

    #[test]
    fn ascii_and_multiline() {
        assert_eq!(word_count("Hello, world!\nSecond\tline   here."), 5);
    }

    #[test]
    fn unicode_accents_cjk_and_emoji() {
        // Precomposed + decomposed accents, CJK, NBSP and a compound emoji: 5 words.
        assert_eq!(word_count("café\u{00A0}naïve こんにちは 👋🏽 e\u{0301}"), 5);
    }
}
