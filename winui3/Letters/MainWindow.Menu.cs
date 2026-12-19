using System.Reflection;
using Letters.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace Letters;

/// <summary>The app menu behind the title-bar button. Built on first open so it costs nothing at startup.</summary>
public sealed partial class MainWindow
{
    private MenuFlyout? _menu;
    private Action? _updateMenu;

    private void OnMenuButtonClick(object sender, RoutedEventArgs e)
    {
        _menu ??= CreateMenu();
        _updateMenu?.Invoke();
        _menu.ShowAt(MenuButton, new FlyoutShowOptions { Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft });
    }

    private MenuFlyout CreateMenu()
    {
        // The shortcuts are display text only: OnRootPreviewKeyDown and the TextBox handle the keys.
        var undo = Item("MenuUndo", "Undo", "Ctrl+Z", () => EditorCommand(e => e.Undo()));
        var redo = Item("MenuRedo", "Redo", "Ctrl+Y", () => EditorCommand(e => e.Redo()));
        var cut = Item("MenuCut", "Cut", "Ctrl+X", () => EditorCommand(e => e.CutSelectionToClipboard()));
        var copy = Item("MenuCopy", "Copy", "Ctrl+C", () => EditorCommand(e => e.CopySelectionToClipboard()));
        var paste = Item("MenuPaste", "Paste", "Ctrl+V", () => EditorCommand(e => e.PasteFromClipboard()));
        var edit = new MenuFlyoutSubItem { Text = "Edit" };
        AutomationProperties.SetAutomationId(edit, "MenuEdit");
        AddAll(
            edit.Items,
            undo,
            redo,
            new MenuFlyoutSeparator(),
            cut,
            copy,
            paste,
            Item("MenuSelectAll", "Select all", "Ctrl+A", () => EditorCommand(e => e.SelectAll())),
            new MenuFlyoutSeparator(),
            Item("MenuFind", "Find", "Ctrl+F", OpenFind));

        var statusBar = new ToggleMenuFlyoutItem { Text = "Status bar" };
        AutomationProperties.SetAutomationId(statusBar, "MenuStatusBar");
        // Not Click: a screen reader toggles the item without raising it.
        statusBar.RegisterPropertyChangedCallback(ToggleMenuFlyoutItem.IsCheckedProperty, (_, _) =>
        {
            if (_settings.StatusBar != statusBar.IsChecked)
            {
                _settings.StatusBar = statusBar.IsChecked;
                _settingsView?.Sync();
                ApplyStatusBar();
                ScheduleSave();
            }
        });
        var view = new MenuFlyoutSubItem { Text = "View" };
        AutomationProperties.SetAutomationId(view, "MenuView");
        AddAll(
            view.Items,
            Item("MenuZoomIn", "Zoom in", "Ctrl+Plus", () => SetFontSize(_settings.FontSize + 1)),
            Item("MenuZoomOut", "Zoom out", "Ctrl+Minus", () => SetFontSize(_settings.FontSize - 1)),
            Item("MenuResetZoom", "Reset zoom", "Ctrl+0", () => SetFontSize(AppSettings.DefaultFontSize)),
            new MenuFlyoutSeparator(),
            statusBar);

        var menu = new MenuFlyout();
        AddAll(
            menu.Items,
            Item("MenuNewTab", "New tab", "Ctrl+T", NewTab),
            Item("MenuOpen", "Open...", "Ctrl+O", OpenFile),
            Item("MenuSave", "Save", "Ctrl+S", () => SaveFile(saveAs: false)),
            Item("MenuSaveAs", "Save as...", "Ctrl+Shift+S", () => SaveFile(saveAs: true)),
            Item("MenuCloseTab", "Close tab", "Ctrl+W", () => CloseTab(_active)),
            new MenuFlyoutSeparator(),
            edit,
            view,
            new MenuFlyoutSeparator(),
            Item("MenuSettings", "Settings", "Ctrl+,", ShowSettings),
            Item("MenuAbout", "About Letters", null, ShowAbout));

        _updateMenu = () =>
        {
            undo.IsEnabled = _editor.CanUndo;
            redo.IsEnabled = _editor.CanRedo;
            cut.IsEnabled = copy.IsEnabled = _editor.SelectionLength > 0;
            paste.IsEnabled = _editor.CanPasteClipboardContent;
            statusBar.IsChecked = _settings.StatusBar;
        };
        return menu;
    }

    private static void AddAll(IList<MenuFlyoutItemBase> items, params ReadOnlySpan<MenuFlyoutItemBase> added)
    {
        foreach (var item in added)
        {
            items.Add(item);
        }
    }

    /// <summary>Runs <paramref name="action"/> after the menu has closed and handed focus back.</summary>
    private MenuFlyoutItem Item(string automationId, string text, string? shortcut, Action action)
    {
        var item = new MenuFlyoutItem { Text = text };
        AutomationProperties.SetAutomationId(item, automationId);
        if (shortcut is not null)
        {
            item.KeyboardAcceleratorTextOverride = shortcut;
        }

        item.Click += (_, _) => DispatcherQueue.TryEnqueue(() => action());
        return item;
    }

    private void EditorCommand(Action<TextBox> command)
    {
        _editor.Focus(FocusState.Programmatic);
        command(_editor);
    }

    private void ShowAbout() => RunFileCommand(async () =>
    {
        // InformationalVersion is "<version>+<build date>", see Letters.csproj.
        var info = typeof(MainWindow).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? string.Empty;
        var parts = info.Split('+', 2);
        var details = new TextBlock
        {
            Text = $"Version {parts[0]}\nBuilt {(parts.Length > 1 ? parts[1] : "unknown")}",
            IsTextSelectionEnabled = true,
        };
        AutomationProperties.SetAutomationId(details, "AboutDetails");
        await ShowDialogAsync("Letters", details, close: "Close");
    });
}
