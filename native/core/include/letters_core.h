#ifndef LETTERS_CORE_H
#define LETTERS_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Theme preferences */
#define LETTERS_THEME_AUTO 0
#define LETTERS_THEME_DARK 1
#define LETTERS_THEME_LIGHT 2

/* Font size bounds */
#define LETTERS_FONT_SIZE_MIN 12
#define LETTERS_FONT_SIZE_MAX 28
#define LETTERS_FONT_SIZE_DEFAULT 15

/* Font presets */
#define LETTERS_FONT_PRESET_SANS 0
#define LETTERS_FONT_PRESET_MONO 1
#define LETTERS_FONT_PRESET_SERIF 2

/* Text encodings */
#define LETTERS_ENCODING_UTF8 0
#define LETTERS_ENCODING_UTF8_BOM 1
#define LETTERS_ENCODING_UTF16_LE 2
#define LETTERS_ENCODING_UTF16_BE 3

/* Session load status */
#define LETTERS_LOAD_FRESH 0
#define LETTERS_LOAD_LOADED 1
#define LETTERS_LOAD_RECOVERED 2
#define LETTERS_LOAD_FAILED 3

/* Open loaded document outcome */
#define LETTERS_OPEN_ALREADY_OPEN 0
#define LETTERS_OPEN_REUSED_UNTOUCHED 1
#define LETTERS_OPEN_APPENDED 2

/* Save tab to disk outcome (-1 on error) */
#define LETTERS_SAVE_OK 0
#define LETTERS_SAVE_CONFLICT 1

/* On-disk status check */
#define LETTERS_DISK_STATUS_UNCHANGED 0
#define LETTERS_DISK_STATUS_CHANGED 1
#define LETTERS_DISK_STATUS_MISSING 2
#define LETTERS_DISK_STATUS_NOT_FILE_BACKED 3

/* Pop closed tab outcome */
#define LETTERS_CLOSED_EMPTY 0
#define LETTERS_CLOSED_REOPENED_SCRATCHPAD 1
#define LETTERS_CLOSED_NEEDS_DISK_LOAD 2

/* Disk file error codes */
#define LETTERS_FILE_ERR_OK 0
#define LETTERS_FILE_ERR_UNSUPPORTED_ENCODING 1
#define LETTERS_FILE_ERR_BINARY_CONTENT 2
#define LETTERS_FILE_ERR_FOLDER_MISSING 3
#define LETTERS_FILE_ERR_NOT_FOUND 4
#define LETTERS_FILE_ERR_IO 5

typedef struct LettersCore LettersCore;
typedef struct LettersLoadedDoc LettersLoadedDoc;

typedef struct LettersUtf16Range {
    size_t location;
    size_t length;
} LettersUtf16Range;

typedef struct LettersFindResult {
    LettersUtf16Range *ranges;
    size_t count;
    size_t active_index;
    bool has_active;
} LettersFindResult;

/* ============================================================================
 * Lifecycle
 * ============================================================================ */

/* Opens an engine backed by `path_utf8_or_null`, or the OS default
 * `core-session.json` path when NULL or empty. Always returns a valid handle.
 * Caller must release with `letters_core_free`. */
LettersCore *letters_core_open(const char *path_utf8_or_null);

/* Releases a handle returned by `letters_core_open`. Safe to pass NULL. */
void letters_core_free(LettersCore *ptr);

/* Releases any UTF-8 string returned by this library. Safe to pass NULL. */
void letters_core_string_free(char *str_ptr);

/* ============================================================================
 * Session status & persistence
 * ============================================================================ */

/* Returns LETTERS_LOAD_{FRESH,LOADED,RECOVERED,FAILED}. */
uint8_t letters_core_load_status(const LettersCore *ptr);

/* Number of malformed tab/history entries skipped during session load. */
size_t letters_core_load_skipped_entries(const LettersCore *ptr);

/* Owned path to the preserved damaged session copy, or NULL if none. */
char *letters_core_damaged_copy_path(const LettersCore *ptr);

/* Owned error message from a failed session load, or NULL if none. */
char *letters_core_load_error(const LettersCore *ptr);

/* Owned session file path, or NULL if in-memory only. */
char *letters_core_session_path(const LettersCore *ptr);

/* True if the session is read-only because a damaged session could not be preserved. */
bool letters_core_is_read_only(const LettersCore *ptr);

/* Thread-safe atomic save of the current session if dirty.
 * Safe to invoke from a background queue while the main thread edits state.
 * Returns 0 on success (including no-op when clean), -1 on error or NULL. */
int32_t letters_core_save(LettersCore *ptr);

/* Owned error message from the last failed `letters_core_save`, or NULL. */
char *letters_core_last_save_error(const LettersCore *ptr);

/* Atomically writes a copy of the session to `dest_path_utf8` (works even when read-only).
 * Returns 0 on success, -1 on error (populating `*out_err_msg` if non-NULL). */
int32_t letters_core_save_copy(
    const LettersCore *ptr,
    const char *dest_path_utf8,
    char **out_err_msg);

/* ============================================================================
 * Tabs (read)
 * ============================================================================ */

size_t letters_core_tab_count(const LettersCore *ptr);
size_t letters_core_active_index(const LettersCore *ptr);
uint64_t letters_core_tab_id(const LettersCore *ptr, size_t idx);

/* Returns an owned UTF-8 string (free with `letters_core_string_free`), or NULL
 * if `ptr` is NULL or `idx` is out of bounds. */
char *letters_core_tab_title(const LettersCore *ptr, size_t idx);
char *letters_core_tab_content(const LettersCore *ptr, size_t idx);

/* Returns the linked file path (owned UTF-8 string), or NULL for scratchpads / OOB. */
char *letters_core_tab_file_path(const LettersCore *ptr, size_t idx);

bool letters_core_tab_is_dirty(const LettersCore *ptr, size_t idx);

/* Returns LETTERS_ENCODING_{UTF8,UTF8_BOM,UTF16_LE,UTF16_BE}. */
uint8_t letters_core_tab_encoding(const LettersCore *ptr, size_t idx);

/* Writes the tab's last-edited Unix timestamp (seconds) to `*out_unix_secs` and returns true,
 * or returns false if unset / OOB. */
bool letters_core_tab_edited_at(const LettersCore *ptr, size_t idx, double *out_unix_secs);

uint64_t letters_core_tab_revision(const LettersCore *ptr, size_t idx);

/* Owned suggested filename for Save As, or NULL if OOB. */
char *letters_core_tab_suggested_filename(const LettersCore *ptr, size_t idx);

/* Returns the index of the open tab linked to `path_utf8` (excluding `excluding_tab_id`
 * when non-zero), or SIZE_MAX if none matches. */
size_t letters_core_tab_index_for_path(
    const LettersCore *ptr,
    const char *path_utf8,
    uint64_t excluding_tab_id);

size_t letters_core_closed_tab_count(const LettersCore *ptr);

/* ============================================================================
 * Tabs (mutate)
 * ============================================================================ */

/* Appends a fresh "Untitled" tab, selects it, and returns its id (0 on NULL). */
uint64_t letters_core_new_tab(LettersCore *ptr);

/* Selects the tab at `idx`. Returns true if `idx` is valid and active changed. */
bool letters_core_select_tab(LettersCore *ptr, size_t idx);

/* Selects the tab matching `tab_id`. Returns true if found and active changed. */
bool letters_core_select_tab_by_id(LettersCore *ptr, uint64_t tab_id);

/* Cmd+1..9 shortcut selection (9 jumps to the last tab). */
bool letters_core_select_tab_shortcut(LettersCore *ptr, uint8_t number_1_to_9);

/* Cycles to the next/previous tab with wrap-around. */
bool letters_core_select_next_tab(LettersCore *ptr);
bool letters_core_select_prev_tab(LettersCore *ptr);

/* Renames `tab_id` (sanitizing newlines/whitespace; empty falls back to "Untitled"). */
bool letters_core_rename_tab(LettersCore *ptr, uint64_t tab_id, const char *title_utf8);

/* Moves `tab_id` to `to_index` (clamped), keeping the active tab selected. */
bool letters_core_move_tab(LettersCore *ptr, uint64_t tab_id, size_t to_index);

/* Closes the tab at `idx`. If it is the last remaining tab, replaces it with a
 * fresh empty "Untitled" tab. Returns false if `ptr` is NULL or `idx` is invalid. */
bool letters_core_close_tab(LettersCore *ptr, size_t idx);

/* Closes all tabs listed in `tab_ids[0..count]`, recording them in closed tab history.
 * Returns the number of tabs closed. */
size_t letters_core_close_tabs(LettersCore *ptr, const uint64_t *tab_ids, size_t count);

/* Pops the most recently closed tab:
 * - LETTERS_CLOSED_EMPTY (0): history empty.
 * - LETTERS_CLOSED_REOPENED_SCRATCHPAD (1): reopened & activated; `*out_tab_id` set.
 * - LETTERS_CLOSED_NEEDS_DISK_LOAD (2): file-backed entry popped; `*out_file_path` (owned)
 *   and `*out_target_index` set. */
int32_t letters_core_pop_closed_tab(
    LettersCore *ptr,
    uint64_t *out_tab_id,
    char **out_file_path,
    size_t *out_target_index);

/* Replaces the UTF-8 content of the tab with `tab_id` (NULL treated as "").
 * Returns true if the tab was found. */
bool letters_core_set_tab_content(LettersCore *ptr, uint64_t tab_id, const char *utf8);

/* ============================================================================
 * Disk File I/O (off-lock safe for background threads)
 * ============================================================================ */

/* Reads and decodes a plain-text file from disk. Returns NULL on error and populates
 * `*out_err_code` (LETTERS_FILE_ERR_*) and `*out_err_msg` (owned).
 * Release non-NULL results with `letters_core_loaded_doc_free`. */
LettersLoadedDoc *letters_core_disk_read(
    const char *path_utf8,
    int32_t *out_err_code,
    char **out_err_msg);

/* Releases a `LettersLoadedDoc`. Safe to pass NULL. */
void letters_core_loaded_doc_free(LettersLoadedDoc *doc);

/* Opens `doc` for `path_utf8`. Returns LETTERS_OPEN_{ALREADY_OPEN,REUSED_UNTOUCHED,APPENDED},
 * or -1 on invalid arguments. Sets `*out_tab_id` and `*out_index` when non-NULL. */
int32_t letters_core_open_loaded_doc(
    LettersCore *ptr,
    const char *path_utf8,
    const LettersLoadedDoc *doc,
    uint64_t *out_tab_id,
    size_t *out_index);

/* Inserts `doc` at `target_index` (or activates an already-linked tab). Returns tab id (0 on error). */
uint64_t letters_core_insert_loaded_doc_at(
    LettersCore *ptr,
    const char *path_utf8,
    const LettersLoadedDoc *doc,
    size_t target_index);

bool letters_core_tab_version_matches_doc(
    const LettersCore *ptr,
    uint64_t tab_id,
    const LettersLoadedDoc *doc);

bool letters_core_tab_content_matches_doc(
    const LettersCore *ptr,
    uint64_t tab_id,
    const LettersLoadedDoc *doc);

bool letters_core_reload_tab_from_doc(
    LettersCore *ptr,
    uint64_t tab_id,
    const LettersLoadedDoc *doc);

bool letters_core_update_tab_baseline_from_doc(
    LettersCore *ptr,
    uint64_t tab_id,
    const LettersLoadedDoc *doc);

bool letters_core_mark_tab_disk_missing(LettersCore *ptr, uint64_t tab_id);

/* Stats the tab's linked file off-lock and returns LETTERS_DISK_STATUS_*. */
int32_t letters_core_tab_check_disk_status(const LettersCore *ptr, uint64_t tab_id);

/* Writes `tab_id` to `dest_path_or_null` (or its linked path when NULL/empty) off-lock.
 * Returns LETTERS_SAVE_OK (0), LETTERS_SAVE_CONFLICT (1), or -1 on error (`*out_err_msg` set). */
int32_t letters_core_disk_save_tab(
    LettersCore *ptr,
    uint64_t tab_id,
    const char *dest_path_or_null,
    bool overwrite,
    char **out_err_msg);

/* ============================================================================
 * Settings
 * ============================================================================ */

/* Returns LETTERS_THEME_AUTO (0), LETTERS_THEME_DARK (1), or LETTERS_THEME_LIGHT (2). */
uint8_t letters_core_theme(const LettersCore *ptr);
void letters_core_set_theme(LettersCore *ptr, uint8_t theme);

/* Returns font size clamped to [12, 28] (default 15). */
uint8_t letters_core_font_size(const LettersCore *ptr);

/* Clamps `size` (0 -> 15, else [12, 28]), updates the setting, and returns the clamped size. */
uint8_t letters_core_set_font_size(LettersCore *ptr, uint8_t size);
uint8_t letters_core_zoom_in(LettersCore *ptr);
uint8_t letters_core_zoom_out(LettersCore *ptr);
uint8_t letters_core_zoom_reset(LettersCore *ptr);

/* Returns LETTERS_FONT_PRESET_{SANS,MONO,SERIF}. */
uint8_t letters_core_font_preset(const LettersCore *ptr);
void letters_core_set_font_preset(LettersCore *ptr, uint8_t preset);

/* Owned custom font family name (trimmed), or NULL if `ptr` is NULL. */
char *letters_core_custom_font(const LettersCore *ptr);
void letters_core_set_custom_font(LettersCore *ptr, const char *utf8);

bool letters_core_spellcheck(const LettersCore *ptr);
void letters_core_set_spellcheck(LettersCore *ptr, bool enabled);

/* ============================================================================
 * Find & Stats
 * ============================================================================ */

/* Case-insensitive UTF-16 search in `tab_id`'s content. Release with `letters_core_find_result_free`. */
LettersFindResult letters_core_find_in_tab(
    const LettersCore *ptr,
    uint64_t tab_id,
    const char *query_utf8,
    size_t preferred_caret_utf16);

void letters_core_find_result_free(LettersFindResult res);

size_t letters_core_tab_utf16_len(const LettersCore *ptr, uint64_t tab_id);
size_t letters_core_tab_word_count(const LettersCore *ptr, uint64_t tab_id);

#ifdef __cplusplus
}
#endif

#endif /* LETTERS_CORE_H */
