using System.Runtime.InteropServices;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Letters;

/// <summary>Transparent strip left of the text with the mirrored arrow cursor (line selection, as in Notepad).</summary>
public sealed partial class SelectionMargin : Grid
{
    // The rich edit engine behind every TextBox carries the selection-bar cursor.
    private const string CursorModule = "WinUIEdit.dll";
    private const uint SelectionBarCursorId = 107;

    public SelectionMargin()
    {
        Loaded += OnLoaded;
    }

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        Loaded -= OnLoaded;
        // CreateFromModule resolves an already-loaded module; if WinUIEdit.dll is not loaded yet it falls back to
        // user32 cursor 107 (horizontal resize). Ensure WinUIEdit.dll is loaded before requesting the cursor.
        NativeLibrary.TryLoad(Path.Combine(AppContext.BaseDirectory, CursorModule), out _);
        ProtectedCursor = InputDesktopResourceCursor.CreateFromModule(CursorModule, SelectionBarCursorId);
    }
}
