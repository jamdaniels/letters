namespace Letters.Model;

/// <summary>Root of winui-session.json. Plain DTOs serialized via <see cref="SessionJsonContext"/>; unknown fields (e.g. the old pane_open) are ignored.</summary>
public sealed class SessionData
{
    public const int CurrentVersion = 1;

    public int Version { get; set; } = CurrentVersion;

    public List<SessionTab> Tabs { get; set; } = [];

    public int ActiveTab { get; set; }

    public long NextTabId { get; set; } = 1;

    public AppSettings Settings { get; set; } = new();

    public SessionWindow? Window { get; set; }
}

public sealed class SessionTab
{
    public long Id { get; set; }

    public string Title { get; set; } = NoteTab.DefaultTitle;

    public string Content { get; set; } = string.Empty;

    public string? FilePath { get; set; }

    public bool Dirty { get; set; }

    public int Encoding { get; set; }

    public bool Crlf { get; set; } = true;

    public long FileStamp { get; set; }
}

/// <summary>Restored (non-maximized) window bounds in physical pixels.</summary>
public sealed class SessionWindow
{
    public int X { get; set; }

    public int Y { get; set; }

    public int Width { get; set; }

    public int Height { get; set; }

    public bool Maximized { get; set; }
}
