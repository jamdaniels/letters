#ifndef LETTERS_CORE_H
#define LETTERS_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LETTERS_THEME_AUTO 0
#define LETTERS_THEME_DARK 1
#define LETTERS_THEME_LIGHT 2

#define LETTERS_FONT_SIZE_MIN 12
#define LETTERS_FONT_SIZE_MAX 28
#define LETTERS_FONT_SIZE_DEFAULT 15

typedef struct LettersCore LettersCore;

/* Lifecycle */

/* Opens an engine backed by `path_utf8_or_null`, or the OS default
 * `core-session.json` path when NULL or empty. Always returns a valid handle.
 * Caller must release with `letters_core_free`. */
LettersCore *letters_core_open(const char *path_utf8_or_null);

/* Releases a handle returned by `letters_core_open`. Safe to pass NULL. */
void letters_core_free(LettersCore *ptr);

/* Releases a string returned by `letters_core_tab_title` or
 * `letters_core_tab_content`. Safe to pass NULL. */
void letters_core_string_free(char *str_ptr);

/* Tabs (read) */

size_t letters_core_tab_count(const LettersCore *ptr);
size_t letters_core_active_index(const LettersCore *ptr);
uint64_t letters_core_tab_id(const LettersCore *ptr, size_t idx);

/* Returns an owned UTF-8 string (free with `letters_core_string_free`), or NULL
 * if `ptr` is NULL or `idx` is out of bounds. */
char *letters_core_tab_title(const LettersCore *ptr, size_t idx);
char *letters_core_tab_content(const LettersCore *ptr, size_t idx);

/* Tabs (mutate) */

/* Appends a fresh "Untitled" tab, selects it, and returns its id (0 on NULL). */
uint64_t letters_core_new_tab(LettersCore *ptr);

/* Selects the tab at `idx`. Returns true if `idx` is valid and active changed. */
bool letters_core_select_tab(LettersCore *ptr, size_t idx);

/* Closes the tab at `idx`. If it is the last remaining tab, replaces it with a
 * fresh empty "Untitled" tab. Returns false if `ptr` is NULL or `idx` is invalid. */
bool letters_core_close_tab(LettersCore *ptr, size_t idx);

/* Replaces the UTF-8 content of the tab with `tab_id` (NULL treated as "").
 * Returns true if the tab was found. */
bool letters_core_set_tab_content(LettersCore *ptr, uint64_t tab_id, const char *utf8);

/* Settings */

/* Returns LETTERS_THEME_AUTO (0), LETTERS_THEME_DARK (1), or LETTERS_THEME_LIGHT (2). */
uint8_t letters_core_theme(const LettersCore *ptr);
void letters_core_set_theme(LettersCore *ptr, uint8_t theme);

/* Returns font size clamped to [12, 28] (default 15). */
uint8_t letters_core_font_size(const LettersCore *ptr);

/* Clamps `size` to [12, 28], updates the setting, and returns the clamped size. */
uint8_t letters_core_set_font_size(LettersCore *ptr, uint8_t size);

/* Persistence */

/* Thread-safe atomic save of the current session if dirty.
 * Safe to invoke from a background queue while the main thread edits state.
 * Returns 0 on success (including no-op when clean), -1 on error or NULL. */
int32_t letters_core_save(LettersCore *ptr);

#ifdef __cplusplus
}
#endif

#endif /* LETTERS_CORE_H */
