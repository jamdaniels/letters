using System.Text;

namespace Letters.Services;

public enum TextFileEncoding
{
    Utf8,
    Utf8Bom,
    Utf16Le,
    Utf16Be,
    Latin1,
}

/// <summary>A text file read from disk, with what is needed to write it back in the same form.</summary>
public sealed record TextFile(string Text, TextFileEncoding Encoding, bool IsCrlf, long Stamp)
{
    public const int MaxBytes = 16 * 1024 * 1024;

    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);
    private static readonly UTF8Encoding Utf8NoBom = new(encoderShouldEmitUTF8Identifier: false);
    private static readonly UTF8Encoding Utf8Bom = new(encoderShouldEmitUTF8Identifier: true);
    private static readonly UnicodeEncoding Utf16Le = new(bigEndian: false, byteOrderMark: true);
    private static readonly UnicodeEncoding Utf16Be = new(bigEndian: true, byteOrderMark: true);

    /// <summary>Reads a file. Throws <see cref="InvalidDataException"/> when it is binary or too large to edit.</summary>
    public static TextFile Read(string path)
    {
        byte[] bytes;
        long stamp;
        using (var stream = new FileStream(
            path,
            FileMode.Open,
            FileAccess.Read,
            FileShare.ReadWrite | FileShare.Delete,
            bufferSize: 16384,
            FileOptions.SequentialScan))
        {
            stamp = File.GetLastWriteTimeUtc(stream.SafeFileHandle).Ticks;
            if (stream.CanSeek && stream.Length > MaxBytes)
            {
                throw new InvalidDataException();
            }

            bytes = ReadBoundedBytes(stream, MaxBytes);
        }

        var (text, encoding) = Decode(bytes);
        if (text.Contains('\0'))
        {
            throw new InvalidDataException();
        }

        // New lines follow the file's first line break; a file without any gets the Windows default.
        var lineFeed = text.IndexOf('\n');
        var isCrlf = lineFeed < 0 || (lineFeed > 0 && text[lineFeed - 1] == '\r');
        return new TextFile(text, encoding, isCrlf, stamp);
    }

    /// <summary>Writes text (accepting "\r", "\n", or "\r\n" line breaks) streamed directly without extra full-file copies.</summary>
    public static (TextFileEncoding Encoding, long Stamp) Write(string path, string text, TextFileEncoding encoding, bool isCrlf)
    {
        if (encoding == TextFileEncoding.Latin1 && text.AsSpan().ContainsAnyExceptInRange('\0', '\u00FF'))
        {
            encoding = TextFileEncoding.Utf8; // the text no longer fits the legacy encoding
        }

        Encoding codec = encoding switch
        {
            TextFileEncoding.Utf8Bom => Utf8Bom,
            TextFileEncoding.Utf16Le => Utf16Le,
            TextFileEncoding.Utf16Be => Utf16Be,
            TextFileEncoding.Latin1 => System.Text.Encoding.Latin1,
            _ => Utf8NoBom,
        };

        using (var stream = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, bufferSize: 16384))
        using (var writer = new StreamWriter(stream, codec, bufferSize: 16384, leaveOpen: false))
        {
            WriteNormalizedLines(writer, text.AsSpan(), isCrlf ? "\r\n" : "\n");
        }

        return (encoding, StampOf(path));
    }

    /// <summary>Last write time in UTC ticks, 0 when the file does not exist.</summary>
    public static long StampOf(string path) => File.Exists(path) ? File.GetLastWriteTimeUtc(path).Ticks : 0;

    private static void WriteNormalizedLines(StreamWriter writer, ReadOnlySpan<char> remaining, string newLine)
    {
        while (!remaining.IsEmpty)
        {
            var breakIdx = remaining.IndexOfAny('\r', '\n');
            if (breakIdx < 0)
            {
                writer.Write(remaining);
                break;
            }

            if (breakIdx > 0)
            {
                writer.Write(remaining[..breakIdx]);
            }

            writer.Write(newLine);
            var skip = remaining[breakIdx] == '\r' && breakIdx + 1 < remaining.Length && remaining[breakIdx + 1] == '\n' ? 2 : 1;
            remaining = remaining[(breakIdx + skip)..];
        }
    }

    private static byte[] ReadBoundedBytes(FileStream stream, int maxBytes)
    {
        var expected = stream.CanSeek ? (int)Math.Min(stream.Length, maxBytes) : 0;
        var buffer = new byte[expected];
        var offset = 0;
        while (offset < buffer.Length)
        {
            var read = stream.Read(buffer, offset, buffer.Length - offset);
            if (read == 0)
            {
                return offset == buffer.Length ? buffer : buffer[..offset];
            }

            offset += read;
        }

        // Check if the file grew past its initial length while reading.
        Span<byte> extra = stackalloc byte[4096];
        var firstExtra = stream.Read(extra);
        if (firstExtra == 0)
        {
            return buffer;
        }

        var total = offset + firstExtra;
        if (total > maxBytes)
        {
            throw new InvalidDataException();
        }

        using var ms = new MemoryStream(total);
        ms.Write(buffer, 0, offset);
        ms.Write(extra[..firstExtra]);
        while (true)
        {
            var read = stream.Read(extra);
            if (read == 0)
            {
                return ms.ToArray();
            }

            total += read;
            if (total > maxBytes)
            {
                throw new InvalidDataException();
            }

            ms.Write(extra[..read]);
        }
    }

    private static (string Text, TextFileEncoding Encoding) Decode(ReadOnlySpan<byte> span)
    {
        if (span.StartsWith((ReadOnlySpan<byte>)[0xEF, 0xBB, 0xBF]))
        {
            var body = span[3..];
            if (body.Contains((byte)0))
            {
                throw new InvalidDataException();
            }

            return (Utf8NoBom.GetString(body), TextFileEncoding.Utf8Bom);
        }

        if (span.StartsWith((ReadOnlySpan<byte>)[0xFF, 0xFE]))
        {
            return (Utf16Le.GetString(span[2..]), TextFileEncoding.Utf16Le);
        }

        if (span.StartsWith((ReadOnlySpan<byte>)[0xFE, 0xFF]))
        {
            return (Utf16Be.GetString(span[2..]), TextFileEncoding.Utf16Be);
        }

        if (span.Contains((byte)0))
        {
            throw new InvalidDataException();
        }

        try
        {
            return (StrictUtf8.GetString(span), TextFileEncoding.Utf8);
        }
        catch (DecoderFallbackException)
        {
            // Not UTF-8: Latin-1 maps every byte to one character, so saving gives back the same bytes.
            return (System.Text.Encoding.Latin1.GetString(span), TextFileEncoding.Latin1);
        }
    }
}
