namespace Letters.Services;

/// <summary>Word count matching native core stats.rs.</summary>
public static class TextStats
{
    /// <summary>Whitespace-delimited words (char.IsWhiteSpace).</summary>
    public static int CountWords(ReadOnlySpan<char> text)
    {
        var words = 0;
        var inWord = false;
        foreach (var ch in text)
        {
            if (char.IsWhiteSpace(ch))
            {
                inWord = false;
            }
            else if (!inWord)
            {
                words++;
                inWord = true;
            }
        }

        return words;
    }

    public static string FormatCount(int words) =>
        $"{words:N0} {(words == 1 ? "word" : "words")}";

    public static string Format(string text) => FormatCount(CountWords(text));
}
