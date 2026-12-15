package main

import "time"

// FormatEditedShort formats a compact relative last-edited timestamp using now's location:
// "15:04" (today), "Yesterday, 15:04", "Mon, 15:04" (2-6 days ago), or "2 Jan 2006"
// (7+ days ago or future clock skew).
func FormatEditedShort(edited, now time.Time) string {
	loc := now.Location()
	e := edited.In(loc)
	n := now.In(loc)

	ey, em, ed := e.Date()
	ny, nm, nd := n.Date()
	editedDays := time.Date(ey, em, ed, 0, 0, 0, 0, time.UTC).Unix() / 86400
	nowDays := time.Date(ny, nm, nd, 0, 0, 0, 0, time.UTC).Unix() / 86400
	daysAgo := nowDays - editedDays

	switch {
	case daysAgo == 0:
		return e.Format("15:04")
	case daysAgo == 1:
		return "Yesterday, " + e.Format("15:04")
	case daysAgo >= 2 && daysAgo <= 6:
		return e.Format("Mon, 15:04")
	default:
		return e.Format("2 Jan 2006")
	}
}

// FormatEditedFull formats a full human-readable last-edited tooltip timestamp,
// e.g. "Edited Sunday, 13 December 2026, 09:05".
func FormatEditedFull(edited time.Time) string {
	return "Edited " + edited.Format("Monday, 2 January 2006, 15:04")
}

// NextLocalMidnight returns the duration from now until the next midnight in now's
// location, clamped to at least 1 second. Uses wall-clock date arithmetic so DST
// transitions are handled accurately.
func NextLocalMidnight(now time.Time) time.Duration {
	y, m, d := now.Date()
	next := time.Date(y, m, d+1, 0, 0, 0, 0, now.Location())
	dur := next.Sub(now)
	if dur < time.Second {
		return time.Second
	}
	return dur
}
