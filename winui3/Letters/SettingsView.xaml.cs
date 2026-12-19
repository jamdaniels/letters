using Letters.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace Letters;

/// <summary>
/// Full-window settings page: theme, font size, spell check. Writes into the shared <see cref="AppSettings"/> and
/// raises <see cref="Changed"/>; <see cref="BackRequested"/> asks the window to return to the editor.
/// </summary>
public sealed partial class SettingsView : UserControl
{
    private readonly AppSettings _settings;
    private bool _isSyncing;

    public SettingsView(AppSettings settings)
    {
        _settings = settings;
        InitializeComponent();
        Sync();
    }

    /// <summary>Raised after the user changes a setting (the settings object is already updated).</summary>
    public event Action? Changed;

    /// <summary>Raised by the back button or the mouse back button.</summary>
    public event Action? BackRequested;

    /// <summary>The empty title-bar strip the window uses as its drag region while the page is shown.</summary>
    public UIElement TitleBarDragArea => DragArea;

    /// <summary>True while a control on the page consumes Esc itself (open drop-down).</summary>
    public bool IsDropDownOpen => ThemeCombo.IsDropDownOpen;

    /// <summary>Pushes current settings into the controls without raising <see cref="Changed"/>.</summary>
    public void Sync()
    {
        _isSyncing = true;
        try
        {
            ThemeCombo.SelectedIndex = _settings.Theme switch
            {
                AppSettings.ThemeLight => 1,
                AppSettings.ThemeDark => 2,
                _ => 0,
            };
            FontSizeBox.Value = _settings.FontSize;
            SpellcheckToggle.IsOn = _settings.Spellcheck;
            StatusBarToggle.IsOn = _settings.StatusBar;
        }
        finally
        {
            _isSyncing = false;
        }
    }

    /// <summary>Focuses the back button now, or once the page has loaded (first open).</summary>
    public void FocusBackButton()
    {
        if (IsLoaded)
        {
            BackButton.Focus(FocusState.Programmatic);
            return;
        }

        void OnLoaded(object sender, RoutedEventArgs e)
        {
            Loaded -= OnLoaded;
            BackButton.Focus(FocusState.Programmatic);
        }

        Loaded += OnLoaded;
    }

    private void OnBackClick(object sender, RoutedEventArgs e) => BackRequested?.Invoke();

    private void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (e.GetCurrentPoint(this).Properties.IsXButton1Pressed)
        {
            e.Handled = true;
            BackRequested?.Invoke();
        }
    }

    private void OnThemeComboSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_isSyncing)
        {
            return;
        }

        _settings.Theme = ThemeCombo.SelectedIndex switch
        {
            1 => AppSettings.ThemeLight,
            2 => AppSettings.ThemeDark,
            _ => AppSettings.ThemeAuto,
        };
        Changed?.Invoke();
    }

    private void OnFontSizeBoxValueChanged(NumberBox sender, NumberBoxValueChangedEventArgs args)
    {
        if (_isSyncing)
        {
            return;
        }

        if (!double.IsNaN(args.NewValue))
        {
            var clamped = AppSettings.ClampFontSize(args.NewValue);
            if (clamped != _settings.FontSize)
            {
                _settings.FontSize = clamped;
                Changed?.Invoke();
            }
        }

        if (FontSizeBox.Value != _settings.FontSize)
        {
            _isSyncing = true;
            try
            {
                FontSizeBox.Value = _settings.FontSize;
            }
            finally
            {
                _isSyncing = false;
            }
        }
    }

    private void OnSpellcheckToggled(object sender, RoutedEventArgs e)
    {
        if (_isSyncing)
        {
            return;
        }

        _settings.Spellcheck = SpellcheckToggle.IsOn;
        Changed?.Invoke();
    }

    private void OnStatusBarToggled(object sender, RoutedEventArgs e)
    {
        if (_isSyncing)
        {
            return;
        }

        _settings.StatusBar = StatusBarToggle.IsOn;
        Changed?.Invoke();
    }
}
