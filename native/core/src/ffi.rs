//! C ABI wrapper (`letters_core.h`) over `Engine`, disk I/O, Find, and text stats.
//!
//! Thread-safe: `LettersCore` protects `Engine` with a `Mutex` and serializes session writes with
//! a separate `io_lock` so disk I/O never blocks main-thread typing or UI reads.

use std::ffi::{CStr, CString, c_char};
use std::path::{Path, PathBuf};
use std::ptr;
use std::sync::{Mutex, MutexGuard};

use crate::file_io::{self, LoadedDocument};
use crate::find::{self, Utf16Range};
use crate::model::{
    DEFAULT_FONT_SIZE, FontPreset, MAX_FONT_SIZE, MIN_FONT_SIZE, Settings, Tab, TextEncoding,
    ThemePref,
};
use crate::session::{self, SessionLoadStatus};
use crate::stats;
use crate::{Engine, OpenFileOutcome};

pub const LETTERS_OPEN_ALREADY_OPEN: i32 = 0;
pub const LETTERS_OPEN_REUSED_UNTOUCHED: i32 = 1;
pub const LETTERS_OPEN_APPENDED: i32 = 2;

pub const LETTERS_SAVE_OK: i32 = 0;
pub const LETTERS_SAVE_CONFLICT: i32 = 1;

pub const LETTERS_DISK_STATUS_UNCHANGED: i32 = 0;
pub const LETTERS_DISK_STATUS_CHANGED: i32 = 1;
pub const LETTERS_DISK_STATUS_MISSING: i32 = 2;
pub const LETTERS_DISK_STATUS_NOT_FILE_BACKED: i32 = 3;

pub const LETTERS_CLOSED_EMPTY: i32 = 0;
pub const LETTERS_CLOSED_REOPENED_SCRATCHPAD: i32 = 1;
pub const LETTERS_CLOSED_NEEDS_DISK_LOAD: i32 = 2;

pub const LETTERS_FILE_ERR_OK: i32 = 0;
pub const LETTERS_FILE_ERR_NOT_FOUND: i32 = 4;

/// Opaque FFI handle owning a thread-safe `Engine`.
pub struct LettersCore {
    engine: Mutex<Engine>,
    io_lock: Mutex<()>,
    last_save_error: Mutex<Option<String>>,
}

/// Opaque FFI handle wrapping a `LoadedDocument` read off-lock.
pub struct LettersLoadedDoc {
    inner: LoadedDocument,
}

/// C-compatible UTF-16 code-unit range (`location`, `length`).
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LettersUtf16Range {
    pub location: usize,
    pub length: usize,
}

impl From<Utf16Range> for LettersUtf16Range {
    fn from(r: Utf16Range) -> Self {
        Self {
            location: r.location,
            length: r.length,
        }
    }
}

/// C-compatible Find result. Caller must release with `letters_core_find_result_free`.
#[repr(C)]
#[derive(Debug)]
pub struct LettersFindResult {
    pub ranges: *mut LettersUtf16Range,
    pub count: usize,
    pub active_index: usize,
    pub has_active: bool,
}

impl LettersFindResult {
    const fn empty() -> Self {
        Self {
            ranges: ptr::null_mut(),
            count: 0,
            active_index: 0,
            has_active: false,
        }
    }
}

impl LettersCore {
    fn lock_engine(&self) -> MutexGuard<'_, Engine> {
        self.engine.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn lock_io(&self) -> MutexGuard<'_, ()> {
        self.io_lock.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn lock_last_save_error(&self) -> MutexGuard<'_, Option<String>> {
        self.last_save_error
            .lock()
            .unwrap_or_else(|e| e.into_inner())
    }
}

fn to_c_string(s: &str) -> *mut c_char {
    let c_string = match CString::new(s) {
        Ok(cs) => cs,
        Err(_) => {
            let stripped: Vec<u8> = s.bytes().filter(|&b| b != 0).collect();
            CString::new(stripped).expect("NUL bytes were stripped")
        }
    };
    c_string.into_raw()
}

/// # Safety
/// If `ptr` is non-null, it must point to a valid NUL-terminated C string.
unsafe fn c_str_to_string(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: Caller guarantees `ptr` is a valid NUL-terminated C string.
    Some(
        unsafe { CStr::from_ptr(ptr) }
            .to_string_lossy()
            .into_owned(),
    )
}

/// # Safety
/// If `out` is non-null, it must be a valid writable pointer.
unsafe fn write_out_string(out: *mut *mut c_char, msg: Option<&str>) {
    if !out.is_null() {
        // SAFETY: Caller guarantees `out` is valid for writes.
        unsafe {
            *out = msg.map_or(ptr::null_mut(), to_c_string);
        }
    }
}

// ============================================================================
// Lifecycle
// ============================================================================

/// Opens an engine backed by `path_utf8_or_null`, or the OS default `core-session.json` path
/// when null or empty. Always returns a valid handle that must be released with `letters_core_free`.
///
/// # Safety
/// If `path_utf8_or_null` is non-null, it must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_open(path_utf8_or_null: *const c_char) -> *mut LettersCore {
    let session_path = match unsafe { c_str_to_string(path_utf8_or_null) } {
        Some(s) if !s.is_empty() => Some(PathBuf::from(s)),
        _ => session::default_session_path(),
    };

    let core = LettersCore {
        engine: Mutex::new(Engine::load_or_default(session_path)),
        io_lock: Mutex::new(()),
        last_save_error: Mutex::new(None),
    };
    Box::into_raw(Box::new(core))
}

/// Releases a handle returned by `letters_core_open`. Safe to pass null.
///
/// # Safety
/// `ptr` must be null or a live pointer previously returned by `letters_core_open` and not yet freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_free(ptr: *mut LettersCore) {
    if ptr.is_null() {
        return;
    }
    // SAFETY: Caller transfers unique ownership of a handle from `letters_core_open`.
    drop(unsafe { Box::from_raw(ptr) });
}

/// Releases a string returned by any `letters_core_*` getter or error out-parameter. Safe to pass null.
///
/// # Safety
/// `str_ptr` must be null or a pointer previously returned by this library.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_string_free(str_ptr: *mut c_char) {
    if str_ptr.is_null() {
        return;
    }
    // SAFETY: Caller returns a raw CString pointer previously created by `to_c_string`.
    drop(unsafe { CString::from_raw(str_ptr) });
}

// ============================================================================
// Session status & persistence
// ============================================================================

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_load_status(ptr: *const LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return SessionLoadStatus::Fresh.to_u8();
    };
    core.lock_engine().load_status().to_u8()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_load_skipped_entries(ptr: *const LettersCore) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().load_skipped_entries()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_damaged_copy_path(ptr: *const LettersCore) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_engine()
        .damaged_copy_path()
        .map_or(ptr::null_mut(), |p| to_c_string(&p.to_string_lossy()))
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_load_error(ptr: *const LettersCore) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_engine()
        .load_error()
        .map_or(ptr::null_mut(), to_c_string)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_session_path(ptr: *const LettersCore) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_engine()
        .session_path()
        .map_or(ptr::null_mut(), |p| to_c_string(&p.to_string_lossy()))
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_is_read_only(ptr: *const LettersCore) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().is_read_only()
}

/// Thread-safe atomic save of the current session if dirty.
///
/// Safe to invoke from a background queue while the main thread edits state.
/// Returns `0` on success (including no-op when clean), `-1` on error or null.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_save(ptr: *mut LettersCore) -> i32 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return -1;
    };
    let _io = core.lock_io();
    let job = {
        let mut engine = core.lock_engine();
        engine.take_pending_save()
    };
    match job {
        Err(err) => {
            *core.lock_last_save_error() = Some(err);
            -1
        }
        Ok(None) => {
            *core.lock_last_save_error() = None;
            0
        }
        Ok(Some((path, snapshot))) => match session::save_session_to(&path, &snapshot) {
            Ok(()) => {
                *core.lock_last_save_error() = None;
                0
            }
            Err(err) => {
                core.lock_engine().mark_dirty();
                *core.lock_last_save_error() = Some(err);
                -1
            }
        },
    }
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_last_save_error(ptr: *const LettersCore) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_last_save_error()
        .as_deref()
        .map_or(ptr::null_mut(), to_c_string)
}

/// Atomically exports a copy of the session to `dest_path_utf8` (works even in read-only mode).
/// Returns `0` on success, `-1` on error.
///
/// # Safety
/// `ptr` must be null or valid; `dest_path_utf8` must be null or a valid C string;
/// `out_err_msg` must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_save_copy(
    ptr: *const LettersCore,
    dest_path_utf8: *const c_char,
    out_err_msg: *mut *mut c_char,
) -> i32 {
    unsafe { write_out_string(out_err_msg, None) };
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        unsafe { write_out_string(out_err_msg, Some("Invalid handle")) };
        return -1;
    };
    let Some(dest) = (unsafe { c_str_to_string(dest_path_utf8) }).filter(|s| !s.is_empty()) else {
        unsafe { write_out_string(out_err_msg, Some("Destination path is empty")) };
        return -1;
    };
    let snapshot = core.lock_engine().snapshot();
    match session::save_session_copy(Path::new(&dest), &snapshot) {
        Ok(()) => 0,
        Err(err) => {
            unsafe { write_out_string(out_err_msg, Some(&err)) };
            -1
        }
    }
}

// ============================================================================
// Tabs (read)
// ============================================================================

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_count(ptr: *const LettersCore) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().tab_count()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_active_index(ptr: *const LettersCore) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().active_index()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_id(ptr: *const LettersCore, idx: usize) -> u64 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().tab(idx).map_or(0, |t| t.id)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_title(
    ptr: *const LettersCore,
    idx: usize,
) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_engine()
        .tab(idx)
        .map_or(ptr::null_mut(), |t| to_c_string(&t.title))
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_content(
    ptr: *const LettersCore,
    idx: usize,
) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_engine()
        .tab(idx)
        .map_or(ptr::null_mut(), |t| to_c_string(&t.content))
}

/// Returns the linked file path of tab `idx` (owned UTF-8 string), or NULL for scratchpads / OOB.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_file_path(
    ptr: *const LettersCore,
    idx: usize,
) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_engine()
        .tab(idx)
        .and_then(|t| t.file_path.as_deref())
        .map_or(ptr::null_mut(), to_c_string)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_is_dirty(ptr: *const LettersCore, idx: usize) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().tab(idx).is_some_and(|t| t.dirty)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_encoding(ptr: *const LettersCore, idx: usize) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return TextEncoding::Utf8.to_u8();
    };
    core.lock_engine()
        .tab(idx)
        .map_or(TextEncoding::Utf8.to_u8(), |t| t.encoding.to_u8())
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle; `out_unix_secs` must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_edited_at(
    ptr: *const LettersCore,
    idx: usize,
    out_unix_secs: *mut f64,
) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    let Some(secs) = core.lock_engine().tab(idx).and_then(|t| t.edited_at_secs) else {
        return false;
    };
    if !out_unix_secs.is_null() {
        unsafe { *out_unix_secs = secs };
    }
    true
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_revision(ptr: *const LettersCore, idx: usize) -> u64 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().tab(idx).map_or(0, |t| t.revision)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_suggested_filename(
    ptr: *const LettersCore,
    idx: usize,
) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    core.lock_engine().tab(idx).map_or(ptr::null_mut(), |t| {
        to_c_string(&t.suggested_save_filename())
    })
}

/// Returns the index of the tab linked to `path_utf8` (excluding `excluding_tab_id` when non-zero),
/// or `SIZE_MAX` if none matches.
///
/// # Safety
/// `ptr` must be null or valid; `path_utf8` must be null or a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_index_for_path(
    ptr: *const LettersCore,
    path_utf8: *const c_char,
    excluding_tab_id: u64,
) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return usize::MAX;
    };
    let Some(path) = (unsafe { c_str_to_string(path_utf8) }).filter(|s| !s.is_empty()) else {
        return usize::MAX;
    };
    let excluded = (excluding_tab_id != 0).then_some(excluding_tab_id);
    core.lock_engine()
        .index_of_tab_linked_to(Path::new(&path), excluded)
        .unwrap_or(usize::MAX)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_closed_tab_count(ptr: *const LettersCore) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().closed_tabs().len()
}

// ============================================================================
// Tabs (mutate)
// ============================================================================

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_new_tab(ptr: *mut LettersCore) -> u64 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().new_tab()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_select_tab(ptr: *mut LettersCore, idx: usize) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().select_tab(idx)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_select_tab_by_id(ptr: *mut LettersCore, tab_id: u64) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().select_tab_by_id(tab_id)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_select_tab_shortcut(
    ptr: *mut LettersCore,
    number_1_to_9: u8,
) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().select_tab_shortcut(number_1_to_9)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_select_next_tab(ptr: *mut LettersCore) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().select_next_tab()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_select_prev_tab(ptr: *mut LettersCore) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().select_prev_tab()
}

/// # Safety
/// `ptr` must be null or valid; `title_utf8` must be null or a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_rename_tab(
    ptr: *mut LettersCore,
    tab_id: u64,
    title_utf8: *const c_char,
) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    let raw = unsafe { c_str_to_string(title_utf8) }.unwrap_or_default();
    core.lock_engine().rename_tab(tab_id, &raw)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_move_tab(
    ptr: *mut LettersCore,
    tab_id: u64,
    to_index: usize,
) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().move_tab(tab_id, to_index)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_close_tab(ptr: *mut LettersCore, idx: usize) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().close_tab(idx)
}

/// # Safety
/// `ptr` must be null or valid; if `count > 0`, `tab_ids` must point to `count` valid `u64` values.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_close_tabs(
    ptr: *mut LettersCore,
    tab_ids: *const u64,
    count: usize,
) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    if tab_ids.is_null() || count == 0 {
        return 0;
    }
    // SAFETY: Caller guarantees `tab_ids` points to `count` valid `u64` entries.
    let ids = unsafe { std::slice::from_raw_parts(tab_ids, count) };
    core.lock_engine().close_tabs(ids).len()
}

/// Pops the most recently closed tab.
/// - `LETTERS_CLOSED_EMPTY` (0): history is empty.
/// - `LETTERS_CLOSED_REOPENED_SCRATCHPAD` (1): scratchpad reopened & activated; `*out_tab_id` set.
/// - `LETTERS_CLOSED_NEEDS_DISK_LOAD` (2): file-backed entry popped; `*out_file_path` (owned) and
///   `*out_target_index` set.
///
/// # Safety
/// `ptr` must be null or valid; out pointers must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_pop_closed_tab(
    ptr: *mut LettersCore,
    out_tab_id: *mut u64,
    out_file_path: *mut *mut c_char,
    out_target_index: *mut usize,
) -> i32 {
    if !out_tab_id.is_null() {
        unsafe { *out_tab_id = 0 };
    }
    unsafe { write_out_string(out_file_path, None) };
    if !out_target_index.is_null() {
        unsafe { *out_target_index = 0 };
    }

    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return LETTERS_CLOSED_EMPTY;
    };
    let mut engine = core.lock_engine();
    let Some(entry) = engine.pop_closed_tab() else {
        return LETTERS_CLOSED_EMPTY;
    };

    if let Some(path) = entry.tab.file_path {
        unsafe { write_out_string(out_file_path, Some(&path)) };
        if !out_target_index.is_null() {
            unsafe { *out_target_index = entry.index };
        }
        LETTERS_CLOSED_NEEDS_DISK_LOAD
    } else {
        let tab = entry.tab.into_tab(0);
        let id = engine.insert_tab_at(tab, entry.index);
        if !out_tab_id.is_null() {
            unsafe { *out_tab_id = id };
        }
        if !out_target_index.is_null() {
            unsafe { *out_target_index = engine.active_index() };
        }
        LETTERS_CLOSED_REOPENED_SCRATCHPAD
    }
}

/// Replaces the UTF-8 content of the tab with `tab_id` (null `utf8` is treated as `""`).
/// Returns `true` if the tab was found.
///
/// # Safety
/// `ptr` must be null or valid; `utf8` must be null or a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_tab_content(
    ptr: *mut LettersCore,
    tab_id: u64,
    utf8: *const c_char,
) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    if utf8.is_null() {
        return core.lock_engine().set_tab_content(tab_id, "");
    }
    // SAFETY: Caller guarantees non-null pointer is a valid NUL-terminated C string.
    let content = unsafe { CStr::from_ptr(utf8) }.to_string_lossy();
    core.lock_engine().set_tab_content(tab_id, content.as_ref())
}

// ============================================================================
// Disk File I/O
// ============================================================================

/// Reads and decodes a plain-text file from `path_utf8`. Safe to call from any background thread.
/// Returns NULL on error and populates `out_err_code` and `out_err_msg` (free with `letters_core_string_free`).
/// Caller must release non-null return value with `letters_core_loaded_doc_free`.
///
/// # Safety
/// `path_utf8` must be null or a valid C string; out pointers must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_disk_read(
    path_utf8: *const c_char,
    out_err_code: *mut i32,
    out_err_msg: *mut *mut c_char,
) -> *mut LettersLoadedDoc {
    if !out_err_code.is_null() {
        unsafe { *out_err_code = LETTERS_FILE_ERR_OK };
    }
    unsafe { write_out_string(out_err_msg, None) };

    let Some(path) = (unsafe { c_str_to_string(path_utf8) }).filter(|s| !s.is_empty()) else {
        if !out_err_code.is_null() {
            unsafe { *out_err_code = LETTERS_FILE_ERR_NOT_FOUND };
        }
        unsafe { write_out_string(out_err_msg, Some("The file could not be found.")) };
        return ptr::null_mut();
    };

    match file_io::read_document(Path::new(&path)) {
        Ok(doc) => Box::into_raw(Box::new(LettersLoadedDoc { inner: doc })),
        Err(err) => {
            if !out_err_code.is_null() {
                unsafe { *out_err_code = err.error_code() };
            }
            unsafe { write_out_string(out_err_msg, Some(&err.to_string())) };
            ptr::null_mut()
        }
    }
}

/// Releases a `LettersLoadedDoc` returned by `letters_core_disk_read`. Safe to pass null.
///
/// # Safety
/// `doc` must be null or a live pointer previously returned by `letters_core_disk_read`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_loaded_doc_free(doc: *mut LettersLoadedDoc) {
    if doc.is_null() {
        return;
    }
    // SAFETY: Caller transfers unique ownership of a handle from `letters_core_disk_read`.
    drop(unsafe { Box::from_raw(doc) });
}

/// Opens a previously loaded document into `ptr`.
/// Returns `LETTERS_OPEN_ALREADY_OPEN` (0), `LETTERS_OPEN_REUSED_UNTOUCHED` (1),
/// `LETTERS_OPEN_APPENDED` (2), or `-1` on invalid arguments.
///
/// # Safety
/// `ptr`, `doc` must be null or valid handles; `path_utf8` must be null or a valid C string;
/// out pointers must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_open_loaded_doc(
    ptr: *mut LettersCore,
    path_utf8: *const c_char,
    doc: *const LettersLoadedDoc,
    out_tab_id: *mut u64,
    out_index: *mut usize,
) -> i32 {
    if !out_tab_id.is_null() {
        unsafe { *out_tab_id = 0 };
    }
    if !out_index.is_null() {
        unsafe { *out_index = 0 };
    }

    let (Some(core), Some(doc)) = (unsafe { ptr.as_ref() }, unsafe { doc.as_ref() }) else {
        return -1;
    };
    let Some(path) = (unsafe { c_str_to_string(path_utf8) }).filter(|s| !s.is_empty()) else {
        return -1;
    };

    let mut engine = core.lock_engine();
    match engine.open_loaded_file(Path::new(&path), &doc.inner) {
        OpenFileOutcome::AlreadyOpen(idx) => {
            if !out_tab_id.is_null() {
                unsafe { *out_tab_id = engine.tab(idx).map_or(0, |t| t.id) };
            }
            if !out_index.is_null() {
                unsafe { *out_index = idx };
            }
            LETTERS_OPEN_ALREADY_OPEN
        }
        OpenFileOutcome::ReusedUntouched { old_id, index } => {
            if !out_tab_id.is_null() {
                unsafe { *out_tab_id = old_id };
            }
            if !out_index.is_null() {
                unsafe { *out_index = index };
            }
            LETTERS_OPEN_REUSED_UNTOUCHED
        }
        OpenFileOutcome::Appended { id, index } => {
            if !out_tab_id.is_null() {
                unsafe { *out_tab_id = id };
            }
            if !out_index.is_null() {
                unsafe { *out_index = index };
            }
            LETTERS_OPEN_APPENDED
        }
    }
}

/// Inserts a loaded document at `target_index` (clamped) and activates it, or activates the
/// existing tab if the file is already open. Returns the tab id (0 on invalid arguments).
///
/// # Safety
/// `ptr`, `doc` must be null or valid handles; `path_utf8` must be null or a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_insert_loaded_doc_at(
    ptr: *mut LettersCore,
    path_utf8: *const c_char,
    doc: *const LettersLoadedDoc,
    target_index: usize,
) -> u64 {
    let (Some(core), Some(doc)) = (unsafe { ptr.as_ref() }, unsafe { doc.as_ref() }) else {
        return 0;
    };
    let Some(path) = (unsafe { c_str_to_string(path_utf8) }).filter(|s| !s.is_empty()) else {
        return 0;
    };

    let mut engine = core.lock_engine();
    let path_ref = Path::new(&path);
    if let Some(existing) = engine.index_of_tab_linked_to(path_ref, None) {
        engine.select_tab(existing);
        return engine.tab(existing).map_or(0, |t| t.id);
    }

    let tab = Tab::from_loaded_document(0, path_ref, &doc.inner);
    engine.insert_tab_at(tab, target_index)
}

/// # Safety
/// `ptr` and `doc` must be null or valid handles.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_version_matches_doc(
    ptr: *const LettersCore,
    tab_id: u64,
    doc: *const LettersLoadedDoc,
) -> bool {
    let (Some(core), Some(doc)) = (unsafe { ptr.as_ref() }, unsafe { doc.as_ref() }) else {
        return false;
    };
    core.lock_engine()
        .tab_by_id(tab_id)
        .is_some_and(|t| t.disk_version == doc.inner.version)
}

/// # Safety
/// `ptr` and `doc` must be null or valid handles.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_content_matches_doc(
    ptr: *const LettersCore,
    tab_id: u64,
    doc: *const LettersLoadedDoc,
) -> bool {
    let (Some(core), Some(doc)) = (unsafe { ptr.as_ref() }, unsafe { doc.as_ref() }) else {
        return false;
    };
    core.lock_engine()
        .tab_by_id(tab_id)
        .is_some_and(|t| t.content == doc.inner.text)
}

/// # Safety
/// `ptr` and `doc` must be null or valid handles.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_reload_tab_from_doc(
    ptr: *mut LettersCore,
    tab_id: u64,
    doc: *const LettersLoadedDoc,
) -> bool {
    let (Some(core), Some(doc)) = (unsafe { ptr.as_ref() }, unsafe { doc.as_ref() }) else {
        return false;
    };
    core.lock_engine().reload_tab(tab_id, &doc.inner)
}

/// # Safety
/// `ptr` and `doc` must be null or valid handles.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_update_tab_baseline_from_doc(
    ptr: *mut LettersCore,
    tab_id: u64,
    doc: *const LettersLoadedDoc,
) -> bool {
    let (Some(core), Some(doc)) = (unsafe { ptr.as_ref() }, unsafe { doc.as_ref() }) else {
        return false;
    };
    core.lock_engine().update_disk_baseline(tab_id, &doc.inner)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_mark_tab_disk_missing(
    ptr: *mut LettersCore,
    tab_id: u64,
) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().mark_disk_file_missing(tab_id)
}

/// Checks the on-disk status of `tab_id` off-lock (safe to invoke from a background thread).
/// Returns one of `LETTERS_DISK_STATUS_*`.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_check_disk_status(
    ptr: *const LettersCore,
    tab_id: u64,
) -> i32 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return LETTERS_DISK_STATUS_NOT_FILE_BACKED;
    };
    let (file_path, expected_version) = {
        let engine = core.lock_engine();
        let Some(tab) = engine.tab_by_id(tab_id) else {
            return LETTERS_DISK_STATUS_NOT_FILE_BACKED;
        };
        let Some(path) = tab.file_path.clone() else {
            return LETTERS_DISK_STATUS_NOT_FILE_BACKED;
        };
        (path, tab.disk_version)
    };

    match file_io::current_version(Path::new(&file_path)) {
        None => LETTERS_DISK_STATUS_MISSING,
        Some(current) if Some(current) == expected_version => LETTERS_DISK_STATUS_UNCHANGED,
        Some(_) => LETTERS_DISK_STATUS_CHANGED,
    }
}

/// Saves `tab_id` to `dest_path_or_null` (or its linked `file_path` when NULL/empty) off-lock.
///
/// - Checks external conflict before writing unless `overwrite` is true.
/// - Returns `LETTERS_SAVE_OK` (0), `LETTERS_SAVE_CONFLICT` (1), or `-1` on error (setting `out_err_msg`).
///
/// # Safety
/// `ptr` must be null or valid; `dest_path_or_null` must be null or a valid C string;
/// `out_err_msg` must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_disk_save_tab(
    ptr: *mut LettersCore,
    tab_id: u64,
    dest_path_or_null: *const c_char,
    overwrite: bool,
    out_err_msg: *mut *mut c_char,
) -> i32 {
    unsafe { write_out_string(out_err_msg, None) };
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        unsafe { write_out_string(out_err_msg, Some("Invalid handle")) };
        return -1;
    };

    let dest_override = unsafe { c_str_to_string(dest_path_or_null) }.filter(|s| !s.is_empty());

    let (content, encoding, target_path, expected_version) = {
        let engine = core.lock_engine();
        let Some(tab) = engine.tab_by_id(tab_id) else {
            unsafe { write_out_string(out_err_msg, Some("Tab not found")) };
            return -1;
        };
        let (target_path, expected_version) = match dest_override {
            Some(dest) => (dest, None),
            None => match tab.file_path.clone() {
                Some(linked) => (linked, tab.disk_version),
                None => {
                    unsafe { write_out_string(out_err_msg, Some("Tab has no linked file path")) };
                    return -1;
                }
            },
        };
        (
            tab.content.clone(),
            tab.encoding,
            target_path,
            expected_version,
        )
    };

    let target = Path::new(&target_path);
    if !overwrite
        && let Some(current) = file_io::current_version(target)
        && Some(current) != expected_version
    {
        return LETTERS_SAVE_CONFLICT;
    }

    match file_io::write_document(&content, encoding, target) {
        Ok(version) => {
            core.lock_engine()
                .mark_tab_saved(tab_id, target_path, version, encoding, &content);
            LETTERS_SAVE_OK
        }
        Err(err) => {
            unsafe { write_out_string(out_err_msg, Some(&err.to_string())) };
            -1
        }
    }
}

// ============================================================================
// Settings
// ============================================================================

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_theme(ptr: *const LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ThemePref::Auto.to_u8();
    };
    core.lock_engine().settings().theme.to_u8()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_theme(ptr: *mut LettersCore, theme: u8) {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return;
    };
    core.lock_engine().set_theme(ThemePref::from_u8(theme));
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_font_size(ptr: *const LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return DEFAULT_FONT_SIZE;
    };
    core.lock_engine().settings().font_size
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_font_size(ptr: *mut LettersCore, size: u8) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return Settings::clamp_font_size_u8(size);
    };
    core.lock_engine().set_font_size(size)
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_zoom_in(ptr: *mut LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return DEFAULT_FONT_SIZE.clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
    };
    core.lock_engine().zoom_in()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_zoom_out(ptr: *mut LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return DEFAULT_FONT_SIZE.clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
    };
    core.lock_engine().zoom_out()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_zoom_reset(ptr: *mut LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return DEFAULT_FONT_SIZE;
    };
    core.lock_engine().zoom_reset()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_font_preset(ptr: *const LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return FontPreset::Sans.to_u8();
    };
    core.lock_engine().settings().font_preset.to_u8()
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_font_preset(ptr: *mut LettersCore, preset: u8) {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return;
    };
    core.lock_engine()
        .set_font_preset(FontPreset::from_u8(preset));
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_custom_font(ptr: *const LettersCore) -> *mut c_char {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ptr::null_mut();
    };
    to_c_string(&core.lock_engine().settings().custom_font)
}

/// # Safety
/// `ptr` must be null or valid; `utf8` must be null or a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_custom_font(ptr: *mut LettersCore, utf8: *const c_char) {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return;
    };
    let name = unsafe { c_str_to_string(utf8) }.unwrap_or_default();
    core.lock_engine().set_custom_font(&name);
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_spellcheck(ptr: *const LettersCore) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return true;
    };
    core.lock_engine().settings().spellcheck
}

/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_spellcheck(ptr: *mut LettersCore, enabled: bool) {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return;
    };
    core.lock_engine().set_spellcheck(enabled);
}

// ============================================================================
// Find & Stats
// ============================================================================

/// Searches the content of `tab_id` for `query_utf8` (case-insensitive, UTF-16 ranges).
/// Snapshots content under a brief lock and runs search off-lock.
/// Caller must release the returned struct with `letters_core_find_result_free`.
///
/// # Safety
/// `ptr` must be null or valid; `query_utf8` must be null or a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_find_in_tab(
    ptr: *const LettersCore,
    tab_id: u64,
    query_utf8: *const c_char,
    preferred_caret_utf16: usize,
) -> LettersFindResult {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return LettersFindResult::empty();
    };
    let Some(query) = (unsafe { c_str_to_string(query_utf8) }).filter(|q| !q.is_empty()) else {
        return LettersFindResult::empty();
    };
    let Some(content) = core
        .lock_engine()
        .tab_by_id(tab_id)
        .map(|t| t.content.clone())
    else {
        return LettersFindResult::empty();
    };

    let result = find::search(&content, &query, preferred_caret_utf16);
    if result.matches.is_empty() {
        return LettersFindResult::empty();
    }

    let boxed: Box<[LettersUtf16Range]> = result
        .matches
        .into_iter()
        .map(LettersUtf16Range::from)
        .collect::<Vec<_>>()
        .into_boxed_slice();
    let count = boxed.len();
    let ranges = Box::into_raw(boxed) as *mut LettersUtf16Range;
    let (active_index, has_active) = match result.active_index {
        Some(idx) => (idx, true),
        None => (0, false),
    };

    LettersFindResult {
        ranges,
        count,
        active_index,
        has_active,
    }
}

/// Releases buffers owned by `res`. Safe to pass an empty/zeroed result.
///
/// # Safety
/// `res` must be empty or returned by `letters_core_find_in_tab` and not yet freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_find_result_free(res: LettersFindResult) {
    if res.ranges.is_null() || res.count == 0 {
        return;
    }
    // SAFETY: `ranges` was created from `Box<[LettersUtf16Range]>` with exact length `res.count`.
    let slice = ptr::slice_from_raw_parts_mut(res.ranges, res.count);
    drop(unsafe { Box::from_raw(slice) });
}

/// Returns the UTF-16 code-unit length of `tab_id`'s content (0 if null or not found).
/// Clones content under a brief lock and measures off-lock.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_utf16_len(ptr: *const LettersCore, tab_id: u64) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    let Some(content) = core
        .lock_engine()
        .tab_by_id(tab_id)
        .map(|t| t.content.clone())
    else {
        return 0;
    };
    if content.is_ascii() {
        content.len()
    } else {
        content.encode_utf16().count()
    }
}

/// Returns the Unicode whitespace word count of `tab_id`'s content (0 if null or not found).
/// Clones content under a brief lock and counts off-lock so background calls never block typing.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_word_count(
    ptr: *const LettersCore,
    tab_id: u64,
) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    let Some(content) = core
        .lock_engine()
        .tab_by_id(tab_id)
        .map(|t| t.content.clone())
    else {
        return 0;
    };
    stats::word_count(&content)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::thread;
    use std::time::{SystemTime, UNIX_EPOCH};

    static FFI_DIR_SEQ: AtomicU64 = AtomicU64::new(0);

    fn temp_dir(tag: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let seq = FFI_DIR_SEQ.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("letters-ffi-{tag}-{nanos}-{seq}"));
        fs::create_dir_all(&dir).unwrap();
        fs::canonicalize(&dir).unwrap_or(dir)
    }

    fn take_string(ptr: *mut c_char) -> Option<String> {
        if ptr.is_null() {
            return None;
        }
        unsafe {
            let s = CStr::from_ptr(ptr).to_string_lossy().into_owned();
            letters_core_string_free(ptr);
            Some(s)
        }
    }

    #[test]
    fn ffi_null_safety_and_lifecycle() {
        let dir = temp_dir("lifecycle");
        let path = dir.join("core-session.json");
        let c_path = CString::new(path.to_str().unwrap()).unwrap();

        unsafe {
            // Null safety checks across v0 + v2 FFI
            letters_core_free(ptr::null_mut());
            letters_core_string_free(ptr::null_mut());
            letters_core_loaded_doc_free(ptr::null_mut());
            letters_core_find_result_free(LettersFindResult::empty());
            assert_eq!(letters_core_load_status(ptr::null()), 0);
            assert_eq!(letters_core_load_skipped_entries(ptr::null()), 0);
            assert!(letters_core_damaged_copy_path(ptr::null()).is_null());
            assert!(letters_core_load_error(ptr::null()).is_null());
            assert!(letters_core_session_path(ptr::null()).is_null());
            assert!(!letters_core_is_read_only(ptr::null()));
            assert!(letters_core_last_save_error(ptr::null()).is_null());
            assert_eq!(
                letters_core_save_copy(ptr::null(), ptr::null(), ptr::null_mut()),
                -1
            );

            assert_eq!(letters_core_tab_count(ptr::null()), 0);
            assert_eq!(letters_core_active_index(ptr::null()), 0);
            assert_eq!(letters_core_tab_id(ptr::null(), 0), 0);
            assert!(letters_core_tab_title(ptr::null(), 0).is_null());
            assert!(letters_core_tab_content(ptr::null(), 0).is_null());
            assert!(letters_core_tab_file_path(ptr::null(), 0).is_null());
            assert!(!letters_core_tab_is_dirty(ptr::null(), 0));
            assert_eq!(letters_core_tab_encoding(ptr::null(), 0), 0);
            assert!(!letters_core_tab_edited_at(ptr::null(), 0, ptr::null_mut()));
            assert_eq!(letters_core_tab_revision(ptr::null(), 0), 0);
            assert!(letters_core_tab_suggested_filename(ptr::null(), 0).is_null());
            assert_eq!(
                letters_core_tab_index_for_path(ptr::null(), ptr::null(), 0),
                usize::MAX
            );
            assert_eq!(letters_core_closed_tab_count(ptr::null()), 0);

            assert_eq!(letters_core_new_tab(ptr::null_mut()), 0);
            assert!(!letters_core_select_tab(ptr::null_mut(), 0));
            assert!(!letters_core_select_tab_by_id(ptr::null_mut(), 1));
            assert!(!letters_core_select_tab_shortcut(ptr::null_mut(), 1));
            assert!(!letters_core_select_next_tab(ptr::null_mut()));
            assert!(!letters_core_select_prev_tab(ptr::null_mut()));
            assert!(!letters_core_rename_tab(ptr::null_mut(), 1, ptr::null()));
            assert!(!letters_core_move_tab(ptr::null_mut(), 1, 0));
            assert!(!letters_core_close_tab(ptr::null_mut(), 0));
            assert_eq!(letters_core_close_tabs(ptr::null_mut(), ptr::null(), 0), 0);
            assert_eq!(
                letters_core_pop_closed_tab(
                    ptr::null_mut(),
                    ptr::null_mut(),
                    ptr::null_mut(),
                    ptr::null_mut()
                ),
                LETTERS_CLOSED_EMPTY
            );
            assert!(!letters_core_set_tab_content(
                ptr::null_mut(),
                1,
                ptr::null()
            ));

            assert!(
                letters_core_disk_read(ptr::null(), ptr::null_mut(), ptr::null_mut()).is_null()
            );
            assert_eq!(
                letters_core_open_loaded_doc(
                    ptr::null_mut(),
                    ptr::null(),
                    ptr::null(),
                    ptr::null_mut(),
                    ptr::null_mut()
                ),
                -1
            );
            assert_eq!(
                letters_core_insert_loaded_doc_at(ptr::null_mut(), ptr::null(), ptr::null(), 0),
                0
            );
            assert!(!letters_core_tab_version_matches_doc(
                ptr::null(),
                1,
                ptr::null()
            ));
            assert!(!letters_core_tab_content_matches_doc(
                ptr::null(),
                1,
                ptr::null()
            ));
            assert!(!letters_core_reload_tab_from_doc(
                ptr::null_mut(),
                1,
                ptr::null()
            ));
            assert!(!letters_core_update_tab_baseline_from_doc(
                ptr::null_mut(),
                1,
                ptr::null()
            ));
            assert!(!letters_core_mark_tab_disk_missing(ptr::null_mut(), 1));
            assert_eq!(
                letters_core_tab_check_disk_status(ptr::null(), 1),
                LETTERS_DISK_STATUS_NOT_FILE_BACKED
            );
            assert_eq!(
                letters_core_disk_save_tab(ptr::null_mut(), 1, ptr::null(), false, ptr::null_mut()),
                -1
            );

            assert_eq!(letters_core_theme(ptr::null()), 0);
            letters_core_set_theme(ptr::null_mut(), 1);
            assert_eq!(letters_core_font_size(ptr::null()), DEFAULT_FONT_SIZE);
            assert_eq!(letters_core_set_font_size(ptr::null_mut(), 50), 28);
            assert_eq!(letters_core_zoom_in(ptr::null_mut()), DEFAULT_FONT_SIZE);
            assert_eq!(letters_core_zoom_out(ptr::null_mut()), DEFAULT_FONT_SIZE);
            assert_eq!(letters_core_zoom_reset(ptr::null_mut()), DEFAULT_FONT_SIZE);
            assert_eq!(letters_core_font_preset(ptr::null()), 0);
            letters_core_set_font_preset(ptr::null_mut(), 2);
            assert!(letters_core_custom_font(ptr::null()).is_null());
            letters_core_set_custom_font(ptr::null_mut(), ptr::null());
            assert!(letters_core_spellcheck(ptr::null()));
            letters_core_set_spellcheck(ptr::null_mut(), false);
            assert_eq!(letters_core_save(ptr::null_mut()), -1);

            let empty_find = letters_core_find_in_tab(ptr::null(), 1, ptr::null(), 0);
            assert_eq!(empty_find.count, 0);
            assert!(!empty_find.has_active);
            letters_core_find_result_free(empty_find);
            assert_eq!(letters_core_tab_utf16_len(ptr::null(), 1), 0);
            assert_eq!(letters_core_tab_word_count(ptr::null(), 1), 0);

            // Full lifecycle
            let core = letters_core_open(c_path.as_ptr());
            assert!(!core.is_null());
            assert_eq!(
                letters_core_load_status(core),
                SessionLoadStatus::Fresh.to_u8()
            );
            assert_eq!(letters_core_tab_count(core), 1);
            assert_eq!(letters_core_active_index(core), 0);
            let id1 = letters_core_tab_id(core, 0);
            assert_ne!(id1, 0);
            assert_eq!(
                take_string(letters_core_tab_title(core, 0)).as_deref(),
                Some("Untitled")
            );
            assert_eq!(
                take_string(letters_core_tab_suggested_filename(core, 0)).as_deref(),
                Some("Untitled.txt")
            );

            let body1 = CString::new("Café 👋🏽 Letters letters").unwrap();
            assert!(letters_core_set_tab_content(core, id1, body1.as_ptr()));
            assert_eq!(letters_core_tab_revision(core, 0), 1);
            let mut edited_at = 0.0f64;
            assert!(letters_core_tab_edited_at(core, 0, &mut edited_at));
            assert!(edited_at > 0.0);
            assert_eq!(letters_core_tab_word_count(core, id1), 4);
            // "Café " (5) + "👋🏽" (4) + " Letters letters" (16) = 25 UTF-16 code units
            assert_eq!(letters_core_tab_utf16_len(core, id1), 25);

            // Find via FFI
            let q = CString::new("letters").unwrap();
            let found = letters_core_find_in_tab(core, id1, q.as_ptr(), 11);
            assert_eq!(found.count, 2);
            assert!(found.has_active);
            assert_eq!(found.active_index, 1);
            let slice = std::slice::from_raw_parts(found.ranges, found.count);
            assert_eq!(
                slice[0],
                LettersUtf16Range {
                    location: 10,
                    length: 7
                }
            );
            assert_eq!(
                slice[1],
                LettersUtf16Range {
                    location: 18,
                    length: 7
                }
            );
            letters_core_find_result_free(found);

            // Settings round-trip
            letters_core_set_theme(core, 1);
            assert_eq!(letters_core_set_font_size(core, 5), 12);
            assert_eq!(letters_core_zoom_in(core), 13);
            assert_eq!(letters_core_zoom_out(core), 12);
            assert_eq!(letters_core_zoom_reset(core), 15);
            letters_core_set_font_preset(core, 2);
            let font = CString::new("  Georgia ").unwrap();
            letters_core_set_custom_font(core, font.as_ptr());
            letters_core_set_spellcheck(core, false);

            assert_eq!(letters_core_save(core), 0);
            assert!(letters_core_last_save_error(core).is_null());

            // Save copy
            let copy_path = dir.join("copy.json");
            let c_copy = CString::new(copy_path.to_str().unwrap()).unwrap();
            let mut err_ptr: *mut c_char = ptr::null_mut();
            assert_eq!(
                letters_core_save_copy(core, c_copy.as_ptr(), &mut err_ptr),
                0
            );
            assert!(err_ptr.is_null());
            assert!(copy_path.exists());

            letters_core_free(core);

            // Reopen and verify v2 settings persisted
            let reopened = letters_core_open(c_path.as_ptr());
            assert_eq!(
                letters_core_load_status(reopened),
                SessionLoadStatus::Loaded.to_u8()
            );
            assert_eq!(letters_core_theme(reopened), 1);
            assert_eq!(letters_core_font_size(reopened), 15);
            assert_eq!(letters_core_font_preset(reopened), 2);
            assert_eq!(
                take_string(letters_core_custom_font(reopened)).as_deref(),
                Some("Georgia")
            );
            assert!(!letters_core_spellcheck(reopened));
            letters_core_free(reopened);
        }

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn ffi_disk_io_conflict_and_closed_history_flow() {
        let dir = temp_dir("disk-flow");
        let session_path = dir.join("core-session.json");
        let doc_path = dir.join("notes.txt");
        fs::write(&doc_path, "initial on disk").unwrap();

        let c_session = CString::new(session_path.to_str().unwrap()).unwrap();
        let c_doc = CString::new(doc_path.to_str().unwrap()).unwrap();

        unsafe {
            let core = letters_core_open(c_session.as_ptr());

            let mut err_code = 0i32;
            let mut err_msg: *mut c_char = ptr::null_mut();
            let loaded = letters_core_disk_read(c_doc.as_ptr(), &mut err_code, &mut err_msg);
            assert!(!loaded.is_null());
            assert_eq!(err_code, LETTERS_FILE_ERR_OK);
            assert!(err_msg.is_null());

            let mut tab_id = 0u64;
            let mut idx = 0usize;
            let open_res =
                letters_core_open_loaded_doc(core, c_doc.as_ptr(), loaded, &mut tab_id, &mut idx);
            assert_eq!(open_res, LETTERS_OPEN_REUSED_UNTOUCHED);
            assert_eq!(idx, 0);
            assert!(letters_core_tab_version_matches_doc(core, tab_id, loaded));
            assert!(letters_core_tab_content_matches_doc(core, tab_id, loaded));
            assert_eq!(
                letters_core_tab_check_disk_status(core, tab_id),
                LETTERS_DISK_STATUS_UNCHANGED
            );
            assert_eq!(letters_core_tab_index_for_path(core, c_doc.as_ptr(), 0), 0);
            assert_eq!(
                letters_core_tab_index_for_path(core, c_doc.as_ptr(), tab_id),
                usize::MAX
            );
            letters_core_loaded_doc_free(loaded);

            // External modification triggers conflict on save when overwrite=false.
            fs::write(&doc_path, "modified externally with different size").unwrap();
            assert_eq!(
                letters_core_tab_check_disk_status(core, tab_id),
                LETTERS_DISK_STATUS_CHANGED
            );

            let new_body = CString::new("my local edit").unwrap();
            assert!(letters_core_set_tab_content(
                core,
                tab_id,
                new_body.as_ptr()
            ));
            assert!(letters_core_tab_is_dirty(core, 0));

            let mut save_err: *mut c_char = ptr::null_mut();
            assert_eq!(
                letters_core_disk_save_tab(core, tab_id, ptr::null(), false, &mut save_err),
                LETTERS_SAVE_CONFLICT
            );
            assert!(save_err.is_null());

            // Overwrite=true succeeds and clears dirty.
            assert_eq!(
                letters_core_disk_save_tab(core, tab_id, ptr::null(), true, &mut save_err),
                LETTERS_SAVE_OK
            );
            assert!(save_err.is_null());
            assert!(!letters_core_tab_is_dirty(core, 0));
            assert_eq!(fs::read_to_string(&doc_path).unwrap(), "my local edit");

            // Close disk tab -> pop_closed_tab reports NEEDS_DISK_LOAD.
            assert!(letters_core_close_tab(core, 0));
            assert_eq!(letters_core_closed_tab_count(core), 1);

            let mut reopened_id = 0u64;
            let mut reopened_path: *mut c_char = ptr::null_mut();
            let mut target_idx = 99usize;
            assert_eq!(
                letters_core_pop_closed_tab(
                    core,
                    &mut reopened_id,
                    &mut reopened_path,
                    &mut target_idx
                ),
                LETTERS_CLOSED_NEEDS_DISK_LOAD
            );
            assert_eq!(
                take_string(reopened_path).as_deref(),
                Some(doc_path.to_str().unwrap())
            );
            assert_eq!(target_idx, 0);

            // Insert loaded doc back at target_idx.
            let loaded2 = letters_core_disk_read(c_doc.as_ptr(), &mut err_code, &mut err_msg);
            assert!(!loaded2.is_null());
            let inserted_id =
                letters_core_insert_loaded_doc_at(core, c_doc.as_ptr(), loaded2, target_idx);
            assert_ne!(inserted_id, 0);
            assert_eq!(letters_core_active_index(core), 0);
            assert_eq!(
                take_string(letters_core_tab_content(core, 0)).as_deref(),
                Some("my local edit")
            );
            letters_core_loaded_doc_free(loaded2);

            // Missing file check.
            fs::remove_file(&doc_path).unwrap();
            assert_eq!(
                letters_core_tab_check_disk_status(core, inserted_id),
                LETTERS_DISK_STATUS_MISSING
            );
            assert!(letters_core_mark_tab_disk_missing(core, inserted_id));
            assert!(letters_core_tab_is_dirty(core, 0));

            // Reopen closed scratchpad via FFI.
            let scratch_id = letters_core_new_tab(core);
            let draft = CString::new("scratchpad draft").unwrap();
            assert!(letters_core_set_tab_content(
                core,
                scratch_id,
                draft.as_ptr()
            ));
            let close_ids = [scratch_id];
            assert_eq!(letters_core_close_tabs(core, close_ids.as_ptr(), 1), 1);

            let mut scratch_reopened_id = 0u64;
            let mut scratch_path: *mut c_char = ptr::null_mut();
            let mut scratch_idx = 99usize;
            assert_eq!(
                letters_core_pop_closed_tab(
                    core,
                    &mut scratch_reopened_id,
                    &mut scratch_path,
                    &mut scratch_idx
                ),
                LETTERS_CLOSED_REOPENED_SCRATCHPAD
            );
            assert_ne!(scratch_reopened_id, 0);
            assert!(scratch_path.is_null());
            assert_eq!(
                take_string(letters_core_tab_content(core, scratch_idx)).as_deref(),
                Some("scratchpad draft")
            );
            assert_eq!(
                letters_core_pop_closed_tab(
                    core,
                    &mut scratch_reopened_id,
                    &mut scratch_path,
                    &mut scratch_idx
                ),
                LETTERS_CLOSED_EMPTY
            );

            letters_core_free(core);
        }

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn ffi_thread_safe_concurrent_edits_and_saves() {
        let dir = temp_dir("mt");
        let path = dir.join("core-session.json");
        let c_path = CString::new(path.to_str().unwrap()).unwrap();

        let core_ptr = unsafe { letters_core_open(c_path.as_ptr()) };
        let tab_id = unsafe { letters_core_tab_id(core_ptr, 0) };

        struct SendPtr(*mut LettersCore);
        unsafe impl Send for SendPtr {}
        unsafe impl Sync for SendPtr {}

        let shared = Arc::new(SendPtr(core_ptr));
        let mut savers = Vec::new();
        for _ in 0..3 {
            let s = Arc::clone(&shared);
            savers.push(thread::spawn(move || {
                for _ in 0..25 {
                    let rc = unsafe { letters_core_save(s.0) };
                    assert_eq!(rc, 0);
                    let _ = unsafe { letters_core_tab_word_count(s.0, tab_id) };
                }
            }));
        }

        for i in 0..50 {
            let text = CString::new(format!("revision-{i} words here")).unwrap();
            assert!(unsafe { letters_core_set_tab_content(shared.0, tab_id, text.as_ptr()) });
        }

        for h in savers {
            h.join().unwrap();
        }

        assert_eq!(unsafe { letters_core_save(shared.0) }, 0);
        unsafe { letters_core_free(shared.0) };

        let reloaded = Engine::load_or_default(Some(path));
        assert_eq!(reloaded.active_tab().content, "revision-49 words here");

        let _ = fs::remove_dir_all(&dir);
    }
}
