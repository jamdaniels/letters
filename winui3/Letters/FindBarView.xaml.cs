using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.UI.Core;

namespace Letters;

/// <summary>Inline find bar, instantiated lazily on first open to keep startup fast and lean.</summary>
public sealed partial class FindBarView : UserControl
{
    public FindBarView()
    {
        InitializeComponent();
    }

    public event Action? QueryChanged;

    public event Action<bool>? StepRequested;

    public event Action? CloseRequested;

    public string Query
    {
        get => FindBox.Text;
        set => FindBox.Text = value;
    }

    public string CounterText
    {
        get => FindCount.Text;
        set => FindCount.Text = value;
    }

    /// <summary>Focuses and selects the query box now, or once loaded on first open.</summary>
    public void FocusInput()
    {
        if (IsLoaded)
        {
            FindBox.Focus(FocusState.Programmatic);
            FindBox.SelectAll();
            return;
        }

        void OnLoaded(object sender, RoutedEventArgs e)
        {
            Loaded -= OnLoaded;
            FindBox.Focus(FocusState.Programmatic);
            FindBox.SelectAll();
        }

        Loaded += OnLoaded;
    }

    private void OnFindBoxTextChanged(object sender, TextChangedEventArgs e) => QueryChanged?.Invoke();

    private void OnFindBoxPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter:
                var shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
                StepRequested?.Invoke(!shift);
                e.Handled = true;
                break;
            case VirtualKey.Escape:
                CloseRequested?.Invoke();
                e.Handled = true;
                break;
        }
    }

    private void OnFindPrevClick(object sender, RoutedEventArgs e) => StepRequested?.Invoke(false);

    private void OnFindNextClick(object sender, RoutedEventArgs e) => StepRequested?.Invoke(true);

    private void OnFindCloseClick(object sender, RoutedEventArgs e) => CloseRequested?.Invoke();
}
