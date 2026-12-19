using Letters.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Letters;

/// <summary>Full-window settings page (created on first open) and applying theme / font size / spell check.</summary>
public sealed partial class MainWindow
{
    private SettingsView? _settingsView;
    private string _appliedTheme = string.Empty;

    private bool IsSettingsVisible => _settingsView is { Visibility: Visibility.Visible };

    /// <summary>Hides (does not destroy) the tab strip and editor and shows the settings page in their place.</summary>
    private void ShowSettings()
    {
        if (IsSettingsVisible)
        {
            return;
        }

        if (_active is not null)
        {
            CaptureViewState(_active);
        }

        if (_settingsView is null)
        {
            _settingsView = new SettingsView(_settings);
            _settingsView.Changed += ApplySettings;
            _settingsView.BackRequested += ShowEditor;
            Grid.SetRowSpan(_settingsView, 2);
            RootGrid.Children.Add(_settingsView);
        }
        else
        {
            _settingsView.Sync();
            _settingsView.Visibility = Visibility.Visible;
        }

        TitleBarGrid.Visibility = Visibility.Collapsed;
        EditorArea.Visibility = Visibility.Collapsed;
        SetTitleBar(_settingsView.TitleBarDragArea);
        _settingsView.FocusBackButton();
    }

    /// <summary>Returns from the settings page to the editor with the active tab's caret, selection and scroll.</summary>
    private void ShowEditor()
    {
        if (!IsSettingsVisible)
        {
            return;
        }

        _settingsView!.Visibility = Visibility.Collapsed;
        TitleBarGrid.Visibility = Visibility.Visible;
        EditorArea.Visibility = Visibility.Visible;
        SetTitleBar(DragRegion);
        if (_active is not null)
        {
            RestoreViewState(_active, focusEditor: true);
        }
    }

    /// <summary>Applies <see cref="_settings"/> to the UI after the settings page changed it.</summary>
    private void ApplySettings()
    {
        if (_appliedTheme != _settings.Theme)
        {
            ApplyTheme();
        }

        var fontSize = _settings.FontSize;
        var spellcheck = _settings.Spellcheck;
        ForEachEditor(e =>
        {
            if (e.FontSize != fontSize)
            {
                e.FontSize = fontSize;
                e.Padding = EditorPadding(fontSize);
            }

            if (e.IsSpellCheckEnabled != spellcheck)
            {
                e.IsSpellCheckEnabled = spellcheck;
            }
        });
        ApplyStatusBar();
        ScheduleSave();
    }

    /// <summary>Shows or collapses the status bar; counts are only computed while it is shown, so refresh on show.</summary>
    private void ApplyStatusBar()
    {
        var visibility = _settings.StatusBar ? Visibility.Visible : Visibility.Collapsed;
        if (StatusBar.Visibility != visibility)
        {
            StatusBar.Visibility = visibility;
            UpdateStats();
        }
    }

    private void ApplyTheme()
    {
        _appliedTheme = _settings.Theme;
        RootGrid.RequestedTheme = _settings.Theme switch
        {
            AppSettings.ThemeDark => ElementTheme.Dark,
            AppSettings.ThemeLight => ElementTheme.Light,
            _ => ElementTheme.Default,
        };
    }

    /// <summary>Keyboard font size change (Ctrl+Plus / Ctrl+Minus / Ctrl+0).</summary>
    private void SetFontSize(int size)
    {
        var clamped = AppSettings.ClampFontSize(size);
        if (clamped == _settings.FontSize)
        {
            return;
        }

        _settings.FontSize = clamped;
        _settingsView?.Sync();
        ApplySettings();
    }

    private void ForEachEditor(Action<TextBox> action)
    {
        if (!_isPerTabEditor)
        {
            action(_editor);
            return;
        }

        foreach (var tab in _tabs)
        {
            if (tab.Editor is { } editor)
            {
                action(editor);
            }
        }
    }
}
