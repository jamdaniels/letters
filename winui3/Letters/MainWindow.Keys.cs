using Letters.Model;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.UI.Core;

namespace Letters;

/// <summary>Window-wide shortcuts, handled on the tunneling PreviewKeyDown so they win over the focused TextBox / TabView.</summary>
public sealed partial class MainWindow
{
    private const VirtualKey OemPlus = (VirtualKey)187;
    private const VirtualKey OemComma = (VirtualKey)188;
    private const VirtualKey OemMinus = (VirtualKey)189;

    private static bool IsKeyDown(VirtualKey key) =>
        InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private void OnRootPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (_isDialogOpen)
        {
            return;
        }

        var isCtrl = IsKeyDown(VirtualKey.Control);
        var isAlt = IsKeyDown(VirtualKey.Menu);

        // Settings page: Esc or Alt+Left goes back (an open drop-down keeps its own Esc).
        if (IsSettingsVisible
            && ((e.Key == VirtualKey.Escape && !isCtrl && !isAlt && !_settingsView!.IsDropDownOpen)
                || (e.Key == VirtualKey.Left && isAlt && !isCtrl)))
        {
            ShowEditor();
            e.Handled = true;
            return;
        }

        // Ctrl only; Ctrl+Alt is AltGr on many layouts and must reach the editor.
        if (!isCtrl || isAlt)
        {
            return;
        }

        var key = e.Key;
        switch (key)
        {
            case OemComma:
                ShowSettings();
                break;
            case OemPlus or VirtualKey.Add:
                SetFontSize(_settings.FontSize + 1);
                break;
            case OemMinus or VirtualKey.Subtract:
                SetFontSize(_settings.FontSize - 1);
                break;
            case VirtualKey.Number0 or VirtualKey.NumberPad0:
                SetFontSize(AppSettings.DefaultFontSize);
                break;
            default:
                // Tab / editor shortcuts do nothing while the settings page is shown.
                if (IsSettingsVisible || !HandleEditorShortcut(key))
                {
                    return;
                }

                break;
        }

        e.Handled = true;
    }

    private bool HandleEditorShortcut(VirtualKey key)
    {
        switch (key)
        {
            case VirtualKey.T or VirtualKey.N:
                NewTab();
                break;
            case VirtualKey.W:
                CloseTab(_active);
                break;
            case VirtualKey.Tab:
                CycleTab(IsKeyDown(VirtualKey.Shift) ? -1 : 1);
                break;
            case VirtualKey.O:
                OpenFile();
                break;
            case VirtualKey.S:
                SaveFile(saveAs: IsKeyDown(VirtualKey.Shift));
                break;
            case VirtualKey.F:
                OpenFind();
                break;
            case >= VirtualKey.Number1 and <= VirtualKey.Number8:
                SelectTabAt(key - VirtualKey.Number1);
                break;
            case >= VirtualKey.NumberPad1 and <= VirtualKey.NumberPad8:
                SelectTabAt(key - VirtualKey.NumberPad1);
                break;
            case VirtualKey.Number9 or VirtualKey.NumberPad9:
                SelectTabAt(_tabs.Count - 1);
                break;
            default:
                return false;
        }

        return true;
    }
}
