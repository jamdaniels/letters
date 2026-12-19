namespace Letters.Services;

/// <summary>Case-insensitive, non-overlapping in-note search (UTF-16 ranges), per native find.rs.</summary>
public sealed class FindEngine
{
    private readonly List<int> _starts = [];

    public string Query { get; private set; } = string.Empty;

    public int MatchLength => Query.Length;

    public int Count => _starts.Count;

    /// <summary>Index of the active match, or -1.</summary>
    public int ActiveIndex { get; private set; } = -1;

    public int ActiveStart => ActiveIndex >= 0 ? _starts[ActiveIndex] : -1;

    public string CounterLabel =>
        Query.Length == 0 ? string.Empty
        : _starts.Count == 0 ? "0 matches"
        : $"{ActiveIndex + 1} / {_starts.Count}";

    /// <summary>Recomputes matches; activates the first match at/after <paramref name="caret"/> (wrapping).</summary>
    public void Search(string text, string query, int caret)
    {
        Query = query;
        _starts.Clear();
        ActiveIndex = -1;
        if (query.Length == 0 || text.Length < query.Length)
        {
            return;
        }

        var span = text.AsSpan();
        var querySpan = query.AsSpan();
        var offset = 0;
        while (offset <= span.Length - querySpan.Length)
        {
            var hit = span[offset..].IndexOf(querySpan, StringComparison.OrdinalIgnoreCase);
            if (hit < 0)
            {
                break;
            }

            var absolute = offset + hit;
            _starts.Add(absolute);
            offset = absolute + querySpan.Length;
        }

        if (_starts.Count > 0)
        {
            var index = _starts.BinarySearch(caret);
            if (index < 0)
            {
                index = ~index;
            }

            ActiveIndex = index < _starts.Count ? index : 0;
        }
    }

    /// <summary>Steps the active match forward/backward with wrap-around.</summary>
    public void Step(bool forward)
    {
        var count = _starts.Count;
        if (count == 0)
        {
            return;
        }

        ActiveIndex = ActiveIndex < 0
            ? (forward ? 0 : count - 1)
            : forward ? (ActiveIndex + 1) % count : (ActiveIndex + count - 1) % count;
    }
}
