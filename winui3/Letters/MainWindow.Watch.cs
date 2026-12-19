using Letters.Model;
using DispatcherQueueTimer = Microsoft.UI.Dispatching.DispatcherQueueTimer;

namespace Letters;

/// <summary>Keeps a tab linked to its file (and the title right) when the file is renamed in Explorer while it is open.</summary>
public sealed partial class MainWindow
{
    private readonly Dictionary<string, FileSystemWatcher> _watchers = new(StringComparer.OrdinalIgnoreCase); // by folder
    private readonly Dictionary<NoteTab, string> _renames = [];
    private DispatcherQueueTimer? _renameTimer;

    /// <summary>Watches exactly the folders of the open files. Call whenever a tab gets or loses a file.</summary>
    private void UpdateWatchers()
    {
        if (_isClosing)
        {
            return;
        }

        var folders = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var tab in _tabs)
        {
            if (Path.GetDirectoryName(tab.FilePath) is { Length: > 0 } folder)
            {
                folders.Add(folder);
            }
        }

        foreach (var (folder, watcher) in _watchers)
        {
            if (!folders.Contains(folder))
            {
                watcher.Dispose();
                _watchers.Remove(folder);
            }
        }

        foreach (var folder in folders)
        {
            if (_watchers.ContainsKey(folder))
            {
                continue;
            }

            try
            {
                var watcher = new FileSystemWatcher(folder) { NotifyFilter = NotifyFilters.FileName };
                watcher.Renamed += (_, e) => DispatcherQueue.TryEnqueue(() => OnFileRenamed(e.OldFullPath, e.FullPath));
                watcher.EnableRaisingEvents = true;
                _watchers[folder] = watcher;
            }
            catch (Exception ex) when (ex is ArgumentException or IOException or UnauthorizedAccessException)
            {
                // Folder gone or not watchable (some network drives): the tab just keeps its name.
            }
        }
    }

    private void DisposeWatchers()
    {
        _renameTimer?.Stop();
        foreach (var watcher in _watchers.Values)
        {
            watcher.Dispose();
        }

        _watchers.Clear();
        _renames.Clear();
    }

    private void OnFileRenamed(string oldPath, string newPath)
    {
        if (_isClosing)
        {
            return;
        }

        foreach (var tab in _tabs)
        {
            var known = _renames.GetValueOrDefault(tab) ?? tab.FilePath;
            if (string.Equals(known, oldPath, StringComparison.OrdinalIgnoreCase))
            {
                _renames[tab] = newPath;
            }
        }

        if (_renames.Count == 0)
        {
            return;
        }

        // Many programs save by renaming the old file away and a new one into place, so look again once it is quiet.
        if (_renameTimer is null)
        {
            _renameTimer = DispatcherQueue.CreateTimer();
            _renameTimer.Interval = TimeSpan.FromMilliseconds(300);
            _renameTimer.IsRepeating = false;
            _renameTimer.Tick += (_, _) => ApplyRenames();
        }

        _renameTimer.Stop();
        _renameTimer.Start();
    }

    private void ApplyRenames()
    {
        if (_isClosing)
        {
            return;
        }

        foreach (var (tab, newPath) in _renames)
        {
            var isCaseChange = string.Equals(tab.FilePath, newPath, StringComparison.OrdinalIgnoreCase);
            if (_tabs.Contains(tab) && File.Exists(newPath) && (isCaseChange || !File.Exists(tab.FilePath)))
            {
                tab.FilePath = newPath;
                ApplyTitle(tab);
                ScheduleSave();
            }
        }

        _renames.Clear();
    }
}
