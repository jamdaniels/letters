using System.Buffers;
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

    /// <summary>
    /// Reads a file into editor-ready "\r" line breaks using pooled buffers (single string allocation).
    /// Throws <see cref="InvalidDataException"/> when it is binary or larger than <see cref="MaxBytes"/>.
    /// </summary>
    public static TextFile Read(string path)
    {
        byte[]? rentedBytes = null;
        char[]? rentedChars = null;
        try
        {
            long stamp;
            int byteCount;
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

                (rentedBytes, byteCount) = ReadBoundedPooled(stream, MaxBytes);
            }

            var span = rentedBytes.AsSpan(0, byteCount);
            var (bomLength, encoding) = DetectBom(span);
            var body = span[bomLength..];
            if (encoding is not (TextFileEncoding.Utf16Le or TextFileEncoding.Utf16Be) && body.Contains((byte)0))
            {
                throw new InvalidDataException();
            }

            if (body.IsEmpty)
            {
                return new TextFile(string.Empty, encoding, IsCrlf: true, stamp);
            }

            var maxChars = encoding switch
            {
                TextFileEncoding.Utf16Le => Utf16Le.GetMaxCharCount(body.Length),
                TextFileEncoding.Utf16Be => Utf16Be.GetMaxCharCount(body.Length),
                _ => body.Length + 1,
            };

            rentedChars = ArrayPool<char>.Shared.Rent(maxChars);
            int charCount;
            switch (encoding)
            {
                case TextFileEncoding.Utf8Bom:
                    charCount = Utf8NoBom.GetChars(body, rentedChars);
                    break;
                case TextFileEncoding.Utf16Le:
                    charCount = Utf16Le.GetChars(body, rentedChars);
                    break;
                case TextFileEncoding.Utf16Be:
                    charCount = Utf16Be.GetChars(body, rentedChars);
                    break;
                default:
                    try
                    {
                        charCount = StrictUtf8.GetChars(body, rentedChars);
                    }
                    catch (DecoderFallbackException)
                    {
                        // Not UTF-8: Latin-1 maps every byte to one character, so saving gives back the same bytes.
                        encoding = TextFileEncoding.Latin1;
                        charCount = System.Text.Encoding.Latin1.GetChars(body, rentedChars);
                    }

                    break;
            }

            // Single in-place pass: reject NUL bytes, detect CRLF from the first LF, and normalize to editor "\r".
            var seenLf = false;
            var isCrlf = true;
            var write = 0;
            for (var read = 0; read < charCount; read++)
            {
                var ch = rentedChars[read];
                if (ch == '\0')
                {
                    throw new InvalidDataException();
                }

                if (ch == '\r')
                {
                    rentedChars[write++] = '\r';
                    if (read + 1 < charCount && rentedChars[read + 1] == '\n')
                    {
                        if (!seenLf)
                        {
                            seenLf = true;
                            isCrlf = true;
                        }

                        read++;
                    }
                }
                else if (ch == '\n')
                {
                    if (!seenLf)
                    {
                        seenLf = true;
                        isCrlf = false;
                    }

                    rentedChars[write++] = '\r';
                }
                else
                {
                    rentedChars[write++] = ch;
                }
            }

            var text = new string(rentedChars, 0, write);
            return new TextFile(text, encoding, isCrlf, stamp);
        }
        finally
        {
            if (rentedChars is not null)
            {
                ArrayPool<char>.Shared.Return(rentedChars);
            }

            if (rentedBytes is not null)
            {
                ArrayPool<byte>.Shared.Return(rentedBytes);
            }
        }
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

    private static (byte[] Buffer, int Count) ReadBoundedPooled(FileStream stream, int maxBytes)
    {
        var initial = stream.CanSeek ? (int)Math.Min(stream.Length, maxBytes) : 4096;
        var buffer = ArrayPool<byte>.Shared.Rent(Math.Max(initial, 1));
        var offset = 0;
        try
        {
            while (true)
            {
                if (offset >= maxBytes)
                {
                    Span<byte> probe = stackalloc byte[1];
                    if (stream.Read(probe) > 0)
                    {
                        throw new InvalidDataException();
                    }

                    return (buffer, offset);
                }

                if (offset == buffer.Length)
                {
                    var nextSize = (int)Math.Min((long)buffer.Length * 2, maxBytes);
                    var grown = ArrayPool<byte>.Shared.Rent(nextSize);
                    Buffer.BlockCopy(buffer, 0, grown, 0, offset);
                    ArrayPool<byte>.Shared.Return(buffer);
                    buffer = grown;
                }

                var toRead = Math.Min(buffer.Length - offset, maxBytes - offset);
                var read = stream.Read(buffer, offset, toRead);
                if (read == 0)
                {
                    return (buffer, offset);
                }

                offset += read;
            }
        }
        catch
        {
            ArrayPool<byte>.Shared.Return(buffer);
            throw;
        }
    }

    private static (int BomLength, TextFileEncoding Encoding) DetectBom(ReadOnlySpan<byte> span)
    {
        if (span.StartsWith((ReadOnlySpan<byte>)[0xEF, 0xBB, 0xBF]))
        {
            return (3, TextFileEncoding.Utf8Bom);
        }

        if (span.StartsWith((ReadOnlySpan<byte>)[0xFF, 0xFE]))
        {
            return (2, TextFileEncoding.Utf16Le);
        }

        if (span.StartsWith((ReadOnlySpan<byte>)[0xFE, 0xFF]))
        {
            return (2, TextFileEncoding.Utf16Be);
        }

        return (0, TextFileEncoding.Utf8);
    }
}
