using Letters.Services;
using Microsoft.UI.Xaml.Controls;

namespace Letters.Model;

/// <summary>An open note plus its per-tab view state and the UI items that represent it.</summary>
public sealed class NoteTab(long id, string content)
{
    public const string DefaultTitle = "Untitled";
    private const int MaxTitleLength = 60;
    private static readonly char[] InvalidFileNameChars = Path.GetInvalidFileNameChars();

    private string? _cachedTitle;
    private string? _cachedTitleFilePath;

    public long Id { get; } = id;

    /// <summary>The file's name, or for a note without a file its first line that has text.</summary>
    public string Title => GetTitle();

    /// <summary>Text as the TextBox reports it (line breaks are "\r").</summary>
    public string Content { get; set; } = content;

    public int SelectionStart { get; set; }

    public int SelectionLength { get; set; }

    public double ScrollOffset { get; set; }

    public TabViewItem? TabItem { get; set; }

    internal string? DisplayedTitle { get; set; }

    internal string? DisplayedTip { get; set; }

    internal bool DisplayedDirty { get; set; }

    /// <summary>True when a clean disk-backed tab restored from session has not yet been read from disk.</summary>
    internal bool NeedsDiskLoad { get; set; }

    /// <summary>The linked disk file, or null for a scratch note.</summary>
    public string? FilePath { get; set; }

    /// <summary>True when a disk-backed tab has edits not yet saved to its file.</summary>
    public bool IsDirty { get; set; }

    public TextFileEncoding Encoding { get; set; }

    public bool IsCrlf { get; set; } = true;

    /// <summary>The file's last write time when it was read or saved; a different value means someone else wrote it.</summary>
    public long FileStamp { get; set; }

    /// <summary>Only used in LETTERS_EDITOR=pertab mode.</summary>
    public TextBox? Editor { get; set; }

    private string GetTitle()
    {
        if (FilePath is { } path)
        {
            if (_cachedTitle is not null && ReferenceEquals(_cachedTitleFilePath, path))
            {
                return _cachedTitle;
            }

            _cachedTitleFilePath = path;
            var name = Path.GetFileName(path);
            _cachedTitle = name.Length > 0 ? name : path;
            return _cachedTitle;
        }

        _cachedTitleFilePath = null;
        var line = FirstLineSpan(Content);
        if (line.IsEmpty)
        {
            _cachedTitle = DefaultTitle;
            return DefaultTitle;
        }

        var hasTab = line.IndexOf('\t') >= 0;
        if (!hasTab && _cachedTitle is not null && line.SequenceEqual(_cachedTitle))
        {
            return _cachedTitle;
        }

        var computed = hasTab ? line.ToString().Replace('\t', ' ') : line.ToString();
        _cachedTitle = computed;
        return computed;
    }

    private static ReadOnlySpan<char> FirstLineSpan(string text)
    {
        var rest = text.AsSpan().TrimStart();
        var end = rest.IndexOfAny('\r', '\n');
        var line = (end < 0 ? rest : rest[..end]).TrimEnd();
        if (line.Length > MaxTitleLength)
        {
            var length = char.IsHighSurrogate(line[MaxTitleLength - 1]) ? MaxTitleLength - 1 : MaxTitleLength;
            line = line[..length].TrimEnd();
        }

        return line;
    }

    /// <summary>The title as a file name to suggest when saving.</summary>
    public string SuggestFileName()
    {
        if (FilePath is not null)
        {
            return Title;
        }

        // "Due 12/24?" -> "Due 12 24"
        var parts = Title.Split(InvalidFileNameChars, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var name = string.Join(' ', parts).Trim('.', ' ');
        return name.Length == 0 ? DefaultTitle
            : name.Contains('.') ? name + ".txt" // or "Version 1.2" would count as having the extension ".2"
            : name;
    }

    /// <summary>Converts persisted text to the TextBox's in-memory form ("\r" line breaks).</summary>
    public static string ToEditorNewlines(string text)
    {
        if (!text.Contains('\n'))
        {
            return text;
        }

        return text.Contains('\r')
            ? text.Replace("\r\n", "\r").Replace('\n', '\r')
            : text.Replace('\n', '\r');
    }

    /// <summary>Converts in-memory text to the persisted form ("\n" line breaks).</summary>
    public static string ToFileNewlines(string text)
    {
        if (!text.Contains('\r'))
        {
            return text;
        }

        return text.Contains('\n')
            ? text.Replace("\r\n", "\n").Replace('\r', '\n')
            : text.Replace('\r', '\n');
    }
}
