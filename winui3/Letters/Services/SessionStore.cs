using System.Diagnostics;
using System.Text.Json;
using Letters.Model;

namespace Letters.Services;

/// <summary>Tolerant load and atomic save of %APPDATA%\Letters\winui-session.json.</summary>
public sealed class SessionStore
{
    private const string FileName = "winui-session.json";

    private readonly string _directory;
    private readonly object _writeLock = new();
    private long _lastWrittenSequence;
    private long _sequence;

    public SessionStore()
    {
        // LETTERS_SESSION_DIR lets a test instance run without touching the real notes.
        _directory = Environment.GetEnvironmentVariable("LETTERS_SESSION_DIR") is { Length: > 0 } custom
            ? custom
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Letters");
        FilePath = Path.Combine(_directory, FileName);
    }

    public string FilePath { get; }

    /// <summary>Loads and normalizes the session; any failure yields defaults (a corrupt file is copied aside).</summary>
    public SessionData Load()
    {
        SessionData? data = null;
        try
        {
            ReadOnlySpan<byte> bytes = ReadAllBytesWithRetry(FilePath);
            if (bytes.StartsWith("\uFEFF"u8))
            {
                bytes = bytes[3..]; // hand-edited and saved as "UTF-8 with BOM": the JSON reader rejects the BOM
            }

            data = JsonSerializer.Deserialize(bytes, SessionJsonContext.File.SessionData);
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            // Fresh install or cleared session folder: start with defaults.
        }
        catch (Exception ex) when (ex is JsonException or NotSupportedException or InvalidOperationException)
        {
            CopyDamaged();
        }
        catch (Exception ex)
        {
            // Unreadable (locked, access denied): the first save would replace it with defaults, so keep a copy.
            Debug.WriteLine($"Session load failed: {ex.Message}");
            CopyDamaged();
        }

        data ??= new SessionData();
        Normalize(data);
        return data;
    }

    /// <summary>Allocates a monotonically increasing sequence number for a snapshot (UI thread).</summary>
    public long NextSequence() => ++_sequence;

    /// <summary>Atomically writes the snapshot unless a newer one was already written. Thread-safe.</summary>
    public void Save(SessionData snapshot, long sequence)
    {
        lock (_writeLock)
        {
            if (sequence <= _lastWrittenSequence)
            {
                return;
            }

            // Normalize editor ("\r") newlines to file ("\n") newlines on the writer thread so the UI thread stays O(1).
            foreach (var tab in snapshot.Tabs)
            {
                tab.Content = NoteTab.ToFileNewlines(tab.Content);
            }

            var tmp = $"{FilePath}.{Environment.ProcessId}.tmp";
            try
            {
                Directory.CreateDirectory(_directory);
                using (var stream = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None, bufferSize: 16384))
                {
                    JsonSerializer.Serialize(stream, snapshot, SessionJsonContext.File.SessionData);
                    stream.Flush(flushToDisk: true);
                }

                MoveWithRetry(tmp, FilePath);
                _lastWrittenSequence = sequence;
            }
            catch (Exception ex)
            {
                Debug.WriteLine($"Session save failed: {ex.Message}");
                try
                {
                    File.Delete(tmp);
                }
                catch
                {
                    // Best-effort cleanup of temp file.
                }
            }
        }
    }

    /// <summary>Reads the file, retrying briefly on sharing violations (antivirus, backup, another instance's write).</summary>
    private static byte[] ReadAllBytesWithRetry(string path)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                return File.ReadAllBytes(path);
            }
            catch (IOException) when (attempt < 5 && File.Exists(path))
            {
                Thread.Sleep(40);
            }
        }
    }

    /// <summary>Replaces the session file, retrying briefly on transient antivirus or indexer locks.</summary>
    private static void MoveWithRetry(string source, string destination)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                File.Move(source, destination, overwrite: true);
                return;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && attempt < 4)
            {
                Thread.Sleep(25);
            }
        }
    }

    private void CopyDamaged()
    {
        try
        {
            var unix = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            var damaged = Path.Combine(_directory, $"winui-session.damaged.{unix}.json");
            File.Copy(FilePath, damaged, overwrite: true);
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"Could not copy damaged session: {ex.Message}");
        }
    }

    private static void Normalize(SessionData data)
    {
        data.Version = SessionData.CurrentVersion;
        data.Settings ??= new AppSettings();
        data.Settings.Normalize();
        data.Tabs ??= [];
        data.Tabs.RemoveAll(t => t is null);

        var seen = new HashSet<long>();
        var maxId = 0L;
        foreach (var tab in data.Tabs)
        {
            if (tab.Id > 0 && seen.Add(tab.Id))
            {
                maxId = Math.Max(maxId, tab.Id);
            }
            else
            {
                tab.Id = 0; // reassigned below
            }
        }

        var next = Math.Max(data.NextTabId, maxId + 1);
        foreach (var tab in data.Tabs)
        {
            if (tab.Id == 0)
            {
                tab.Id = next++;
            }

            tab.Content ??= string.Empty;
        }

        if (data.Tabs.Count == 0)
        {
            data.Tabs.Add(new SessionTab { Id = next++ });
        }

        data.NextTabId = next;
        data.ActiveTab = Math.Clamp(data.ActiveTab, 0, data.Tabs.Count - 1);

        if (data.Window is { } w && (w.Width <= 0 || w.Height <= 0))
        {
            data.Window = null;
        }
    }
}
