package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode/utf16"
	"unicode/utf8"
)

// TextEncoding records the byte encoding of a plain-text document on disk
// so Letters preserves BOM and UTF-16 encodings across round-trip saves.
type TextEncoding string

const (
	EncodingUTF8    TextEncoding = "utf8"
	EncodingUTF8BOM TextEncoding = "utf8_bom"
	EncodingUTF16LE TextEncoding = "utf16_le"
	EncodingUTF16BE TextEncoding = "utf16_be"
)

var (
	errUnsupportedEncoding = errors.New("only UTF-8 and UTF-16 files are supported")
	errNotPlainText        = errors.New("not a plain-text file")
)

// NormalizeEncoding returns a valid TextEncoding, defaulting to EncodingUTF8.
func NormalizeEncoding(e TextEncoding) TextEncoding {
	switch e {
	case EncodingUTF8, EncodingUTF8BOM, EncodingUTF16LE, EncodingUTF16BE:
		return e
	default:
		return EncodingUTF8
	}
}

// DecodeText decodes raw file bytes into a Go string and detected TextEncoding.
// It supports UTF-8 (with or without BOM) and UTF-16 LE/BE with BOM, rejecting
// binary NUL bytes/runes, unpaired UTF-16 surrogates, and invalid UTF-8.
func DecodeText(data []byte) (string, TextEncoding, error) {
	if len(data) >= 2 && data[0] == 0xFF && data[1] == 0xFE {
		s, err := decodeUTF16(data[2:], false)
		if err != nil {
			return "", EncodingUTF8, err
		}
		return s, EncodingUTF16LE, nil
	}
	if len(data) >= 2 && data[0] == 0xFE && data[1] == 0xFF {
		s, err := decodeUTF16(data[2:], true)
		if err != nil {
			return "", EncodingUTF8, err
		}
		return s, EncodingUTF16BE, nil
	}

	if bytes.IndexByte(data, 0x00) >= 0 {
		return "", EncodingUTF8, errNotPlainText
	}

	if len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
		payload := data[3:]
		if !utf8.Valid(payload) {
			return "", EncodingUTF8, errUnsupportedEncoding
		}
		return string(payload), EncodingUTF8BOM, nil
	}

	if !utf8.Valid(data) {
		return "", EncodingUTF8, errUnsupportedEncoding
	}
	return string(data), EncodingUTF8, nil
}

func decodeUTF16(payload []byte, bigEndian bool) (string, error) {
	if len(payload)%2 != 0 {
		return "", errUnsupportedEncoding
	}

	var b strings.Builder
	b.Grow(len(payload))
	hasNul := false

	for i := 0; i < len(payload); i += 2 {
		var u uint16
		if bigEndian {
			u = binary.BigEndian.Uint16(payload[i : i+2])
		} else {
			u = binary.LittleEndian.Uint16(payload[i : i+2])
		}

		if u == 0 {
			hasNul = true
			continue
		}

		if u >= 0xD800 && u <= 0xDBFF {
			if i+2 >= len(payload) {
				return "", errUnsupportedEncoding
			}
			var u2 uint16
			if bigEndian {
				u2 = binary.BigEndian.Uint16(payload[i+2 : i+4])
			} else {
				u2 = binary.LittleEndian.Uint16(payload[i+2 : i+4])
			}
			if u2 < 0xDC00 || u2 > 0xDFFF {
				return "", errUnsupportedEncoding
			}
			b.WriteRune(utf16.DecodeRune(rune(u), rune(u2)))
			i += 2
			continue
		}

		if u >= 0xDC00 && u <= 0xDFFF {
			return "", errUnsupportedEncoding
		}

		b.WriteRune(rune(u))
	}

	if hasNul {
		return "", errNotPlainText
	}
	return b.String(), nil
}

// EncodeText encodes text in the requested TextEncoding, including any BOM.
func EncodeText(text string, enc TextEncoding) []byte {
	switch NormalizeEncoding(enc) {
	case EncodingUTF8BOM:
		out := make([]byte, 3+len(text))
		out[0], out[1], out[2] = 0xEF, 0xBB, 0xBF
		copy(out[3:], text)
		return out
	case EncodingUTF16LE:
		units := utf16.Encode([]rune(text))
		out := make([]byte, 2+len(units)*2)
		out[0], out[1] = 0xFF, 0xFE
		for i, u := range units {
			binary.LittleEndian.PutUint16(out[2+i*2:4+i*2], u)
		}
		return out
	case EncodingUTF16BE:
		units := utf16.Encode([]rune(text))
		out := make([]byte, 2+len(units)*2)
		out[0], out[1] = 0xFE, 0xFF
		for i, u := range units {
			binary.BigEndian.PutUint16(out[2+i*2:4+i*2], u)
		}
		return out
	default:
		return []byte(text)
	}
}

// FileVersion fingerprints a disk file's modification time and size for
// optimistic conflict detection on Save.
type FileVersion struct {
	ModTimeUnixNano int64 `json:"modTimeUnixNano"`
	Size            int64 `json:"size"`
}

// FileVersionsEqual reports whether two FileVersion pointers match.
func FileVersionsEqual(a, b *FileVersion) bool {
	if a == nil && b == nil {
		return true
	}
	if a == nil || b == nil {
		return false
	}
	return a.ModTimeUnixNano == b.ModTimeUnixNano && a.Size == b.Size
}

func fileVersionFromInfo(info os.FileInfo) *FileVersion {
	if info == nil {
		return nil
	}
	return &FileVersion{
		ModTimeUnixNano: info.ModTime().UnixNano(),
		Size:            info.Size(),
	}
}

// StatFileVersion returns the FileVersion for path, or nil if stat fails.
func StatFileVersion(path string) *FileVersion {
	if strings.TrimSpace(path) == "" {
		return nil
	}
	info, err := os.Stat(path)
	if err != nil {
		return nil
	}
	return fileVersionFromInfo(info)
}

// Document holds a decoded plain-text file along with its encoding and version.
type Document struct {
	Text     string
	Encoding TextEncoding
	Version  *FileVersion
}

func wrapOpenError(path string, err error) error {
	name := filepath.Base(path)
	if name == "" || name == "." || name == string(filepath.Separator) {
		name = path
	}
	return fmt.Errorf("Couldn't open %s: %w", name, err)
}

func wrapSaveError(path string, err error) error {
	name := filepath.Base(path)
	if name == "" || name == "." || name == string(filepath.Separator) {
		name = path
	}
	return fmt.Errorf("Couldn't save %s: %w", name, err)
}

func readDocumentFromFile(f *os.File, path string, info os.FileInfo) (Document, error) {
	if info == nil {
		var err error
		info, err = f.Stat()
		if err != nil {
			return Document{}, wrapOpenError(path, err)
		}
	}
	version := fileVersionFromInfo(info)

	data, err := io.ReadAll(f)
	if err != nil {
		return Document{}, wrapOpenError(path, err)
	}
	text, enc, err := DecodeText(data)
	if err != nil {
		return Document{}, wrapOpenError(path, err)
	}
	return Document{
		Text:     text,
		Encoding: enc,
		Version:  version,
	}, nil
}

// ReadDocument opens path, stats it before reading (so concurrent edits are
// detected as conflicts on Save), reads its bytes, and decodes the text.
func ReadDocument(path string) (Document, error) {
	f, err := os.Open(path)
	if err != nil {
		return Document{}, wrapOpenError(path, err)
	}
	defer f.Close()

	return readDocumentFromFile(f, path, nil)
}

// ReadDocumentIfExists opens path without a prior stat (avoiding TOCTOU).
// It returns (nil, nil) if the file does not exist.
func ReadDocumentIfExists(path string) (*Document, error) {
	f, err := os.Open(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, wrapOpenError(path, err)
	}
	defer f.Close()

	doc, err := readDocumentFromFile(f, path, nil)
	if err != nil {
		return nil, err
	}
	return &doc, nil
}

// OpenFileResult is the per-file outcome returned by ReadFilesForOpen.
type OpenFileResult struct {
	Path string
	Doc  Document
	Err  error
}

// ReadFilesForOpen opens each path, skipping missing and non-regular files
// (such as directories), and decodes each regular file via ReadDocument logic.
func ReadFilesForOpen(paths []string) []OpenFileResult {
	var results []OpenFileResult
	for _, p := range paths {
		if strings.TrimSpace(p) == "" {
			continue
		}
		f, err := os.Open(p)
		if err != nil {
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			results = append(results, OpenFileResult{
				Path: p,
				Err:  wrapOpenError(p, err),
			})
			continue
		}

		info, err := f.Stat()
		if err != nil {
			_ = f.Close()
			results = append(results, OpenFileResult{
				Path: p,
				Err:  wrapOpenError(p, err),
			})
			continue
		}
		if !info.Mode().IsRegular() {
			_ = f.Close()
			continue
		}

		doc, err := readDocumentFromFile(f, p, info)
		_ = f.Close()
		results = append(results, OpenFileResult{
			Path: p,
			Doc:  doc,
			Err:  err,
		})
	}
	return results
}

// WriteOutcome reports whether WriteDocument wrote the file or stopped due to a conflict.
type WriteOutcome int

const (
	WriteOK WriteOutcome = iota
	WriteConflict
)

// WriteDocument writes text encoded with enc to path. When overwrite is false
// and path already exists with a different FileVersion than expected, it returns
// (nil, WriteConflict, nil) without modifying the file on disk.
func WriteDocument(path, text string, enc TextEncoding, expected *FileVersion, overwrite bool) (*FileVersion, WriteOutcome, error) {
	if !overwrite {
		cur := StatFileVersion(path)
		if cur != nil && !FileVersionsEqual(cur, expected) {
			return nil, WriteConflict, nil
		}
	}

	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, WriteOK, wrapSaveError(path, err)
	}
	data := EncodeText(text, enc)
	if err := os.WriteFile(path, data, 0o644); err != nil {
		return nil, WriteOK, wrapSaveError(path, err)
	}
	return StatFileVersion(path), WriteOK, nil
}

// WriteFileAtomic creates parent directories, writes data to a sibling temp file,
// and atomically renames it over path, cleaning up the temp file on failure.
func WriteFileAtomic(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(path)+".*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return nil
}

// DiskQueue executes disk I/O closures strictly FIFO on a single background
// goroutine without ever blocking the caller of Enqueue.
type DiskQueue struct {
	mu     sync.Mutex
	cond   *sync.Cond
	jobs   []func()
	closed bool
	done   chan struct{}
}

// NewDiskQueue starts a new serialized background DiskQueue worker.
func NewDiskQueue() *DiskQueue {
	q := &DiskQueue{
		done: make(chan struct{}),
	}
	q.cond = sync.NewCond(&q.mu)
	go q.worker()
	return q
}

func (q *DiskQueue) worker() {
	defer close(q.done)
	for {
		q.mu.Lock()
		for len(q.jobs) == 0 && !q.closed {
			q.cond.Wait()
		}
		if len(q.jobs) == 0 && q.closed {
			q.mu.Unlock()
			return
		}
		fn := q.jobs[0]
		q.jobs[0] = nil
		q.jobs = q.jobs[1:]
		if len(q.jobs) == 0 {
			q.jobs = nil
		}
		q.mu.Unlock()

		if fn != nil {
			fn()
		}
	}
}

// Enqueue appends fn to the FIFO queue without blocking on disk work.
// It returns false if the queue has already been closed.
func (q *DiskQueue) Enqueue(fn func()) bool {
	if q == nil {
		return false
	}
	q.mu.Lock()
	if q.closed {
		q.mu.Unlock()
		return false
	}
	if fn != nil {
		q.jobs = append(q.jobs, fn)
		q.cond.Signal()
	}
	q.mu.Unlock()
	return true
}

// Drain waits until all currently queued jobs finish or timeout elapses.
func (q *DiskQueue) Drain(timeout time.Duration) {
	if q == nil {
		return
	}
	barrier := make(chan struct{})
	var waitCh <-chan struct{}
	if q.Enqueue(func() { close(barrier) }) {
		waitCh = barrier
	} else {
		waitCh = q.done
	}

	if timeout <= 0 {
		select {
		case <-waitCh:
		case <-q.done:
		default:
		}
		return
	}

	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-waitCh:
	case <-q.done:
	case <-timer.C:
	}
}

// Close marks the queue closed, drains any remaining queued jobs, and waits
// for the worker goroutine to exit.
func (q *DiskQueue) Close() {
	if q == nil {
		return
	}
	q.mu.Lock()
	if !q.closed {
		q.closed = true
		q.cond.Broadcast()
	}
	q.mu.Unlock()
	<-q.done
}
