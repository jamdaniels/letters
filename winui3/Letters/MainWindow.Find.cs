using Letters.Services;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace Letters;

/// <summary>Inline find bar (Ctrl+F), created lazily on first open.</summary>
public sealed partial class MainWindow
{
    private readonly FindEngine _find = new();
    private FindBarView? _findBar;

    private bool IsFindOpen => _findBar is { Visibility: Visibility.Visible };

    private FindBarView EnsureFindBar()
    {
        if (_findBar is not null)
        {
            return _findBar;
        }

        _findBar = new FindBarView { Visibility = Visibility.Collapsed };
        _findBar.QueryChanged += () => RefreshFind(select: true);
        _findBar.StepRequested += StepFind;
        _findBar.CloseRequested += CloseFind;
        Grid.SetRow(_findBar, 0);
        EditorArea.Children.Insert(0, _findBar);
        return _findBar;
    }

    private void OpenFind()
    {
        var bar = EnsureFindBar();
        SyncActiveContent();
        if (bar.Visibility != Visibility.Visible)
        {
            bar.Visibility = Visibility.Visible;
            var selected = _editor.SelectedText;
            if (selected.Length is > 0 and <= 200 && selected.IndexOfAny(['\r', '\n']) < 0 && selected != bar.Query)
            {
                bar.Query = selected; // QueryChanged refreshes and selects
            }
            else
            {
                RefreshFind(select: true);
            }
        }

        bar.FocusInput();
    }

    private void CloseFind()
    {
        if (_findBar is null)
        {
            return;
        }

        _findBar.Visibility = Visibility.Collapsed;
        _editor.Focus(FocusState.Programmatic);
    }

    /// <summary>Recomputes matches from the caret; optionally selects the active match.</summary>
    private void RefreshFind(bool select)
    {
        if (_findBar is null)
        {
            return;
        }

        if (_activeContentStale && SyncActiveContent())
        {
            UpdateStats();
        }

        _find.Search(_active?.Content ?? string.Empty, _findBar.Query, _editor.SelectionStart);
        _findBar.CounterText = _find.CounterLabel;
        if (select)
        {
            SelectActiveMatch();
        }
    }

    private void StepFind(bool forward)
    {
        if (_activeContentStale || _find.Count == 0)
        {
            RefreshFind(select: true);
            return;
        }

        _find.Step(forward);
        if (_findBar is not null)
        {
            _findBar.CounterText = _find.CounterLabel;
        }

        SelectActiveMatch();
    }

    private void SelectActiveMatch()
    {
        var start = _find.ActiveStart;
        var contentLength = _active?.Content.Length ?? 0;
        if (start < 0 || start + _find.MatchLength > contentLength)
        {
            return;
        }

        _editor.Select(start, _find.MatchLength);
        ScrollIntoView(start);
    }

    /// <summary>Scrolls the editor so the character at <paramref name="index"/> is visible (the editor may be unfocused).</summary>
    private void ScrollIntoView(int index)
    {
        if (GetEditorScrollViewer() is not { } sv)
        {
            return;
        }

        try
        {
            // Both rects share one coordinate space, so the difference is the content-relative position.
            var first = _editor.GetRectFromCharacterIndex(0, false);
            var target = _editor.GetRectFromCharacterIndex(index, false);
            var lineTop = target.Y - first.Y + _editor.Padding.Top;
            var top = sv.VerticalOffset;
            var height = sv.ViewportHeight;
            if (lineTop < top || lineTop + target.Height > top + height)
            {
                sv.ChangeView(null, Math.Max(0, lineTop - (height / 3)), null, disableAnimation: true);
            }
        }
        catch (ArgumentException)
        {
            // Index not laid out yet; selection still applied.
        }
    }

    /// <summary>Esc closes the find bar from anywhere in the editor area (editor, find buttons), not only the find box.</summary>
    private void OnEditorAreaPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Escape && IsFindOpen)
        {
            CloseFind();
            e.Handled = true;
        }
    }
}
