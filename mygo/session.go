package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	sessionVersion  = 1
	ClosedFileLimit = 20
)

// SessionTab is the persisted representation of a single tab.
type SessionTab struct {
	ID           int          `json:"id"`
	Title        string       `json:"title"`
	Content      string       `json:"content,omitempty"`
	FilePath     string       `json:"filePath,omitempty"`
	Dirty        bool         `json:"dirty,omitempty"`
	DeferredLoad bool         `json:"deferredLoad,omitempty"`
	LastEdited   int64        `json:"lastEdited,omitempty"`
	Encoding     TextEncoding `json:"encoding,omitempty"`
	DiskVersion  *FileVersion `json:"diskVersion,omitempty"`
}

// ClosedTab records a recently closed tab and the tab-strip index it occupied.
type ClosedTab struct {
	Tab   SessionTab `json:"tab"`
	Index int        `json:"index"`
}

// PushClosedTab appends tab to recently closed history.
// Disk-backed tabs drop cached content/dirty/deferred/version metadata so they
// are re-read from disk when reopened. Empty scratchpads are skipped.
// Disk-backed entries are capped at ClosedFileLimit (evicting the oldest disk
// entries first) while scratchpad entries are never dropped.
func PushClosedTab(closed []ClosedTab, tab SessionTab, index int) []ClosedTab {
	tab.FilePath = strings.TrimSpace(tab.FilePath)
	tab.Encoding = NormalizeEncoding(tab.Encoding)

	if tab.FilePath != "" {
		tab.Content = ""
		tab.Dirty = false
		tab.DeferredLoad = false
		tab.DiskVersion = nil
	} else if tab.Content == "" {
		return closed
	}

	out := make([]ClosedTab, len(closed), len(closed)+1)
	copy(out, closed)
	out = append(out, ClosedTab{Tab: tab, Index: index})

	return trimClosedDiskFiles(out)
}

func trimClosedDiskFiles(entries []ClosedTab) []ClosedTab {
	diskCount := 0
	for _, c := range entries {
		if c.Tab.FilePath != "" {
			diskCount++
		}
	}
	if diskCount <= ClosedFileLimit {
		return entries
	}
	toDrop := diskCount - ClosedFileLimit
	filtered := make([]ClosedTab, 0, len(entries)-toDrop)
	for _, c := range entries {
		if c.Tab.FilePath != "" && toDrop > 0 {
			toDrop--
			continue
		}
		filtered = append(filtered, c)
	}
	return filtered
}

// Session is the full persisted application state stored in OS config dir.
type Session struct {
	Version        int          `json:"version"`
	ActiveTabID    int          `json:"activeTabId"`
	Tabs           []SessionTab `json:"tabs"`
	Settings       Settings     `json:"settings"`
	RecentlyClosed []ClosedTab  `json:"recentlyClosed,omitempty"`
}

// DefaultSessionPath returns the OS config path for MyGo Letters session storage
// (honoring LETTERS_SESSION_PATH when set, otherwise ~/Library/Application Support/Letters/mygo-session.json on macOS).
func DefaultSessionPath() (string, error) {
	if p := strings.TrimSpace(os.Getenv("LETTERS_SESSION_PATH")); p != "" {
		return p, nil
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "Letters", "mygo-session.json"), nil
}

// BackupPath returns the sibling backup path for a session file
// (e.g. mygo-session.json -> mygo-session.backup.json).
func BackupPath(path string) string {
	if path == "" {
		return ""
	}
	ext := filepath.Ext(path)
	base := strings.TrimSuffix(path, ext)
	return base + ".backup" + ext
}

// PreserveDamaged copies path to a timestamped sibling file
// (e.g. mygo-session.damaged-YYYYMMDDTHHMMSS.json, appending -2, -3 on collision).
func PreserveDamaged(path string, now time.Time) (string, error) {
	if strings.TrimSpace(path) == "" {
		return "", errors.New("empty session path")
	}
	if now.IsZero() {
		now = time.Now()
	}

	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}

	ext := filepath.Ext(path)
	base := strings.TrimSuffix(path, ext)
	stamp := now.Format("20060102T150405")

	for n := 1; ; n++ {
		var dst string
		if n == 1 {
			dst = fmt.Sprintf("%s.damaged-%s%s", base, stamp, ext)
		} else {
			dst = fmt.Sprintf("%s.damaged-%s-%d%s", base, stamp, n, ext)
		}

		f, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
		if err != nil {
			if errors.Is(err, os.ErrExist) {
				continue
			}
			return "", err
		}
		if _, err := f.Write(data); err != nil {
			_ = f.Close()
			_ = os.Remove(dst)
			return "", err
		}
		if err := f.Close(); err != nil {
			_ = os.Remove(dst)
			return "", err
		}
		return dst, nil
	}
}

// DefaultSession returns a fresh session with one empty Untitled tab.
func DefaultSession() Session {
	return Session{
		Version:     sessionVersion,
		ActiveTabID: 1,
		Tabs: []SessionTab{
			{
				ID:       1,
				Title:    DefaultTitle,
				Encoding: EncodingUTF8,
			},
		},
		Settings: DefaultSettings(),
	}
}

// Normalize validates and repairs a Session loaded from disk.
func (s *Session) Normalize() {
	s.Version = sessionVersion
	s.Settings = s.Settings.Normalize()

	if len(s.RecentlyClosed) > 0 {
		cleaned := make([]ClosedTab, 0, len(s.RecentlyClosed))
		for _, c := range s.RecentlyClosed {
			c.Tab.Title = SanitizeTabTitle(c.Tab.Title)
			c.Tab.FilePath = strings.TrimSpace(c.Tab.FilePath)
			c.Tab.Encoding = NormalizeEncoding(c.Tab.Encoding)
			if c.Tab.FilePath == "" {
				c.Tab.Dirty = false
				c.Tab.DeferredLoad = false
				c.Tab.DiskVersion = nil
				if c.Tab.Content == "" {
					continue
				}
			}
			if c.Index < 0 {
				c.Index = 0
			}
			cleaned = append(cleaned, c)
		}
		s.RecentlyClosed = trimClosedDiskFiles(cleaned)
	}

	if len(s.Tabs) == 0 {
		s.Tabs = []SessionTab{{ID: 1, Title: DefaultTitle, Encoding: EncodingUTF8}}
		s.ActiveTabID = 1
		return
	}

	seen := make(map[int]bool, len(s.Tabs))
	maxID := 0
	for i := range s.Tabs {
		if s.Tabs[i].ID > maxID {
			maxID = s.Tabs[i].ID
		}
	}
	for i := range s.Tabs {
		if s.Tabs[i].ID <= 0 || seen[s.Tabs[i].ID] {
			maxID++
			s.Tabs[i].ID = maxID
		}
		seen[s.Tabs[i].ID] = true
		s.Tabs[i].Title = SanitizeTabTitle(s.Tabs[i].Title)
		s.Tabs[i].FilePath = strings.TrimSpace(s.Tabs[i].FilePath)
		s.Tabs[i].Encoding = NormalizeEncoding(s.Tabs[i].Encoding)
		if s.Tabs[i].FilePath == "" {
			// Scratchpad tabs are always auto-saved in session storage and
			// do not carry disk-unsaved dirty, deferred load, or disk version state.
			s.Tabs[i].Dirty = false
			s.Tabs[i].DeferredLoad = false
			s.Tabs[i].DiskVersion = nil
		}
	}

	if !seen[s.ActiveTabID] {
		s.ActiveTabID = s.Tabs[0].ID
	}
}

// SessionLoad describes the result of resilient session loading, including any
// user-facing recovery notice and whether autosave must be suppressed.
type SessionLoad struct {
	Session       Session
	BackupBytes   []byte // raw bytes of a cleanly loaded session, to write to backup off-thread
	ProblemTitle  string
	ProblemDetail string
	ReadOnly      bool // true if damaged session couldn't be copied aside -> autosave must not overwrite
}

func parseSessionBytes(data []byte) (Session, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return Session{}, errors.New("session JSON must be an object")
	}
	var sess Session
	if err := json.Unmarshal(trimmed, &sess); err != nil {
		return Session{}, err
	}
	sess.Normalize()
	return sess, nil
}

func tryLoadBackup(path string) (Session, bool) {
	bpath := BackupPath(path)
	if bpath == "" {
		return Session{}, false
	}
	raw, err := os.ReadFile(bpath)
	if err != nil {
		return Session{}, false
	}
	sess, err := parseSessionBytes(raw)
	if err != nil {
		return Session{}, false
	}
	return sess, true
}

func recoverDamagedSession(path string) SessionLoad {
	if _, preserveErr := PreserveDamaged(path, time.Now()); preserveErr != nil {
		return SessionLoad{
			Session:       DefaultSession(),
			ReadOnly:      true,
			ProblemTitle:  "Couldn't restore your session",
			ProblemDetail: "Letters won't overwrite it, so changes made now won't be kept.",
		}
	}
	if backup, ok := tryLoadBackup(path); ok {
		return SessionLoad{
			Session:       backup,
			ProblemTitle:  "Session restored from backup",
			ProblemDetail: "The session file was damaged. A copy was kept.",
		}
	}
	return SessionLoad{
		Session:       DefaultSession(),
		ProblemTitle:  "Couldn't restore your session",
		ProblemDetail: "A copy of the damaged session was kept.",
	}
}

// LoadSessionSafe loads a session with backup recovery and damaged-file preservation.
func LoadSessionSafe(path string) SessionLoad {
	if strings.TrimSpace(path) == "" {
		return SessionLoad{Session: DefaultSession()}
	}

	raw, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			if backup, ok := tryLoadBackup(path); ok {
				return SessionLoad{
					Session:       backup,
					ProblemTitle:  "Session restored from backup",
					ProblemDetail: "The session file was missing.",
				}
			}
			return SessionLoad{Session: DefaultSession()}
		}
		return recoverDamagedSession(path)
	}

	sess, parseErr := parseSessionBytes(raw)
	if parseErr == nil {
		return SessionLoad{
			Session:     sess,
			BackupBytes: raw,
		}
	}
	return recoverDamagedSession(path)
}

// LoadSession reads and normalizes the saved session from path.
// If the file does not exist, it returns DefaultSession() with nil error.
func LoadSession(path string) (Session, error) {
	if path == "" {
		return DefaultSession(), nil
	}
	data, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return DefaultSession(), nil
		}
		return DefaultSession(), err
	}
	sess, err := parseSessionBytes(data)
	if err != nil {
		return DefaultSession(), err
	}
	return sess, nil
}

// SaveSession atomically writes sess as compact JSON to path inside the app config directory.
// It never writes to or modifies any user document filePath.
func SaveSession(path string, sess Session) error {
	if path == "" {
		return nil
	}
	sess.Normalize()
	data, err := json.Marshal(sess)
	if err != nil {
		return err
	}
	return WriteFileAtomic(path, data)
}
