package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
)

const sessionVersion = 1

// SessionTab is the persisted representation of a single tab.
type SessionTab struct {
	ID       int    `json:"id"`
	Title    string `json:"title"`
	Content  string `json:"content"`
	FilePath string `json:"filePath,omitempty"`
	Dirty    bool   `json:"dirty,omitempty"`
}

// Session is the full persisted application state stored in OS config dir.
type Session struct {
	Version     int          `json:"version"`
	ActiveTabID int          `json:"activeTabId"`
	Tabs        []SessionTab `json:"tabs"`
	Settings    Settings     `json:"settings"`
}

// DefaultSessionPath returns the OS config path for Letters session storage
// (e.g. ~/Library/Application Support/Letters/session.json on macOS).
func DefaultSessionPath() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "Letters", "session.json"), nil
}

// DefaultSession returns a fresh session with one empty Untitled tab.
func DefaultSession() Session {
	return Session{
		Version:     sessionVersion,
		ActiveTabID: 1,
		Tabs: []SessionTab{
			{
				ID:    1,
				Title: DefaultTitle,
			},
		},
		Settings: DefaultSettings(),
	}
}

// Normalize validates and repairs a Session loaded from disk.
func (s *Session) Normalize() {
	s.Version = sessionVersion
	s.Settings = s.Settings.Normalize()

	if len(s.Tabs) == 0 {
		s.Tabs = []SessionTab{{ID: 1, Title: DefaultTitle}}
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
		if s.Tabs[i].FilePath == "" {
			// Scratchpad tabs are always auto-saved in session storage and
			// do not show a disk-unsaved dirty dot.
			s.Tabs[i].Dirty = false
		}
	}

	if !seen[s.ActiveTabID] {
		s.ActiveTabID = s.Tabs[0].ID
	}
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
	var sess Session
	if err := json.Unmarshal(data, &sess); err != nil {
		return DefaultSession(), err
	}
	sess.Normalize()
	return sess, nil
}

// SaveSession atomically writes sess to path inside the app config directory.
// It never writes to or modifies any user document filePath.
func SaveSession(path string, sess Session) error {
	if path == "" {
		return nil
	}
	sess.Normalize()
	data, err := json.MarshalIndent(sess, "", "  ")
	if err != nil {
		return err
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, "session-*.json.tmp")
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

// ReadDiskFile reads a UTF-8 plain-text document from disk.
func ReadDiskFile(path string) (string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// WriteDiskFile writes a plain-text document to disk explicitly (only on Save / Save As).
func WriteDiskFile(path, content string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	return os.WriteFile(path, []byte(content), 0o644)
}
