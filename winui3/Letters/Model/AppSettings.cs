namespace Letters.Model;

/// <summary>User preferences persisted in the session file (snake_case JSON).</summary>
public sealed class AppSettings
{
    public const int DefaultFontSize = 15;
    public const int MinFontSize = 12;
    public const int MaxFontSize = 28;

    public const string ThemeAuto = "auto";
    public const string ThemeDark = "dark";
    public const string ThemeLight = "light";

    public string Theme { get; set; } = ThemeAuto;

    public int FontSize { get; set; } = DefaultFontSize;

    public bool Spellcheck { get; set; } = true;

    /// <summary>Shows the bottom status bar (word count). Missing in older files: true.</summary>
    public bool StatusBar { get; set; } = true;

    /// <summary>Clamps like the native core: &lt;= 0 resets to 15, else clamps to 12..28.</summary>
    public static int ClampFontSize(int size) =>
        size <= 0 ? DefaultFontSize : Math.Clamp(size, MinFontSize, MaxFontSize);

    public static int ClampFontSize(double size) =>
        double.IsFinite(size) ? ClampFontSize((int)Math.Round(size)) : DefaultFontSize;

    public void Normalize()
    {
        FontSize = ClampFontSize(FontSize);
        Theme = (Theme ?? string.Empty).Trim().ToLowerInvariant() switch
        {
            ThemeDark => ThemeDark,
            ThemeLight => ThemeLight,
            _ => ThemeAuto,
        };
    }
}
