//! C ABI wrapper (`letters_core.h`) over `Engine`.
//!
//! Thread-safe: `LettersCore` protects `Engine` with a `Mutex` and serializes disk writes with a
//! separate `io_lock` so `letters_core_save` never blocks the main thread during filesystem I/O.

use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;
use std::ptr;
use std::sync::{Mutex, MutexGuard};

use crate::model::{DEFAULT_FONT_SIZE, MAX_FONT_SIZE, MIN_FONT_SIZE, ThemePref};
use crate::{Engine, session};

/// Opaque FFI handle owning a thread-safe `Engine`.
pub struct LettersCore {
    engine: Mutex<Engine>,
    io_lock: Mutex<()>,
}

impl LettersCore {
    fn lock_engine(&self) -> MutexGuard<'_, Engine> {
        self.engine.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn lock_io(&self) -> MutexGuard<'_, ()> {
        self.io_lock.lock().unwrap_or_else(|e| e.into_inner())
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

/// Opens an engine backed by `path_utf8_or_null`, or the OS default `core-session.json` path
/// when null or empty. Always returns a valid handle that must be released with `letters_core_free`.
///
/// # Safety
/// If `path_utf8_or_null` is non-null, it must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_open(path_utf8_or_null: *const c_char) -> *mut LettersCore {
    let session_path = if path_utf8_or_null.is_null() {
        session::default_session_path()
    } else {
        // SAFETY: Caller guarantees non-null pointer is a valid NUL-terminated C string.
        let cstr = unsafe { CStr::from_ptr(path_utf8_or_null) };
        let s = cstr.to_string_lossy();
        if s.is_empty() {
            session::default_session_path()
        } else {
            Some(PathBuf::from(s.as_ref()))
        }
    };

    let core = LettersCore {
        engine: Mutex::new(Engine::load_or_default(session_path)),
        io_lock: Mutex::new(()),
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

/// Releases a string returned by `letters_core_tab_title` or `letters_core_tab_content`.
/// Safe to pass null.
///
/// # Safety
/// `str_ptr` must be null or a pointer previously returned by this library's string getters.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_string_free(str_ptr: *mut c_char) {
    if str_ptr.is_null() {
        return;
    }
    // SAFETY: Caller returns a raw CString pointer previously created by `to_c_string`.
    drop(unsafe { CString::from_raw(str_ptr) });
}

/// Returns the number of open tabs (0 if `ptr` is null).
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_count(ptr: *const LettersCore) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().tab_count()
}

/// Returns the zero-based index of the active tab (0 if `ptr` is null).
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_active_index(ptr: *const LettersCore) -> usize {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().active_index()
}

/// Returns the stable id of the tab at `idx`, or 0 if `ptr` is null or `idx` is out of bounds.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_tab_id(ptr: *const LettersCore, idx: usize) -> u64 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().tab(idx).map_or(0, |t| t.id)
}

/// Returns an owned UTF-8 title string for tab `idx` (free with `letters_core_string_free`),
/// or null if `ptr` is null or `idx` is out of bounds.
///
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

/// Returns an owned UTF-8 content string for tab `idx` (free with `letters_core_string_free`),
/// or null if `ptr` is null or `idx` is out of bounds.
///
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

/// Appends a fresh `"Untitled"` tab, selects it, and returns its id (0 on null).
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_new_tab(ptr: *mut LettersCore) -> u64 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    core.lock_engine().new_tab()
}

/// Selects the tab at `idx`. Returns `true` if `idx` is valid and active changed.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_select_tab(ptr: *mut LettersCore, idx: usize) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().select_tab(idx)
}

/// Closes the tab at `idx`. If it is the last remaining tab, replaces it with a fresh empty
/// `"Untitled"` tab. Returns `false` if `ptr` is null or `idx` is out of bounds.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_close_tab(ptr: *mut LettersCore, idx: usize) -> bool {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return false;
    };
    core.lock_engine().close_tab(idx)
}

/// Replaces the UTF-8 content of the tab with `tab_id` (null `utf8` is treated as `""`).
/// Returns `true` if the tab was found.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle. If `utf8` is non-null, it must point to a
/// valid NUL-terminated C string.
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

/// Returns `LETTERS_THEME_AUTO` (0), `LETTERS_THEME_DARK` (1), or `LETTERS_THEME_LIGHT` (2).
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_theme(ptr: *const LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return ThemePref::Auto.to_u8();
    };
    core.lock_engine().settings().theme.to_u8()
}

/// Sets the theme preference (unknown values default to Auto).
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_theme(ptr: *mut LettersCore, theme: u8) {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return;
    };
    core.lock_engine().set_theme(ThemePref::from_u8(theme));
}

/// Returns the current font size clamped to `[12, 28]` (default 15).
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_font_size(ptr: *const LettersCore) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return DEFAULT_FONT_SIZE;
    };
    core.lock_engine().settings().font_size
}

/// Clamps `size` to `[12, 28]`, updates the setting, and returns the clamped size.
///
/// # Safety
/// `ptr` must be null or a valid `LettersCore` handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn letters_core_set_font_size(ptr: *mut LettersCore, size: u8) -> u8 {
    let Some(core) = (unsafe { ptr.as_ref() }) else {
        return size.clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
    };
    core.lock_engine().set_font_size(size)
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
        Err(()) => -1,
        Ok(None) => 0,
        Ok(Some((path, snapshot))) => match session::save_session_to(&path, &snapshot) {
            Ok(()) => 0,
            Err(_) => {
                core.lock_engine().mark_dirty();
                -1
            }
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::Arc;
    use std::thread;
    use std::time::{SystemTime, UNIX_EPOCH};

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
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("letters-ffi-test-{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("core-session.json");
        let c_path = CString::new(path.to_str().unwrap()).unwrap();

        unsafe {
            // Null safety checks
            letters_core_free(ptr::null_mut());
            letters_core_string_free(ptr::null_mut());
            assert_eq!(letters_core_tab_count(ptr::null()), 0);
            assert_eq!(letters_core_active_index(ptr::null()), 0);
            assert_eq!(letters_core_tab_id(ptr::null(), 0), 0);
            assert!(letters_core_tab_title(ptr::null(), 0).is_null());
            assert!(letters_core_tab_content(ptr::null(), 0).is_null());
            assert_eq!(letters_core_new_tab(ptr::null_mut()), 0);
            assert!(!letters_core_select_tab(ptr::null_mut(), 0));
            assert!(!letters_core_close_tab(ptr::null_mut(), 0));
            assert!(!letters_core_set_tab_content(
                ptr::null_mut(),
                1,
                ptr::null()
            ));
            assert_eq!(letters_core_theme(ptr::null()), 0);
            letters_core_set_theme(ptr::null_mut(), 1);
            assert_eq!(letters_core_font_size(ptr::null()), DEFAULT_FONT_SIZE);
            assert_eq!(letters_core_set_font_size(ptr::null_mut(), 50), 28);
            assert_eq!(letters_core_save(ptr::null_mut()), -1);

            // Full lifecycle
            let core = letters_core_open(c_path.as_ptr());
            assert!(!core.is_null());
            assert_eq!(letters_core_tab_count(core), 1);
            assert_eq!(letters_core_active_index(core), 0);
            let id1 = letters_core_tab_id(core, 0);
            assert_ne!(id1, 0);
            assert_eq!(
                take_string(letters_core_tab_title(core, 0)).as_deref(),
                Some("Untitled")
            );
            assert!(letters_core_tab_title(core, 5).is_null());

            let body1 = CString::new("hello from C ABI").unwrap();
            assert!(letters_core_set_tab_content(core, id1, body1.as_ptr()));
            assert_eq!(
                take_string(letters_core_tab_content(core, 0)).as_deref(),
                Some("hello from C ABI")
            );

            // NULL content treated as empty string
            let id2 = letters_core_new_tab(core);
            assert_eq!(letters_core_tab_count(core), 2);
            assert_eq!(letters_core_active_index(core), 1);
            assert!(letters_core_set_tab_content(core, id2, body1.as_ptr()));
            assert!(letters_core_set_tab_content(core, id2, ptr::null()));
            assert_eq!(
                take_string(letters_core_tab_content(core, 1)).as_deref(),
                Some("")
            );

            assert!(letters_core_select_tab(core, 0));
            assert!(!letters_core_select_tab(core, 0));
            letters_core_set_theme(core, 1);
            assert_eq!(letters_core_theme(core), 1);
            assert_eq!(letters_core_set_font_size(core, 5), 12);
            assert_eq!(letters_core_font_size(core), 12);
            assert_eq!(letters_core_save(core), 0);
            // Second save when clean is a no-op returning 0
            assert_eq!(letters_core_save(core), 0);

            assert!(letters_core_close_tab(core, 1));
            assert_eq!(letters_core_tab_count(core), 1);
            assert_eq!(letters_core_save(core), 0);

            letters_core_free(core);

            // Reopen and verify persistence
            let reopened = letters_core_open(c_path.as_ptr());
            assert_eq!(letters_core_tab_count(reopened), 1);
            assert_eq!(
                take_string(letters_core_tab_content(reopened, 0)).as_deref(),
                Some("hello from C ABI")
            );
            assert_eq!(letters_core_theme(reopened), 1);
            assert_eq!(letters_core_font_size(reopened), 12);
            letters_core_free(reopened);
        }

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn ffi_thread_safe_concurrent_edits_and_saves() {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("letters-ffi-mt-{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("core-session.json");
        let c_path = CString::new(path.to_str().unwrap()).unwrap();

        let core_ptr = unsafe { letters_core_open(c_path.as_ptr()) };
        let tab_id = unsafe { letters_core_tab_id(core_ptr, 0) };

        // Wrap raw pointer in a Send+Sync handle strictly for testing concurrent FFI access.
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
                }
            }));
        }

        for i in 0..50 {
            let text = CString::new(format!("revision-{i}")).unwrap();
            assert!(unsafe { letters_core_set_tab_content(shared.0, tab_id, text.as_ptr()) });
        }

        for h in savers {
            h.join().unwrap();
        }

        // Final flush ensures the latest revision is persisted cleanly.
        assert_eq!(unsafe { letters_core_save(shared.0) }, 0);
        unsafe { letters_core_free(shared.0) };

        // Reopen and verify the final revision persisted intact without corruption.
        let reloaded = Engine::load_or_default(Some(path));
        assert_eq!(reloaded.active_tab().content, "revision-49");

        let _ = fs::remove_dir_all(&dir);
    }
}
