//! Explicit plain-text disk file I/O, encoding detection/round-trip, and file identity.

use std::fmt;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::UNIX_EPOCH;

use crate::model::{FileVersion, TextEncoding};

const UTF8_BOM: [u8; 3] = [0xEF, 0xBB, 0xBF];
const UTF16_LE_BOM: [u8; 2] = [0xFF, 0xFE];
const UTF16_BE_BOM: [u8; 2] = [0xFE, 0xFF];

static DOC_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Errors returned by explicit disk document read/write operations.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum FileError {
    UnsupportedEncoding,
    BinaryContent,
    FolderMissing,
    NotFound,
    Io(String),
}

impl FileError {
    /// Numeric code matching `LETTERS_FILE_ERR_*` in `letters_core.h`.
    pub const fn error_code(&self) -> i32 {
        match self {
            Self::UnsupportedEncoding => 1,
            Self::BinaryContent => 2,
            Self::FolderMissing => 3,
            Self::NotFound => 4,
            Self::Io(_) => 5,
        }
    }
}

impl fmt::Display for FileError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedEncoding => {
                f.write_str("Letters can only open UTF-8 or UTF-16 plain-text files.")
            }
            Self::BinaryContent => f.write_str("This file isn\u{2019}t plain text."),
            Self::FolderMissing => f.write_str("The folder containing this file no longer exists."),
            Self::NotFound => f.write_str("The file could not be found."),
            Self::Io(msg) => f.write_str(msg),
        }
    }
}

impl std::error::Error for FileError {}

/// Document loaded from disk along with its detected encoding and pre-read version.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LoadedDocument {
    pub text: String,
    pub encoding: TextEncoding,
    pub version: Option<FileVersion>,
}

/// Returns the on-disk modification timestamp (nanosecond precision) and byte size of `path`
/// (following symlinks), or `None` if the file cannot be statted.
pub fn current_version(path: &Path) -> Option<FileVersion> {
    let meta = fs::metadata(path).ok()?;
    let modified = meta.modified().ok()?;
    let (mtime_secs, mtime_nanos) = match modified.duration_since(UNIX_EPOCH) {
        Ok(dur) => (dur.as_secs() as i64, dur.subsec_nanos()),
        Err(err) => {
            let dur = err.duration();
            if dur.subsec_nanos() == 0 {
                (-(dur.as_secs() as i64), 0)
            } else {
                (
                    -(dur.as_secs() as i64) - 1,
                    1_000_000_000 - dur.subsec_nanos(),
                )
            }
        }
    };
    Some(FileVersion {
        mtime_secs,
        mtime_nanos,
        size: meta.len(),
    })
}

/// Decodes raw file bytes as UTF-16 LE/BE (with BOM) or strict UTF-8 (with or without BOM).
/// Rejects binary NUL bytes and invalid/odd-length encodings while preserving line endings verbatim.
pub fn decode_bytes(bytes: &[u8]) -> Result<(String, TextEncoding), FileError> {
    if bytes.starts_with(&UTF16_LE_BOM) {
        let body = &bytes[2..];
        let (chunks, remainder) = body.as_chunks::<2>();
        if !remainder.is_empty() {
            return Err(FileError::UnsupportedEncoding);
        }
        let units = chunks.iter().copied().map(u16::from_le_bytes);
        let mut text = String::with_capacity(body.len() / 2);
        for ch in char::decode_utf16(units) {
            let ch = ch.map_err(|_| FileError::UnsupportedEncoding)?;
            if ch == '\0' {
                return Err(FileError::BinaryContent);
            }
            text.push(ch);
        }
        return Ok((text, TextEncoding::Utf16Le));
    }

    if bytes.starts_with(&UTF16_BE_BOM) {
        let body = &bytes[2..];
        let (chunks, remainder) = body.as_chunks::<2>();
        if !remainder.is_empty() {
            return Err(FileError::UnsupportedEncoding);
        }
        let units = chunks.iter().copied().map(u16::from_be_bytes);
        let mut text = String::with_capacity(body.len() / 2);
        for ch in char::decode_utf16(units) {
            let ch = ch.map_err(|_| FileError::UnsupportedEncoding)?;
            if ch == '\0' {
                return Err(FileError::BinaryContent);
            }
            text.push(ch);
        }
        return Ok((text, TextEncoding::Utf16Be));
    }

    if bytes.contains(&0) {
        return Err(FileError::BinaryContent);
    }

    if bytes.starts_with(&UTF8_BOM) {
        let text = std::str::from_utf8(&bytes[3..]).map_err(|_| FileError::UnsupportedEncoding)?;
        return Ok((text.to_owned(), TextEncoding::Utf8Bom));
    }

    let text = std::str::from_utf8(bytes).map_err(|_| FileError::UnsupportedEncoding)?;
    Ok((text.to_owned(), TextEncoding::Utf8))
}

/// Encodes `text` in `encoding`, prepending the appropriate BOM when required.
pub fn encode_bytes(text: &str, encoding: TextEncoding) -> Vec<u8> {
    match encoding {
        TextEncoding::Utf8 => text.as_bytes().to_vec(),
        TextEncoding::Utf8Bom => {
            let mut out = Vec::with_capacity(UTF8_BOM.len() + text.len());
            out.extend_from_slice(&UTF8_BOM);
            out.extend_from_slice(text.as_bytes());
            out
        }
        TextEncoding::Utf16Le => {
            let mut out = Vec::with_capacity(UTF16_LE_BOM.len() + text.len() * 2);
            out.extend_from_slice(&UTF16_LE_BOM);
            for unit in text.encode_utf16() {
                out.extend_from_slice(&unit.to_le_bytes());
            }
            out
        }
        TextEncoding::Utf16Be => {
            let mut out = Vec::with_capacity(UTF16_BE_BOM.len() + text.len() * 2);
            out.extend_from_slice(&UTF16_BE_BOM);
            for unit in text.encode_utf16() {
                out.extend_from_slice(&unit.to_be_bytes());
            }
            out
        }
    }
}

/// Reads and decodes a plain-text document from `path`.
/// Stats the file version BEFORE reading bytes so concurrent changes surface as conflicts.
pub fn read_document(path: &Path) -> Result<LoadedDocument, FileError> {
    let version = current_version(path);
    let bytes = fs::read(path).map_err(|e| {
        if e.kind() == io::ErrorKind::NotFound {
            FileError::NotFound
        } else {
            FileError::Io(e.to_string())
        }
    })?;
    let (text, encoding) = decode_bytes(&bytes)?;
    Ok(LoadedDocument {
        text,
        encoding,
        version,
    })
}

/// Lexically normalizes `.` and `..` components without touching the filesystem or trimming whitespace.
pub fn standardize_path(path: &Path) -> PathBuf {
    let mut parts: Vec<Component<'_>> = Vec::new();
    let mut has_root = false;

    for comp in path.components() {
        match comp {
            Component::Prefix(_) => {
                parts.push(comp);
            }
            Component::RootDir => {
                has_root = true;
                parts.push(comp);
            }
            Component::CurDir => {}
            Component::ParentDir => {
                if matches!(parts.last(), Some(Component::Normal(_))) {
                    parts.pop();
                } else if !has_root {
                    parts.push(comp);
                }
            }
            Component::Normal(_) => {
                parts.push(comp);
            }
        }
    }

    let mut out = PathBuf::new();
    for part in parts {
        out.push(part.as_os_str());
    }
    if out.as_os_str().is_empty() && !path.as_os_str().is_empty() {
        out.push(".");
    }
    out
}

/// Resolves symlinks so writing replaces the target while keeping any symlink intact.
/// Also handles broken symlinks targeting an existing parent directory.
fn resolve_symlink_target(path: &Path) -> PathBuf {
    let standardized = standardize_path(path);
    if let Ok(canon) = fs::canonicalize(&standardized) {
        return canon;
    }

    let mut current = standardized;
    for _ in 0..40 {
        match fs::symlink_metadata(&current) {
            Ok(meta) if meta.file_type().is_symlink() => {
                if let Ok(link_dest) = fs::read_link(&current) {
                    let next = if link_dest.is_absolute() {
                        link_dest
                    } else if let Some(parent) = current.parent() {
                        parent.join(link_dest)
                    } else {
                        link_dest
                    };
                    current = standardize_path(&next);
                    if let Ok(canon) = fs::canonicalize(&current) {
                        return canon;
                    }
                    continue;
                }
                break;
            }
            _ => break,
        }
    }

    if let (Some(parent), Some(name)) = (current.parent(), current.file_name())
        && !parent.as_os_str().is_empty()
        && let Ok(canon_parent) = fs::canonicalize(parent)
    {
        return canon_parent.join(name);
    }

    current
}

fn rename_replacing(tmp: &Path, dest: &Path) -> io::Result<()> {
    match fs::rename(tmp, dest) {
        Ok(()) => Ok(()),
        #[cfg(target_os = "windows")]
        Err(_) if dest.exists() => {
            fs::remove_file(dest)?;
            fs::rename(tmp, dest)
        }
        Err(e) => Err(e),
    }
}

/// Carries the metadata of the file being replaced over to `replacement`: permissions and, on macOS, the
/// creation date and extended attributes (e.g. Finder tags). Best effort, as not every volume supports it.
#[cfg(unix)]
fn copy_metadata(target: &Path, replacement: &File) {
    let Ok(original) = File::open(target) else {
        return;
    };
    let Ok(meta) = original.metadata() else {
        return;
    };
    let _ = replacement.set_permissions(meta.permissions());

    #[cfg(target_os = "macos")]
    {
        use std::ffi::{c_int, c_void};
        use std::os::fd::AsRawFd;
        use std::os::macos::fs::FileTimesExt;

        // <copyfile.h>, part of libSystem.
        const COPYFILE_XATTR: u32 = 1 << 2;
        unsafe extern "C" {
            fn fcopyfile(from: c_int, to: c_int, state: *mut c_void, flags: u32) -> c_int;
        }

        if let Ok(created) = meta.created() {
            let _ = replacement.set_times(fs::FileTimes::new().set_created(created));
        }
        // SAFETY: both descriptors stay open for the call, and a null state is allowed.
        unsafe {
            fcopyfile(
                original.as_raw_fd(),
                replacement.as_raw_fd(),
                std::ptr::null_mut(),
                COPYFILE_XATTR,
            );
        }
    }
}

/// Atomically writes `text` in `encoding` to `path`, resolving symlinks so the link stays intact.
/// An existing file keeps its permissions, creation date and extended attributes.
/// Never creates missing parent directories (returns `FileError::FolderMissing` instead).
pub fn write_document(
    text: &str,
    encoding: TextEncoding,
    path: &Path,
) -> Result<Option<FileVersion>, FileError> {
    let target = resolve_symlink_target(path);
    let Some(parent) = target.parent() else {
        return Err(FileError::FolderMissing);
    };
    if !parent.as_os_str().is_empty() && !parent.is_dir() {
        return Err(FileError::FolderMissing);
    }

    let encoded = encode_bytes(text, encoding);
    let pid = std::process::id();
    let seq = DOC_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = parent.join(format!(".letters-doc.{pid}.{seq}.tmp"));

    let write_res = File::create(&tmp).and_then(|mut file| {
        #[cfg(unix)]
        copy_metadata(&target, &file);
        file.write_all(&encoded)?;
        file.flush()?;
        file.sync_all()
    });
    if let Err(err) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(FileError::Io(err.to_string()));
    }

    if let Err(err) = rename_replacing(&tmp, &target) {
        let _ = fs::remove_file(&tmp);
        return Err(FileError::Io(err.to_string()));
    }

    Ok(current_version(path))
}

/// Returns `true` if `a` and `b` refer to the same file, accounting for relative segments,
/// symlinks, and (on Unix) device/inode identity for case-insensitive volumes and links.
/// Never trims trailing whitespace in filenames.
pub fn is_same_file(a: &Path, b: &Path) -> bool {
    let key_a = resolve_symlink_target(a);
    let key_b = resolve_symlink_target(b);
    if key_a == key_b {
        return true;
    }

    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if let (Ok(ma), Ok(mb)) = (fs::metadata(&key_a), fs::metadata(&key_b)) {
            return ma.dev() == mb.dev() && ma.ino() == mb.ino();
        }
    }

    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    static DIR_SEQ: AtomicU64 = AtomicU64::new(0);

    fn temp_dir(tag: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let seq = DIR_SEQ.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("letters-fileio-{tag}-{nanos}-{seq}"));
        fs::create_dir_all(&dir).unwrap();
        fs::canonicalize(&dir).unwrap_or(dir)
    }

    #[test]
    fn encodings_round_trip_in_original_encoding() {
        let dir = temp_dir("enc");
        let text = "café 👋🏽\r\nzweite Zeile\nthird";
        for encoding in [
            TextEncoding::Utf8,
            TextEncoding::Utf8Bom,
            TextEncoding::Utf16Le,
            TextEncoding::Utf16Be,
        ] {
            let path = dir.join(format!("{encoding:?}.txt"));
            let bytes = encode_bytes(text, encoding);
            fs::write(&path, &bytes).unwrap();

            let doc = read_document(&path).unwrap();
            assert_eq!(doc.text, text);
            assert_eq!(doc.encoding, encoding);
            assert_eq!(doc.version, current_version(&path));

            let written_version = write_document(&doc.text, doc.encoding, &path).unwrap();
            assert_eq!(fs::read(&path).unwrap(), bytes);
            assert_eq!(written_version, current_version(&path));
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn unsupported_encodings_and_binary_files_rejected() {
        let dir = temp_dir("reject");
        let read_raw = |name: &str, bytes: &[u8]| {
            let p = dir.join(name);
            fs::write(&p, bytes).unwrap();
            read_document(&p)
        };

        assert_eq!(
            read_raw("latin1", &[0x63, 0x61, 0x66, 0xE9]),
            Err(FileError::UnsupportedEncoding)
        );
        assert_eq!(
            read_raw("badutf8", &[0xC3, 0x28]),
            Err(FileError::UnsupportedEncoding)
        );
        assert_eq!(
            read_raw("png", &[0x89, 0x50, 0x4E, 0x47, 0x00, 0x00]),
            Err(FileError::BinaryContent)
        );
        assert_eq!(
            read_raw("nul", &[0x61, 0x00, 0x62]),
            Err(FileError::BinaryContent)
        );
        assert_eq!(
            read_raw("odd_le", &[0xFF, 0xFE, 0x61, 0x00, 0x62]),
            Err(FileError::UnsupportedEncoding)
        );
        assert_eq!(
            read_raw("odd_be", &[0xFE, 0xFF, 0x00, 0x61, 0x62]),
            Err(FileError::UnsupportedEncoding)
        );
        assert_eq!(
            read_raw("utf16_nul", &[0xFF, 0xFE, 0x00, 0x00]),
            Err(FileError::BinaryContent)
        );
        // Unpaired surrogate in UTF-16 LE
        assert_eq!(
            read_raw("bad_surrogate", &[0xFF, 0xFE, 0x00, 0xD8]),
            Err(FileError::UnsupportedEncoding)
        );

        let empty = read_raw("empty", &[]).unwrap();
        assert!(empty.text.is_empty());
        assert_eq!(empty.encoding, TextEncoding::Utf8);

        assert_eq!(
            FileError::UnsupportedEncoding.to_string(),
            "Letters can only open UTF-8 or UTF-16 plain-text files."
        );
        assert_eq!(
            FileError::BinaryContent.to_string(),
            "This file isn\u{2019}t plain text."
        );
        assert_eq!(
            FileError::FolderMissing.to_string(),
            "The folder containing this file no longer exists."
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn saving_into_removed_folder_fails_without_creating_it() {
        let dir = temp_dir("missing-folder");
        let path = dir.join("gone").join("notes.txt");
        assert_eq!(
            write_document("x", TextEncoding::Utf8, &path),
            Err(FileError::FolderMissing)
        );
        assert!(!dir.join("gone").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn saving_through_symlink_preserves_link() {
        use std::os::unix::fs::symlink;
        let dir = temp_dir("symlink");
        let target = dir.join("target.txt");
        let link = dir.join("link.txt");
        write_document("original", TextEncoding::Utf8, &target).unwrap();
        symlink(&target, &link).unwrap();

        let doc = read_document(&link).unwrap();
        assert_eq!(doc.text, "original");
        assert_eq!(doc.version, current_version(&target));

        let version = write_document("edited", TextEncoding::Utf8, &link).unwrap();
        assert!(
            fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        assert_eq!(fs::read_link(&link).unwrap(), target);
        assert_eq!(fs::read_to_string(&target).unwrap(), "edited");
        assert_eq!(current_version(&link), version);
        assert!(is_same_file(&link, &target));

        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn saving_keeps_file_metadata() {
        use std::fs::{FileTimes, Permissions};
        use std::os::macos::fs::FileTimesExt;
        use std::os::unix::fs::PermissionsExt;
        use std::process::Command;
        use std::time::Duration;

        let dir = temp_dir("metadata");
        let path = dir.join("tagged.txt");
        write_document("a", TextEncoding::Utf8, &path).unwrap();
        let created = UNIX_EPOCH + Duration::from_secs(1_000_000_000);
        let file = File::options().write(true).open(&path).unwrap();
        file.set_times(FileTimes::new().set_created(created))
            .unwrap();
        file.set_permissions(Permissions::from_mode(0o640)).unwrap();
        drop(file);
        let xattr = |args: &[&str]| {
            let output = Command::new("/usr/bin/xattr")
                .args(args)
                .arg(&path)
                .output()
                .unwrap();
            String::from_utf8(output.stdout).unwrap()
        };
        xattr(&["-w", "com.example.tag", "x"]);

        let before = current_version(&path);
        let after = write_document("b", TextEncoding::Utf8, &path).unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "b");
        assert_ne!(after, before, "the save is visible as a new version");
        let meta = fs::metadata(&path).unwrap();
        assert_eq!(meta.created().unwrap(), created);
        assert_eq!(meta.permissions().mode() & 0o777, 0o640);
        assert_eq!(xattr(&["-p", "com.example.tag"]).trim(), "x");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn trailing_whitespace_filenames_stay_distinct() {
        let dir = temp_dir("trailing-space");
        let plain = dir.join("note.txt");
        let spaced = dir.join("note.txt ");
        write_document("plain", TextEncoding::Utf8, &plain).unwrap();
        write_document("spaced", TextEncoding::Utf8, &spaced).unwrap();

        assert!(!is_same_file(&plain, &spaced));
        assert!(is_same_file(&spaced, &dir.join("sub/../note.txt ")));
        assert!(is_same_file(&plain, &dir.join("./note.txt")));

        let _ = fs::remove_dir_all(&dir);
    }
}
