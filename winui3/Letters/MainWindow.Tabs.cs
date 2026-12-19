using Letters.Model;
using Letters.Services;
using DispatcherQueuePriority = Microsoft.UI.Dispatching.DispatcherQueuePriority;
using DispatcherQueueTimer = Microsoft.UI.Dispatching.DispatcherQueueTimer;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation.Collections;
using WinRT;

namespace Letters;

/// <summary>Tab model, TabView sync, editor swapping and per-tab view state.</summary>
public sealed partial class MainWindow
{
    private const double EditorInset = 32;
    private const int LargeNoteThreshold = 32_768;

    private readonly List<NoteTab> _tabs = [];
    private NoteTab? _active;
    private TextBox _editor = null!; // assigned in the constructor (shared) or by the first ActivateTab (per-tab)
    private TextBox? _scrollViewerOwner;
    private ScrollViewer? _editorScrollViewer;
    private bool _isSyncing;
    private bool _bringTabQueued;
    private bool _activeContentStale;
    private bool _awaitingProgrammaticTextChanged;
    private long _viewRestoreToken;
    private int _lastWordCount = -1;
    private DispatcherQueueTimer? _contentSyncTimer;
    private ListView? _tabListView;
    private PointerEventHandler? _tabPointerPressedHandler;
    private PointerEventHandler? _tabPointerReleasedHandler;

    private void LoadTabs(SessionData session)
    {
        _isSyncing = true;
        try
        {
            foreach (var saved in session.Tabs)
            {
                var hasFile = !string.IsNullOrEmpty(saved.FilePath);
                var needsDiskLoad = hasFile && !saved.Dirty && saved.Content.Length == 0;
                var tab = new NoteTab(saved.Id, needsDiskLoad ? string.Empty : NoteTab.ToEditorNewlines(saved.Content));
                if (hasFile)
                {
                    tab.FilePath = saved.FilePath;
                    tab.IsDirty = saved.Dirty;
                    tab.Encoding = Enum.IsDefined((TextFileEncoding)saved.Encoding) ? (TextFileEncoding)saved.Encoding : TextFileEncoding.Utf8;
                    tab.IsCrlf = saved.Crlf;
                    tab.FileStamp = saved.FileStamp;
                    tab.NeedsDiskLoad = needsDiskLoad;
                }

                AddTabCore(tab, _tabs.Count);
            }
        }
        finally
        {
            _isSyncing = false;
        }

        ActivateTab(_tabs[session.ActiveTab]);
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, UpdateWatchers);
    }

    /// <summary>Loads a clean disk-backed tab's content on first activation so inactive files cost zero startup RAM.</summary>
    private static void EnsureTabLoaded(NoteTab tab)
    {
        if (!tab.NeedsDiskLoad)
        {
            return;
        }

        tab.NeedsDiskLoad = false;
        if (tab.FilePath is not { Length: > 0 } path)
        {
            return;
        }

        try
        {
            var file = TextFile.Read(path);
            tab.Content = file.Text;
            tab.Encoding = file.Encoding;
            tab.IsCrlf = file.IsCrlf;
            tab.FileStamp = file.Stamp;
        }
        catch (Exception ex)
        {
            // File was missing or unreadable: clear FileStamp so Save warns if the file reappears on disk.
            tab.FileStamp = 0;
            System.Diagnostics.Debug.WriteLine($"Could not reload {path}: {ex.Message}");
        }
    }

    private NoteTab? FindTab(object? item)
    {
        foreach (var tab in _tabs)
        {
            if (ReferenceEquals(tab.TabItem, item))
            {
                return tab;
            }
        }

        return null;
    }

    private void AddTabCore(NoteTab tab, int index)
    {
        _tabPointerPressedHandler ??= OnTabPointerPressed;
        _tabPointerReleasedHandler ??= OnTabPointerReleased;

        var tabItem = new TabViewItem();
        AutomationProperties.SetAutomationId(tabItem, $"Tab_{tab.Id}");
        tabItem.AddHandler(UIElement.PointerPressedEvent, _tabPointerPressedHandler, handledEventsToo: true);
        tabItem.AddHandler(UIElement.PointerReleasedEvent, _tabPointerReleasedHandler, handledEventsToo: true);
        tabItem.SizeChanged += OnTabItemSizeChanged;

        tab.TabItem = tabItem;
        ApplyTitle(tab);
        _tabs.Insert(index, tab);
        Tabs.TabItems.Insert(index, tabItem);
    }

    private void OnTabItemSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (ReferenceEquals(sender, _active?.TabItem))
        {
            BringActiveTabIntoView();
        }
    }

    private void NewTab()
    {
        var tab = new NoteTab(_nextTabId++, string.Empty);
        _isSyncing = true;
        try
        {
            AddTabCore(tab, _tabs.Count);
        }
        finally
        {
            _isSyncing = false;
        }

        ActivateTab(tab, focusEditor: true);
        ScheduleSave();
    }

    /// <summary>Closes a tab, asking first when it holds unsaved edits to a disk file.</summary>
    private void CloseTab(NoteTab? tab)
    {
        SyncActiveContent();
        if (tab is { IsDirty: true })
        {
            ConfirmCloseTab(tab);
        }
        else
        {
            CloseTabCore(tab);
        }
    }

    /// <summary>Closes a tab; selection follows native close_tab (survivors before the active tab).</summary>
    private void CloseTabCore(NoteTab? tab)
    {
        var index = tab is null ? -1 : _tabs.IndexOf(tab);
        if (tab is null || index < 0)
        {
            return;
        }

        var activeIndex = _active is null ? 0 : _tabs.IndexOf(_active);
        var survivorsBefore = index < activeIndex ? activeIndex - 1 : activeIndex;

        _isSyncing = true;
        try
        {
            _tabs.RemoveAt(index);
            _renames.Remove(tab);
            if (tab.TabItem is { } item)
            {
                item.SizeChanged -= OnTabItemSizeChanged;
                if (_tabPointerPressedHandler is not null)
                {
                    item.RemoveHandler(UIElement.PointerPressedEvent, _tabPointerPressedHandler);
                }

                if (_tabPointerReleasedHandler is not null)
                {
                    item.RemoveHandler(UIElement.PointerReleasedEvent, _tabPointerReleasedHandler);
                }

                Tabs.TabItems.Remove(item);
                item.Header = null;
                tab.TabItem = null;
            }

            if (tab.Editor is { } perTabEditor)
            {
                perTabEditor.TextChanged -= OnEditorTextChanged;
                if (ReferenceEquals(_scrollViewerOwner, perTabEditor))
                {
                    _scrollViewerOwner = null;
                    _editorScrollViewer = null;
                }

                tab.Editor = null;
            }

            if (_tabs.Count == 0)
            {
                AddTabCore(new NoteTab(_nextTabId++, string.Empty), 0);
            }
        }
        finally
        {
            _isSyncing = false;
        }

        if (ReferenceEquals(tab, _active))
        {
            _active = null; // discard: its view state is gone with it
        }

        ActivateTab(_tabs[Math.Min(survivorsBefore, _tabs.Count - 1)], focusEditor: true);
        UpdateWatchers();
        ScheduleSave();
    }

    private void SelectTabAt(int index)
    {
        if (index >= 0 && index < _tabs.Count)
        {
            ActivateTab(_tabs[index], focusEditor: true);
        }
    }

    private void CycleTab(int delta)
    {
        var current = _active is null ? 0 : _tabs.IndexOf(_active);
        SelectTabAt((current + delta + _tabs.Count) % _tabs.Count);
    }

    /// <summary>Makes <paramref name="tab"/> active: stores outgoing view state, loads the incoming one.</summary>
    private void ActivateTab(NoteTab tab, bool focusEditor = false)
    {
        if (!ReferenceEquals(_active, tab))
        {
            if (_active is not null)
            {
                CaptureViewState(_active);
            }

            EnsureTabLoaded(tab);
            _active = tab;
            _activeContentStale = false;
            _awaitingProgrammaticTextChanged = false;
            _contentSyncTimer?.Stop();
            if (_isPerTabEditor)
            {
                tab.Editor ??= CreateEditor(tab.Content);
                _editor = tab.Editor;
                EditorHost.Child = _editor;
            }
            else
            {
                _awaitingProgrammaticTextChanged = true;
                _editor.Text = tab.Content;
            }

            RestoreViewState(tab, focusEditor);
            UpdateStats();
            if (IsFindOpen)
            {
                RefreshFind(select: false);
            }

            ScheduleSave();
        }
        else if (focusEditor)
        {
            FocusEditor();
        }

        SyncSelection();
    }

    private void SyncSelection()
    {
        if (_active is null)
        {
            return;
        }

        _isSyncing = true;
        try
        {
            Tabs.SelectedItem = _active.TabItem;
        }
        finally
        {
            _isSyncing = false;
        }

        BringActiveTabIntoView();
    }

    /// <summary>
    /// With overflowing tabs, scrolls the active tab into the visible part of the strip (after layout). Called on
    /// selection and whenever the strip or the active tab changes size (startup, window resize, scroll arrows appearing).
    /// </summary>
    private void BringActiveTabIntoView()
    {
        if (_bringTabQueued)
        {
            return;
        }

        _bringTabQueued = true;
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            _bringTabQueued = false;
            if (_isClosing || _active?.TabItem is not { } item)
            {
                return;
            }

            // ListView.ScrollIntoView also reaches tabs the strip's virtualizing panel has not realized yet.
            _tabListView ??= FindTabListView(Tabs);
            _tabListView?.ScrollIntoView(item);
        });
    }

    /// <summary>The TabView's "TabListView" template part (re-wrapped via QI: under Native AOT it surfaces as a base type).</summary>
    private static ListView? FindTabListView(DependencyObject root)
    {
        var count = VisualTreeHelper.GetChildrenCount(root);
        for (var i = 0; i < count; i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is FrameworkElement { Name: "TabListView" } part)
            {
                return part.As<ListView>();
            }

            if (FindTabListView(child) is { } nested)
            {
                return nested;
            }
        }

        return null;
    }

    private void CaptureViewState(NoteTab tab)
    {
        SyncActiveContent();
        tab.SelectionStart = _editor.SelectionStart;
        tab.SelectionLength = _editor.SelectionLength;
        tab.ScrollOffset = GetEditorScrollViewer()?.VerticalOffset ?? 0;
    }

    /// <summary>
    /// Restores caret / selection now, then (after layout) focus and the scroll offset. Focusing the TextBox scrolls
    /// the caret into view, so focus goes first and the offset is applied after it, then re-applied once if the focus
    /// scroll landed later. Every step is dropped when another tab (or the settings page) took over meanwhile.
    /// </summary>
    private void RestoreViewState(NoteTab tab, bool focusEditor)
    {
        var length = tab.Content.Length;
        var start = Math.Clamp(tab.SelectionStart, 0, length);
        _editor.Select(start, Math.Clamp(tab.SelectionLength, 0, length - start));

        var tabId = tab.Id;
        var token = ++_viewRestoreToken;
        var offset = tab.ScrollOffset;
        bool IsCurrent() => !_isClosing && token == _viewRestoreToken && _active?.Id == tabId && !IsSettingsVisible;

        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            if (!IsCurrent())
            {
                return;
            }

            if (focusEditor && !_isDialogOpen)
            {
                _editor.Focus(FocusState.Programmatic);
            }

            ScrollEditorTo(offset, IsCurrent);
        });
    }

    /// <summary>
    /// Applies <paramref name="offset"/> on every rendered frame until it has held for a few frames. A freshly assigned
    /// text is laid out over several frames (the extent is too small for the offset at first) and focusing scrolls the
    /// caret into view, so a single ChangeView is not enough. Gives up after a short time or when the view changed hands.
    /// </summary>
    private void ScrollEditorTo(double offset, Func<bool> isCurrent)
    {
        const int SettledFrames = 6;
        const long TimeoutMs = 1000;
        var started = Environment.TickCount64;
        var settled = 0;
        var lastExtent = -1.0;
        var extentStableFrames = 0;
        ScrollViewer? sv = null;

        void OnRendering(object? sender, object e)
        {
            if (!isCurrent() || Environment.TickCount64 - started > TimeoutMs)
            {
                CompositionTarget.Rendering -= OnRendering;
                return;
            }

            sv ??= GetEditorScrollViewer();
            if (sv is null)
            {
                return;
            }

            var extent = sv.ExtentHeight;
            if (Math.Abs(extent - lastExtent) <= 0.5)
            {
                extentStableFrames++;
            }
            else
            {
                lastExtent = extent;
                extentStableFrames = 0;
            }

            // Once layout extent has stabilized, clamp to ScrollableHeight so an offset past the end settles immediately.
            var target = extentStableFrames >= 3 ? Math.Min(offset, sv.ScrollableHeight) : offset;
            if (Math.Abs(sv.VerticalOffset - target) <= 0.5)
            {
                if (++settled >= SettledFrames)
                {
                    CompositionTarget.Rendering -= OnRendering;
                }
            }
            else
            {
                settled = 0;
                sv.ChangeView(null, target, null, disableAnimation: true);
            }
        }

        CompositionTarget.Rendering += OnRendering;
    }

    private void FocusEditor()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_isClosing && !_isDialogOpen && !IsSettingsVisible)
            {
                _editor.Focus(FocusState.Programmatic);
            }
        });
    }

    /// <summary>
    /// Same visible gap above and left of the text. The line box starts above the capitals by the font's ascent minus
    /// its cap height (0.38 em in Segoe UI), so that part is taken off the top padding.
    /// </summary>
    private static Thickness EditorPadding(double fontSize) =>
        new(EditorInset, Math.Round(EditorInset - (0.38 * fontSize)), EditorInset, 24);

    private TextBox CreateEditor(string text)
    {
        var editor = new TextBox
        {
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            PlaceholderText = "Start writing...",
            Padding = EditorPadding(_settings.FontSize),
            FontSize = _settings.FontSize,
            IsSpellCheckEnabled = _settings.Spellcheck,
            Text = text,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        ScrollViewer.SetVerticalScrollBarVisibility(editor, ScrollBarVisibility.Auto);
        AutomationProperties.SetAutomationId(editor, "Editor");
        AutomationProperties.SetName(editor, "Note text");
        if (SelectionBrush() is { } brush)
        {
            editor.SelectionHighlightColorWhenNotFocused = brush;
        }

        editor.TextChanged += OnEditorTextChanged;
        return editor;
    }

    private void UpdateEditorSelectionBrush()
    {
        if (SelectionBrush() is not { } brush)
        {
            return;
        }

        ForEachEditor(e => e.SelectionHighlightColorWhenNotFocused = brush);
    }

    private static SolidColorBrush? SelectionBrush()
    {
        var resources = Application.Current.Resources;
        if (resources.TryGetValue("TextControlSelectionHighlightColor", out var value) && value is SolidColorBrush brush)
        {
            return brush;
        }

        return resources.TryGetValue("SystemAccentColor", out var accent) && accent is Windows.UI.Color color
            ? new SolidColorBrush(color)
            : null;
    }

    private ScrollViewer? GetEditorScrollViewer()
    {
        if (_editor is null)
        {
            return null;
        }

        if (ReferenceEquals(_scrollViewerOwner, _editor) && _editorScrollViewer is not null)
        {
            return _editorScrollViewer;
        }

        if (FindScrollViewer(_editor) is { } sv)
        {
            _scrollViewerOwner = _editor;
            _editorScrollViewer = sv;
            return sv;
        }

        return null;
    }

    private static ScrollViewer? FindScrollViewer(DependencyObject root)
    {
        var count = VisualTreeHelper.GetChildrenCount(root);
        for (var i = 0; i < count; i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is ScrollViewer sv)
            {
                return sv;
            }

            // Native AOT: CsWinRT may wrap a template part as its nearest known base type (the TextBox's
            // "ContentElement" ScrollViewer surfaces as ContentControl), so the type test above fails. Re-wrap via QI.
            if (child is FrameworkElement { Name: "ContentElement" } part)
            {
                return part.As<ScrollViewer>();
            }

            if (FindScrollViewer(child) is { } nested)
            {
                return nested;
            }
        }

        return null;
    }

    private void OnEditorTextChanged(object sender, TextChangedEventArgs e)
    {
        if (!ReferenceEquals(sender, _editor) || _active is null)
        {
            return;
        }

        if (_awaitingProgrammaticTextChanged)
        {
            _awaitingProgrammaticTextChanged = false;
            if (!SyncActiveContent())
            {
                return;
            }

            UpdateStats();
            if (IsFindOpen)
            {
                RefreshFind(select: false);
            }

            ScheduleSave();
            return;
        }

        // Large notes: avoid copying megabytes out of WinUIEdit on every keystroke; mark dirty immediately and pull once typing pauses.
        if (_active.Content.Length > LargeNoteThreshold)
        {
            _activeContentStale = true;
            if (_active.FilePath is not null && !_active.IsDirty)
            {
                _active.IsDirty = true;
                ApplyTitle(_active);
            }

            ScheduleContentSync();
            ScheduleSave();
            return;
        }

        // Unchanged text means a programmatic swap, or an edit SyncActiveContent already picked up and saved.
        if (!SyncActiveContent())
        {
            return;
        }

        UpdateStats();
        if (IsFindOpen)
        {
            RefreshFind(select: false);
        }

        ScheduleSave();
    }

    /// <summary>
    /// Copies the editor text into the active tab. TextChanged is raised asynchronously, so a keystroke followed at once
    /// by a tab switch, close or snapshot would otherwise be lost. Returns true when the content changed.
    /// </summary>
    private bool SyncActiveContent()
    {
        _activeContentStale = false;
        _contentSyncTimer?.Stop();
        if (_active is null || _editor is null)
        {
            return false;
        }

        var text = _editor.Text;
        if (string.Equals(text, _active.Content, StringComparison.Ordinal))
        {
            return false;
        }

        _active.Content = text;
        _active.IsDirty = _active.FilePath is not null;
        ApplyTitle(_active);

        return true;
    }

    private void ScheduleContentSync()
    {
        if (_isClosing)
        {
            return;
        }

        if (_contentSyncTimer is null)
        {
            _contentSyncTimer = DispatcherQueue.CreateTimer();
            _contentSyncTimer.Interval = TimeSpan.FromMilliseconds(200);
            _contentSyncTimer.IsRepeating = false;
            _contentSyncTimer.Tick += (_, _) =>
            {
                if (_activeContentStale && SyncActiveContent())
                {
                    UpdateStats();
                    if (IsFindOpen)
                    {
                        RefreshFind(select: false);
                    }
                }
            };
        }

        _contentSyncTimer.Stop();
        _contentSyncTimer.Start();
    }

    private void UpdateStats()
    {
        if (!_settings.StatusBar)
        {
            return;
        }

        var words = TextStats.CountWords(_active?.Content ?? string.Empty);
        if (words != _lastWordCount)
        {
            _lastWordCount = words;
            StatsText.Text = TextStats.FormatCount(words);
        }
    }

    // ---- TabView events ------------------------------------------------------

    private void OnAddTabButtonClick(TabView sender, object args) => NewTab();

    private void OnTabsSizeChanged(object sender, SizeChangedEventArgs e) => BringActiveTabIntoView();

    private void OnTabCloseRequested(TabView sender, TabViewTabCloseRequestedEventArgs args) => CloseTab(FindTab(args.Tab));

    private void OnTabSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        // While a dragged tab moves it is briefly out of the list and the TabView selects a neighbour: not a user choice.
        if (!_isSyncing && Tabs.TabItems.Count == _tabs.Count && FindTab(Tabs.SelectedItem) is { } tab && !ReferenceEquals(tab, _active))
        {
            ActivateTab(tab, focusEditor: true);
        }
    }

    /// <summary>Selects on press, like a browser, so a tab that is dragged is the selected one and stays it.</summary>
    private void OnTabPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (e.GetCurrentPoint(null).Properties.IsLeftButtonPressed
            && !IsInCloseButton(e.OriginalSource as DependencyObject, (DependencyObject)sender)
            && FindTab(sender) is { } tab
            && !ReferenceEquals(tab, _active))
        {
            ActivateTab(tab);
        }
    }

    /// <summary>The pressed tab takes the focus; give it back to the editor.</summary>
    private void OnTabPointerReleased(object sender, PointerRoutedEventArgs e) =>
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            if (!_isClosing && !_isDialogOpen && !IsSettingsVisible && ReferenceEquals(_active?.TabItem, sender))
            {
                _editor.Focus(FocusState.Programmatic);
            }
        });

    private void OnTabDragCompleted(TabView sender, TabViewTabDragCompletedEventArgs args)
    {
        SyncSelection();
        FocusEditor();
    }

    private static bool IsInCloseButton(DependencyObject? element, DependencyObject root)
    {
        while (element is not null && !ReferenceEquals(element, root))
        {
            if (element is FrameworkElement { Name: "CloseButton" })
            {
                return true;
            }

            element = VisualTreeHelper.GetParent(element);
        }

        return false;
    }

    /// <summary>Drag-reorder in the TabView: mirror the new order into the model.</summary>
    private void OnTabItemsChanged(TabView sender, IVectorChangedEventArgs args)
    {
        if (_isSyncing || args.CollectionChange != CollectionChange.ItemInserted || Tabs.TabItems.Count != _tabs.Count)
        {
            return;
        }

        var ordered = new List<NoteTab>(_tabs.Count);
        foreach (var item in Tabs.TabItems)
        {
            if (FindTab(item) is not { } tab)
            {
                return;
            }

            ordered.Add(tab);
        }

        _tabs.Clear();
        _tabs.AddRange(ordered);
        SyncSelection();
        ScheduleSave();
    }

    /// <summary>Shows the tab's title; hovering shows the full path (for a note without a file, the whole title).</summary>
    private static void ApplyTitle(NoteTab tab)
    {
        if (tab.TabItem is not { } item)
        {
            return;
        }

        var title = tab.Title;
        var tip = tab.FilePath ?? title;
        if (item.Header is TextBlock
            && tab.DisplayedDirty == tab.IsDirty
            && string.Equals(tab.DisplayedTitle, title, StringComparison.Ordinal)
            && string.Equals(tab.DisplayedTip, tip, StringComparison.Ordinal))
        {
            return;
        }

        if (item.Header is not TextBlock label)
        {
            label = new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap };
            item.Header = label;
        }

        tab.DisplayedTitle = title;
        tab.DisplayedTip = tip;
        tab.DisplayedDirty = tab.IsDirty;
        label.Text = tab.IsDirty ? $"\u2022 {title}" : title;
        ToolTipService.SetToolTip(item, tip);
        AutomationProperties.SetName(item, tab.IsDirty ? $"{title}, unsaved" : title);
    }
}
