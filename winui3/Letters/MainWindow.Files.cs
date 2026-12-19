using Letters.Model;
using Letters.Services;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace Letters;

/// <summary>Open / save text files. Disk files are only written by an explicit save; the session keeps unsaved edits.</summary>
public sealed partial class MainWindow
{
    private bool _isFileCommandRunning;

    /// <summary>Runs one file command or dialog at a time (only one ContentDialog may be open per window).</summary>
    private async void RunFileCommand(Func<Task> command)
    {
        if (_isFileCommandRunning)
        {
            return;
        }

        _isFileCommandRunning = true;
        try
        {
            await command();
        }
        catch (Exception ex)
        {
            System.Diagnostics.Debug.WriteLine($"File command failed: {ex}");
        }
        finally
        {
            _isFileCommandRunning = false;
        }

        if (!_isClosing && !IsSettingsVisible)
        {
            FocusEditor();
        }
    }

    private void OpenFile() => RunFileCommand(async () =>
    {
        var picker = new FileOpenPicker(AppWindow.Id);
        picker.FileTypeFilter.Add("*");
        if (await picker.PickSingleFileAsync() is { Path: { Length: > 0 } path })
        {
            await OpenPathAsync(path);
        }
    });

    private void SaveFile(bool saveAs) => RunFileCommand(async () =>
    {
        if (_active is { } tab)
        {
            await SaveTabAsync(tab, saveAs);
        }
    });

    private async Task OpenPathAsync(string path)
    {
        SyncActiveContent();
        var tab = _tabs.Find(t => string.Equals(t.FilePath, path, StringComparison.OrdinalIgnoreCase));
        if (tab is { IsDirty: true })
        {
            ActivateTab(tab, focusEditor: true); // already open with unsaved edits: never replace them
            return;
        }

        TextFile file;
        try
        {
            file = await Task.Run(() => TextFile.Read(path));
        }
        catch (Exception ex)
        {
            if (!_isClosing)
            {
                await ShowDialogAsync("Can't open this file", $"{Path.GetFileName(path)}\n{DescribeFileError(ex)}");
            }

            return;
        }

        if (_isClosing)
        {
            return;
        }

        SyncActiveContent();
        if (tab is not null && !_tabs.Contains(tab))
        {
            tab = null; // closed while reading
        }

        if (tab is { IsDirty: true })
        {
            ActivateTab(tab, focusEditor: true); // edited while reading: never replace unsaved edits
            return;
        }

        if (tab is null && _active is { FilePath: null, Content.Length: 0 } untouched)
        {
            tab = untouched;
        }

        if (tab is null)
        {
            tab = new NoteTab(_nextTabId++, string.Empty);
            _isSyncing = true;
            try
            {
                AddTabCore(tab, _tabs.Count);
            }
            finally
            {
                _isSyncing = false;
            }
        }

        tab.FilePath = path;
        tab.Encoding = file.Encoding;
        tab.IsCrlf = file.IsCrlf;
        tab.FileStamp = file.Stamp;
        tab.IsDirty = false;
        tab.NeedsDiskLoad = false;
        ApplyTitle(tab);
        UpdateWatchers();
        SetTabContent(tab, file.Text);
        ActivateTab(tab, focusEditor: true);
        ScheduleSave();
    }

    /// <summary>Replaces a tab's text and, when it is on screen, the editor's.</summary>
    private void SetTabContent(NoteTab tab, string content)
    {
        if (string.Equals(tab.Content, content, StringComparison.Ordinal))
        {
            return;
        }

        tab.Content = content;
        tab.SelectionStart = 0;
        tab.SelectionLength = 0;
        tab.ScrollOffset = 0;
        var isActive = ReferenceEquals(tab, _active);
        if ((_isPerTabEditor ? tab.Editor : isActive ? _editor : null) is { } editor)
        {
            if (isActive)
            {
                _awaitingProgrammaticTextChanged = true;
                _activeContentStale = false;
                _contentSyncTimer?.Stop();
            }

            editor.Text = content;
            editor.ClearUndoRedoHistory();
        }

        if (isActive)
        {
            UpdateStats();
            if (IsFindOpen)
            {
                RefreshFind(select: false);
            }
        }
    }

    /// <summary>Saves to the tab's file, or asks for one. Returns false when cancelled or failed.</summary>
    private async Task<bool> SaveTabAsync(NoteTab tab, bool saveAs)
    {
        var path = tab.FilePath;
        if (saveAs || path is null)
        {
            path = await PickSavePathAsync(tab);
            if (path is null || _isClosing)
            {
                return false;
            }
        }
        else
        {
            var stamp = await Task.Run(() => TextFile.StampOf(path));
            if (_isClosing)
            {
                return false;
            }

            if (stamp != 0 && stamp != tab.FileStamp)
            {
                var choice = await ShowDialogAsync(
                    "Replace the file on disk?",
                    $"{Path.GetFileName(path)} was changed by another program. Saving replaces those changes.",
                    primary: "Replace",
                    close: "Cancel");
                if (choice != ContentDialogResult.Primary || _isClosing)
                {
                    return false;
                }
            }
        }

        SyncActiveContent();
        var content = tab.Content;
        var (encoding, isCrlf) = (tab.Encoding, tab.IsCrlf);
        try
        {
            (tab.Encoding, tab.FileStamp) =
                await Task.Run(() => TextFile.Write(path, content, encoding, isCrlf));
        }
        catch (Exception ex)
        {
            if (!_isClosing)
            {
                await ShowDialogAsync("Can't save this file", $"{Path.GetFileName(path)}\n{DescribeFileError(ex)}");
            }

            return false;
        }

        if (_isClosing)
        {
            return true;
        }

        if (!string.Equals(path, tab.FilePath, StringComparison.Ordinal))
        {
            tab.FilePath = path;
            _renames.Remove(tab);
            UpdateWatchers();
        }

        SyncActiveContent();
        tab.IsDirty = !string.Equals(content, tab.Content, StringComparison.Ordinal); // typed while writing
        ApplyTitle(tab);
        ScheduleSave();
        return true;
    }

    private async Task<string?> PickSavePathAsync(NoteTab tab)
    {
        var extension = Path.GetExtension(tab.FilePath ?? string.Empty).ToLowerInvariant();
        var picker = new FileSavePicker(AppWindow.Id);
        if (extension.Length > 1 && extension is not (".txt" or ".md"))
        {
            picker.FileTypeChoices.Add($"{extension[1..].ToUpperInvariant()} file", new List<string> { extension });
        }

        // One entry for both, so a typed "name.md" is kept instead of becoming "name.md.txt".
        picker.FileTypeChoices.Add("Text files", new List<string> { ".txt", ".md" });
        picker.DefaultFileExtension = extension.Length > 1 ? extension : ".txt";
        picker.SuggestedFileName = tab.SuggestFileName();
        if (Path.GetDirectoryName(tab.FilePath ?? string.Empty) is { Length: > 0 } folder
            && await Task.Run(() => Directory.Exists(folder)))
        {
            picker.SuggestedFolder = folder;
        }

        return await picker.PickSaveFileAsync() is { Path: { Length: > 0 } path } ? path : null;
    }

    /// <summary>Asks before closing a file tab with unsaved edits.</summary>
    private void ConfirmCloseTab(NoteTab tab) => RunFileCommand(async () =>
    {
        var choice = await ShowDialogAsync(
            "Save changes?",
            $"{tab.Title} has unsaved changes.",
            primary: "Save",
            secondary: "Don't save",
            close: "Cancel");
        if (choice == ContentDialogResult.Secondary
            || (choice == ContentDialogResult.Primary && await SaveTabAsync(tab, saveAs: false)))
        {
            CloseTabCore(tab);
        }
    });

    private async Task<ContentDialogResult> ShowDialogAsync(
        string title, object content, string? primary = null, string? secondary = null, string close = "OK")
    {
        var dialog = new ContentDialog
        {
            XamlRoot = RootGrid.XamlRoot,
            RequestedTheme = RootGrid.ActualTheme,
            Title = title,
            Content = content is string text ? new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap } : content,
            PrimaryButtonText = primary ?? string.Empty,
            SecondaryButtonText = secondary ?? string.Empty,
            CloseButtonText = close,
            DefaultButton = primary is null ? ContentDialogButton.Close : ContentDialogButton.Primary,
        };
        SetDialogOpen(true);
        try
        {
            return await dialog.ShowAsync();
        }
        finally
        {
            SetDialogOpen(false);
        }
    }

    // Release builds strip the framework's exception texts (UseSystemResourceKeys), so describe the cases here.
    private static string DescribeFileError(Exception ex) => ex switch
    {
        InvalidDataException => "It isn't a text file, or it's larger than 16 MB.",
        FileNotFoundException or DirectoryNotFoundException => "The file or folder no longer exists.",
        UnauthorizedAccessException => "The file is read-only or you don't have permission.",
        _ => "The file may be in use by another program, or the disk isn't available.",
    };
}
