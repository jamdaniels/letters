using DispatcherQueueTimer = Microsoft.UI.Dispatching.DispatcherQueueTimer;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace Letters;

/// <summary>
/// Selecting whole lines from the strip left of the text, which the TextBox does not offer itself: click selects a line,
/// dragging extends by lines (and scrolls at the edges), Shift+click extends, double-click selects the paragraph.
/// </summary>
public sealed partial class MainWindow
{
    private (int Start, int End) _lineAnchor;
    private double _lineDragY;
    private DispatcherQueueTimer? _lineScrollTimer;

    private void OnLineMarginPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(_editor);
        if (!point.Properties.IsLeftButtonPressed)
        {
            return;
        }

        e.Handled = true;
        SyncActiveContent();
        _editor.Focus(FocusState.Programmatic);
        _lineDragY = point.Position.Y;
        var line = LineAt(_lineDragY);
        if (e.KeyModifiers.HasFlag(VirtualKeyModifiers.Shift))
        {
            _lineAnchor = (_editor.SelectionStart, _editor.SelectionStart);
            ExtendLineSelection();
        }
        else
        {
            _lineAnchor = line;
            _editor.Select(line.Start, line.End - line.Start);
        }

        LineMargin.CapturePointer(e.Pointer);
    }

    private void OnLineMarginPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (LineMargin.PointerCaptures is not { Count: > 0 })
        {
            return;
        }

        _lineDragY = e.GetCurrentPoint(_editor).Position.Y;
        ExtendLineSelection();
        if (_lineDragY >= 0 && _lineDragY <= _editor.ActualHeight)
        {
            _lineScrollTimer?.Stop();
            return;
        }

        if (_lineScrollTimer is null)
        {
            _lineScrollTimer = DispatcherQueue.CreateTimer();
            _lineScrollTimer.Interval = TimeSpan.FromMilliseconds(50);
            _lineScrollTimer.Tick += (_, _) =>
            {
                ScrollEditorBy(_lineDragY < 0 ? -_editor.FontSize : _editor.FontSize);
                ExtendLineSelection();
            };
        }

        // Only start when idle; restarting a running repeating timer on every move stalls auto-scroll.
        if (!_lineScrollTimer.IsRunning)
        {
            _lineScrollTimer.Start();
        }
    }

    private void OnLineMarginPointerReleased(object sender, PointerRoutedEventArgs e) => LineMargin.ReleasePointerCapture(e.Pointer);

    private void OnLineMarginPointerCaptureLost(object sender, PointerRoutedEventArgs e) => _lineScrollTimer?.Stop();

    private void OnLineMarginDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        SyncActiveContent();
        var text = _active?.Content ?? string.Empty;
        var line = LineAt(e.GetPosition(_editor).Y);
        var start = line.Start == 0 ? 0 : text.LastIndexOf('\r', line.Start - 1) + 1;
        var end = text.IndexOf('\r', line.Start);
        end = end < 0 ? text.Length : end + 1;
        _lineAnchor = (start, end);
        _editor.Select(start, end - start);
        e.Handled = true;
    }

    /// <summary>The strip lies over the editor, so hand the wheel on to it.</summary>
    private void OnLineMarginPointerWheelChanged(object sender, PointerRoutedEventArgs e)
    {
        ScrollEditorBy(-e.GetCurrentPoint(LineMargin).Properties.MouseWheelDelta);
        e.Handled = true;
    }

    private void OnLineMarginRightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        _editor.ContextFlyout?.ShowAt(_editor, new FlyoutShowOptions { Position = e.GetPosition(_editor) });
        e.Handled = true;
    }

    private void ScrollEditorBy(double delta)
    {
        if (GetEditorScrollViewer() is { } sv)
        {
            sv.ChangeView(null, Math.Clamp(sv.VerticalOffset + delta, 0, sv.ScrollableHeight), null, disableAnimation: true);
        }
    }

    private void ExtendLineSelection()
    {
        var line = LineAt(_lineDragY);
        var start = Math.Min(_lineAnchor.Start, line.Start);
        var length = Math.Max(_lineAnchor.End, line.End) - start;
        if (_editor.SelectionStart != start || _editor.SelectionLength != length)
        {
            _editor.Select(start, length);
        }
    }

    /// <summary>
    /// The visual (wrapped) line at a vertical position in the editor, as [start, end) including its line break.
    /// Character positions only grow downwards, so two binary searches find its ends.
    /// </summary>
    private (int Start, int End) LineAt(double y)
    {
        var length = _active?.Content.Length ?? 0;
        if (length == 0)
        {
            return (0, 0);
        }

        try
        {
            var firstY = _editor.GetRectFromCharacterIndex(0, false).Y;
            var offset = GetEditorScrollViewer()?.VerticalOffset ?? 0;
            var target = y + offset - _editor.Padding.Top;

            // Last character whose line starts at or above the target.
            var low = 0;
            var high = length - 1;
            while (low < high)
            {
                var middle = low + ((high - low + 1) / 2);
                if (_editor.GetRectFromCharacterIndex(middle, false).Y - firstY <= target)
                {
                    low = middle;
                }
                else
                {
                    high = middle - 1;
                }
            }

            var index = low;
            var threshold = _editor.GetRectFromCharacterIndex(index, false).Y - firstY - 1;

            // First character on the same visual line (bounded to [0, index]).
            low = 0;
            high = index;
            while (low < high)
            {
                var middle = low + ((high - low + 1) / 2);
                if (_editor.GetRectFromCharacterIndex(middle, false).Y - firstY < threshold)
                {
                    low = middle;
                }
                else
                {
                    high = middle - 1;
                }
            }

            var start = _editor.GetRectFromCharacterIndex(low, false).Y - firstY < threshold ? low + 1 : 0;
            return (start, index + 1);
        }
        catch (ArgumentException)
        {
            return (0, 0);
        }
    }
}
