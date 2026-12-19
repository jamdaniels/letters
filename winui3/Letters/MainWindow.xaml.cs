using System.Runtime.InteropServices;
using Letters.Model;
using Letters.Services;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Windows.Graphics;
using WinRT;

namespace Letters;

/// <summary>Main window: TabView title bar with menu button, editor with find bar, status bar; full-window settings page.</summary>
public sealed partial class MainWindow : Window
{
    private const int DefaultWidthDip = 900;
    private const int DefaultHeightDip = 640;

    // Minimum window size (DIP). Width: menu button 42 + left scroll arrow 44 + two tabs at TabViewItemMinWidth 2 x 100
    // + right scroll arrow 44 + add button 34 + drag strip 40 + window buttons 136 = 540. 580 also leaves the settings cards their full width (they stack below 700, see SettingsView).
    // Height: tab strip 48 + find bar 58 + a few editor lines + status bar 31; the settings page scrolls.
    private const int MinWidthDip = 580;
    private const int MinHeightDip = 300;

    private readonly SessionStore _store = new();
    private readonly AppSettings _settings;
    private readonly DispatcherQueueTimer _saveTimer;
    private readonly IntPtr _hwnd;
    private readonly bool _isPerTabEditor;
    private readonly SessionWindow _windowBounds = new();
    private long _nextTabId;
    private bool _isMaximized;
    private bool _isClosing;

    public MainWindow()
    {
        InitializeComponent();

        _hwnd = Win32Interop.GetWindowFromWindowId(AppWindow.Id);
        _isPerTabEditor = string.Equals(
            Environment.GetEnvironmentVariable("LETTERS_EDITOR"), "pertab", StringComparison.OrdinalIgnoreCase);

        _saveTimer = DispatcherQueue.CreateTimer();
        _saveTimer.Interval = TimeSpan.FromMilliseconds(450);
        _saveTimer.IsRepeating = false;
        _saveTimer.Tick += (_, _) => SaveNow(synchronous: false);

        var session = _store.Load();
        _settings = session.Settings;
        _nextTabId = session.NextTabId;

        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragRegion);
        InitCaptionButtons();
        AppWindow.SetIcon("Assets/AppIcon.ico");
        AppWindow.Title = "Letters";

        if (!_isPerTabEditor)
        {
            _editor = CreateEditor(string.Empty);
            EditorHost.Child = _editor;
        }

        ApplyTheme();
        ApplyStatusBar();
        InitWindowPlacement(session.Window);

        // Tabs go in after the first layout pass: TabView sizes its tab column from the footer's measured width,
        // which is 0 before the first measure, so tabs that overflow at startup would squeeze the drag strip to 0.
        void OnFirstLoaded(object sender, RoutedEventArgs e)
        {
            RootGrid.Loaded -= OnFirstLoaded;
            LoadTabs(session);
            ApplyMinimumSize();
            UpdateCaptionRegions();
            RootGrid.XamlRoot.Changed += (_, _) =>
            {
                UpdateCaptionRegions();
                ApplyMinimumSize();
            };
            RootGrid.ActualThemeChanged += (_, _) => UpdateEditorSelectionBrush();
            FocusEditor();
        }

        RootGrid.Loaded += OnFirstLoaded;
        AppWindow.Changed += OnAppWindowChanged;
        AppWindow.Closing += (_, _) => FlushOnClose();
        Closed += (_, _) => FlushOnClose();
    }

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint hwnd);

    private double WindowScale()
    {
        var dpi = GetDpiForWindow(_hwnd);
        return dpi == 0 ? 1.0 : dpi / 96.0;
    }

    // ---- Window placement -------------------------------------------------

    private void InitWindowPlacement(SessionWindow? saved)
    {
        ApplyMinimumSize();
        var scale = WindowScale();
        var minW = (int)(MinWidthDip * scale);
        var minH = (int)(MinHeightDip * scale);

        RectInt32? rect = null;
        if (saved is not null)
        {
            var candidate = new RectInt32(saved.X, saved.Y, Math.Max(saved.Width, minW), Math.Max(saved.Height, minH));
            var area = DisplayArea.GetFromRect(candidate, DisplayAreaFallback.None);
            if (area is not null && IsTitleStripVisible(candidate, area.WorkArea, scale))
            {
                rect = candidate;
            }
        }

        if (rect is null)
        {
            var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
            var w = Math.Min((int)(DefaultWidthDip * scale), work.Width);
            var h = Math.Min((int)(DefaultHeightDip * scale), work.Height);
            rect = new RectInt32(work.X + ((work.Width - w) / 2), work.Y + ((work.Height - h) / 2), w, h);
        }

        var r = rect.Value;
        AppWindow.MoveAndResize(r);
        _windowBounds.X = r.X;
        _windowBounds.Y = r.Y;
        _windowBounds.Width = r.Width;
        _windowBounds.Height = r.Height;

        if (saved?.Maximized == true && Overlapped(AppWindow) is { } presenter)
        {
            presenter.Maximize();
            _isMaximized = true;
            UpdateMaximizeGlyph();
        }
    }

    /// <summary>True when enough of the window's top strip lies on the work area to grab it.</summary>
    private static bool IsTitleStripVisible(RectInt32 r, RectInt32 work, double scale)
    {
        var visibleWidth = Math.Min(r.X + r.Width, work.X + work.Width) - Math.Max(r.X, work.X);
        var topVisible = r.Y >= work.Y - (int)(8 * scale) && r.Y <= work.Y + work.Height - (int)(40 * scale);
        return visibleWidth >= (int)(120 * scale) && topVisible;
    }

    /// <summary>
    /// The window's OverlappedPresenter. Under Native AOT, CsWinRT hands out AppWindow.Presenter as the base
    /// AppWindowPresenter wrapper, so a plain "is OverlappedPresenter" test is always false there; check Kind and QI.
    /// </summary>
    private static OverlappedPresenter? Overlapped(AppWindow window) =>
        window.Presenter is { Kind: AppWindowPresenterKind.Overlapped } presenter ? presenter.As<OverlappedPresenter>() : null;

    private void ApplyMinimumSize()
    {
        if (Overlapped(AppWindow) is { } presenter)
        {
            var scale = WindowScale();
            presenter.PreferredMinimumWidth = (int)(MinWidthDip * scale);
            presenter.PreferredMinimumHeight = (int)(MinHeightDip * scale);
        }
    }

    private void OnAppWindowChanged(AppWindow sender, AppWindowChangedEventArgs args)
    {
        if (!(args.DidSizeChange || args.DidPositionChange || args.DidPresenterChange))
        {
            return;
        }

        var changed = false;
        if (Overlapped(sender) is { } presenter)
        {
            switch (presenter.State)
            {
                case OverlappedPresenterState.Restored:
                    var pos = sender.Position;
                    var size = sender.Size;
                    if (_isMaximized
                        || _windowBounds.X != pos.X
                        || _windowBounds.Y != pos.Y
                        || _windowBounds.Width != size.Width
                        || _windowBounds.Height != size.Height)
                    {
                        _isMaximized = false;
                        _windowBounds.X = pos.X;
                        _windowBounds.Y = pos.Y;
                        _windowBounds.Width = size.Width;
                        _windowBounds.Height = size.Height;
                        changed = true;
                    }

                    break;
                case OverlappedPresenterState.Maximized:
                    if (!_isMaximized)
                    {
                        _isMaximized = true;
                        changed = true;
                    }

                    break;
                default:
                    return; // minimized: keep the last restored bounds
            }
        }

        UpdateMaximizeGlyph();
        if (changed)
        {
            ScheduleSave();
        }
    }

    // ---- Persistence ------------------------------------------------------

    private void ScheduleSave()
    {
        if (_isClosing)
        {
            return;
        }

        _saveTimer.Stop();
        _saveTimer.Start();
    }

    private void SaveNow(bool synchronous)
    {
        _saveTimer.Stop();
        if (_tabs.Count == 0)
        {
            return; // tabs not loaded yet: never overwrite the session with an empty one
        }

        var snapshot = CreateSnapshot();
        var sequence = _store.NextSequence();
        if (synchronous)
        {
            _store.Save(snapshot, sequence);
        }
        else
        {
            _ = Task.Run(() => _store.Save(snapshot, sequence));
        }
    }

    private SessionData CreateSnapshot()
    {
        if (SyncActiveContent())
        {
            // An edit whose TextChanged has not run yet: refresh what that handler would have.
            UpdateStats();
            if (IsFindOpen)
            {
                RefreshFind(select: false);
            }
        }

        var data = new SessionData
        {
            NextTabId = _nextTabId,
            ActiveTab = _active is null ? 0 : Math.Max(0, _tabs.IndexOf(_active)),
            Settings = new AppSettings
            {
                Theme = _settings.Theme,
                FontSize = _settings.FontSize,
                Spellcheck = _settings.Spellcheck,
                StatusBar = _settings.StatusBar,
            },
            Window = new SessionWindow
            {
                X = _windowBounds.X,
                Y = _windowBounds.Y,
                Width = _windowBounds.Width,
                Height = _windowBounds.Height,
                Maximized = _isMaximized,
            },
        };

        foreach (var tab in _tabs)
        {
            // Clean disk-backed tabs are reloaded from FilePath on startup instead of duplicating their text in JSON.
            var persistContent = tab.FilePath is null || tab.IsDirty ? tab.Content : string.Empty;
            data.Tabs.Add(new SessionTab
            {
                Id = tab.Id,
                Title = tab.Title,
                Content = persistContent,
                FilePath = tab.FilePath,
                Dirty = tab.IsDirty,
                Encoding = (int)tab.Encoding,
                Crlf = tab.IsCrlf,
                FileStamp = tab.FileStamp,
            });
        }

        return data;
    }

    private void FlushOnClose()
    {
        if (_isClosing)
        {
            return;
        }

        _isClosing = true;
        _lineScrollTimer?.Stop();
        _contentSyncTimer?.Stop();
        DisposeWatchers();
        SaveNow(synchronous: true);
    }
}
