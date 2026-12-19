using System.Runtime.InteropServices;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Windows.Foundation;
using Windows.Graphics;

namespace Letters;

/// <summary>
/// The app's own minimize / maximize / close buttons, inset from the window edge like the menu button (Windows can only
/// draw its own flush in the corner). They are ordinary buttons; the maximize one is also registered with Windows as the
/// maximize area, which is what makes Snap layouts appear on hover.
/// </summary>
public sealed partial class MainWindow
{
    private const uint WmSysCommand = 0x0112;
    private const nint ScClose = 0xF060;

    private InputNonClientPointerSource _nonClient = null!; // assigned by InitCaptionButtons from the constructor
    private NonClientRegionKind? _pressedRegion;
    private bool _isActive;
    private bool _isDialogOpen;
    private bool _glyphMaximized;
    private RectInt32? _minRegion;
    private RectInt32? _maxRegion;
    private RectInt32? _closeRegion;

    [LibraryImport("user32.dll", EntryPoint = "PostMessageW")]
    private static partial int PostMessage(nint hwnd, uint message, nint wParam, nint lParam);

    private void InitCaptionButtons()
    {
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Collapsed; // hides the system buttons
        _nonClient = InputNonClientPointerSource.GetForWindowId(AppWindow.Id);
        _nonClient.PointerPressed += (_, e) => _pressedRegion = e.RegionKind;
        _nonClient.PointerReleased += (_, e) => OnRegionReleased(e.RegionKind);
        CaptionButtons.SizeChanged += (_, _) => UpdateCaptionRegions();
        RootGrid.SizeChanged += (_, _) => UpdateCaptionRegions();
        Activated += (_, e) =>
        {
            _isActive = e.WindowActivationState != WindowActivationState.Deactivated;
            CaptionButtons.Opacity = _isActive ? 1 : 0.5;
            UpdateCaptionRegions();
        };
    }

    private void SetDialogOpen(bool isOpen)
    {
        _isDialogOpen = isOpen;
        UpdateCaptionRegions();
    }

    /// <summary>An open dialog covers the buttons, so then (and only then) clicks are taken from the regions.</summary>
    private void OnRegionReleased(NonClientRegionKind kind)
    {
        var isClick = _pressedRegion == kind;
        _pressedRegion = null;
        if (!isClick || !_isDialogOpen)
        {
            return;
        }

        switch (kind)
        {
            case NonClientRegionKind.Minimize:
                Minimize();
                break;
            case NonClientRegionKind.Maximize:
                ToggleMaximize();
                break;
            case NonClientRegionKind.Close:
                RequestClose();
                break;
        }
    }

    private void OnMinimizeClick(object sender, RoutedEventArgs e) => Minimize();

    private void OnMaximizeClick(object sender, RoutedEventArgs e) => ToggleMaximize();

    private void OnCloseClick(object sender, RoutedEventArgs e) => RequestClose();

    private void Minimize() => Overlapped(AppWindow)?.Minimize();

    private void ToggleMaximize()
    {
        if (Overlapped(AppWindow) is not { } presenter)
        {
            return;
        }

        if (presenter.State == OverlappedPresenterState.Maximized)
        {
            presenter.Restore();
        }
        else
        {
            presenter.Maximize();
        }
    }

    // The same request the system button sends, so AppWindow.Closing runs (Window.Close() skips it) and it works
    // with a dialog open.
    private void RequestClose() => PostMessage(_hwnd, WmSysCommand, ScClose, 0);

    /// <summary>
    /// Tells Windows where the buttons are. Maximize only while the window is active: Windows swallows the click that
    /// activates a window when it lands on that region.
    /// </summary>
    private void UpdateCaptionRegions()
    {
        if (RootGrid.XamlRoot is null || CaptionButtons.ActualWidth == 0)
        {
            return;
        }

        var scale = RootGrid.XamlRoot.RasterizationScale; // regions are in physical pixels
        SetRegion(NonClientRegionKind.Minimize, MinimizeButton, _isDialogOpen, scale, ref _minRegion);
        SetRegion(NonClientRegionKind.Maximize, MaximizeButton, _isActive || _isDialogOpen, scale, ref _maxRegion);
        SetRegion(NonClientRegionKind.Close, CloseButton, _isDialogOpen, scale, ref _closeRegion);
    }

    private void SetRegion(NonClientRegionKind kind, FrameworkElement button, bool isOn, double scale, ref RectInt32? last)
    {
        if (!isOn)
        {
            if (last is not null)
            {
                _nonClient.ClearRegionRects(kind);
                last = null;
            }

            return;
        }

        var r = button.TransformToVisual(null).TransformBounds(new Rect(0, 0, button.ActualWidth, button.ActualHeight));
        var rect = new RectInt32(
            (int)Math.Round(r.X * scale),
            (int)Math.Round(r.Y * scale),
            (int)Math.Round(r.Width * scale),
            (int)Math.Round(r.Height * scale));
        if (last == rect)
        {
            return;
        }

        last = rect;
        _nonClient.SetRegionRects(kind, [rect]);
    }

    private void UpdateMaximizeGlyph()
    {
        if (_glyphMaximized == _isMaximized)
        {
            return;
        }

        _glyphMaximized = _isMaximized;
        MaximizeGlyph.Glyph = _isMaximized ? "\uE923" : "\uE922";
        AutomationProperties.SetName(MaximizeButton, _isMaximized ? "Restore" : "Maximize");
    }
}
