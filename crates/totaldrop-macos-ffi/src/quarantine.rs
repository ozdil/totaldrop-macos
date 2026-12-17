// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

//! macOS Gatekeeper / XProtect quarantine attribute enforcement (`com.apple.quarantine`).
//!
//! Files and directories received from remote peers are explicitly tagged with
//! `com.apple.quarantine` (using `XATTR_NOFOLLOW` so symlinks are never followed)
//! before the transfer completes, ensuring Gatekeeper notarization checks,
//! App Translocation, and first-launch warnings apply even on unsandboxed
//! Developer ID installations.

use std::io;
#[cfg(test)]
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

/// Standard unapproved remote-download quarantine flags (`0x0081`:
/// `kLSQuarantineFlagsDownload` without the user-approved `0x0040` bit).
const QUARANTINE_FLAGS_HEX: &str = "0081";

/// Downloading agent label shown by macOS Gatekeeper dialogs.
const QUARANTINE_AGENT: &str = "TotalDrop";

/// Formats a canonical macOS `com.apple.quarantine` extended-attribute value
/// (`<flags>;<8-hex-unix-secs>;<agent>;`).
pub(crate) fn format_quarantine_value(unix_secs: u64) -> String {
    format!("{QUARANTINE_FLAGS_HEX};{unix_secs:08x};{QUARANTINE_AGENT};")
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// Recursively collects every non-symlink file and directory under `roots`,
/// never following symbolic links.
#[cfg(test)]
pub(crate) fn collect_non_symlink_targets(roots: &[PathBuf]) -> io::Result<Vec<PathBuf>> {
    let mut targets = Vec::new();
    let mut stack: Vec<PathBuf> = roots.iter().rev().cloned().collect();

    while let Some(current) = stack.pop() {
        let meta = std::fs::symlink_metadata(&current)?;
        if meta.file_type().is_symlink() {
            continue;
        }
        let is_dir = meta.is_dir();
        targets.push(current.clone());
        if is_dir {
            let mut children = Vec::new();
            for entry in std::fs::read_dir(&current)? {
                children.push(entry?.path());
            }
            children.sort();
            for child in children.into_iter().rev() {
                stack.push(child);
            }
        }
    }

    Ok(targets)
}

#[cfg(target_os = "macos")]
mod macos_xattr {
    use std::ffi::{CStr, CString, c_char, c_int, c_void};
    use std::io;
    use std::os::unix::ffi::OsStrExt;
    use std::path::Path;

    const XATTR_NOFOLLOW: c_int = 0x0001;
    const ENOATTR_MACOS: i32 = 93;
    const MAX_XATTR_READ_BYTES: usize = 65_536;
    const QUARANTINE_ATTR: &CStr = c"com.apple.quarantine";

    unsafe extern "C" {
        fn setxattr(
            path: *const c_char,
            name: *const c_char,
            value: *const c_void,
            size: usize,
            position: u32,
            options: c_int,
        ) -> c_int;

        fn getxattr(
            path: *const c_char,
            name: *const c_char,
            value: *mut c_void,
            size: usize,
            position: u32,
            options: c_int,
        ) -> isize;
    }

    fn path_to_cstring(path: &Path) -> io::Result<CString> {
        CString::new(path.as_os_str().as_bytes()).map_err(|_| {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                "path contains interior NUL byte",
            )
        })
    }

    pub(super) fn set_quarantine_xattr(path: &Path, value: &[u8]) -> io::Result<()> {
        let c_path = path_to_cstring(path)?;
        // SAFETY: `c_path` and `QUARANTINE_ATTR` are valid NUL-terminated C strings,
        // `value.as_ptr()` is valid for `value.len()` bytes, and `XATTR_NOFOLLOW`
        // ensures symbolic links are never traversed.
        let rc = unsafe {
            setxattr(
                c_path.as_ptr(),
                QUARANTINE_ATTR.as_ptr(),
                value.as_ptr().cast::<c_void>(),
                value.len(),
                0,
                XATTR_NOFOLLOW,
            )
        };
        if rc == 0 {
            return Ok(());
        }
        // Fail closed on every error (including `ENOTSUP` on volumes without
        // xattr support) so an untagged file is never published to its final path.
        Err(io::Error::last_os_error())
    }

    pub(super) fn read_quarantine_xattr(path: &Path) -> io::Result<Option<String>> {
        let c_path = path_to_cstring(path)?;
        // SAFETY: Passing a null buffer with size 0 queries the attribute byte length
        // per macOS `getxattr(2)` without following symbolic links (`XATTR_NOFOLLOW`).
        let queried = unsafe {
            getxattr(
                c_path.as_ptr(),
                QUARANTINE_ATTR.as_ptr(),
                std::ptr::null_mut(),
                0,
                0,
                XATTR_NOFOLLOW,
            )
        };
        if queried < 0 {
            let err = io::Error::last_os_error();
            if err.raw_os_error() == Some(ENOATTR_MACOS) {
                return Ok(None);
            }
            return Err(err);
        }
        let len = usize::try_from(queried).map_err(|_| {
            io::Error::new(io::ErrorKind::InvalidData, "invalid quarantine xattr size")
        })?;
        if len > MAX_XATTR_READ_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "quarantine xattr exceeds safety bound",
            ));
        }
        let mut buf = vec![0u8; len];
        // SAFETY: `buf` is uniquely owned and valid for writes of `buf.len()` bytes.
        let read_len = unsafe {
            getxattr(
                c_path.as_ptr(),
                QUARANTINE_ATTR.as_ptr(),
                buf.as_mut_ptr().cast::<c_void>(),
                buf.len(),
                0,
                XATTR_NOFOLLOW,
            )
        };
        if read_len < 0 {
            return Err(io::Error::last_os_error());
        }
        let actual = usize::try_from(read_len).map_err(|_| {
            io::Error::new(io::ErrorKind::InvalidData, "invalid quarantine read length")
        })?;
        buf.truncate(actual);
        let text = String::from_utf8(buf).map_err(|_| {
            io::Error::new(io::ErrorKind::InvalidData, "non-UTF-8 quarantine xattr")
        })?;
        Ok(Some(text))
    }
}

/// Applies `com.apple.quarantine` to a single staged file or newly created
/// destination directory *before* placement, refusing symbolic links and
/// failing closed on any extended-attribute write failure (including `ENOTSUP`).
pub(crate) fn apply_quarantine_to_path(path: &std::path::Path) -> io::Result<()> {
    let meta = std::fs::symlink_metadata(path)?;
    if meta.file_type().is_symlink() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "refusing to quarantine symbolic link",
        ));
    }
    let value = format_quarantine_value(now_unix_secs());

    #[cfg(target_os = "macos")]
    {
        macos_xattr::set_quarantine_xattr(path, value.as_bytes())?;
    }

    #[cfg(not(target_os = "macos"))]
    let _ = &value;

    Ok(())
}

/// Applies `com.apple.quarantine` to every placed file and directory (recursively,
/// without following symlinks) on macOS. Returns the number of visited items.
#[cfg(test)]
pub(crate) fn apply_quarantine_to_placed(placed: &[PathBuf]) -> io::Result<usize> {
    let targets = collect_non_symlink_targets(placed)?;
    for target in &targets {
        apply_quarantine_to_path(target)?;
    }
    Ok(targets.len())
}

/// Reads the `com.apple.quarantine` extended attribute of `path` on macOS
/// without following symbolic links (`XATTR_NOFOLLOW`).
///
/// # Errors
///
/// Returns an I/O error if querying or decoding the extended attribute fails
/// (missing attribute returns `Ok(None)`).
#[cfg(target_os = "macos")]
pub fn read_quarantine_xattr(path: &std::path::Path) -> io::Result<Option<String>> {
    macos_xattr::read_quarantine_xattr(path)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::unwrap_used,
        clippy::expect_used,
        clippy::panic,
        clippy::indexing_slicing
    )]

    use super::*;

    #[test]
    fn quarantine_value_uses_canonical_gatekeeper_format() {
        let val = format_quarantine_value(0x6789_abcd);
        assert_eq!(val, "0081;6789abcd;TotalDrop;");
        assert!(val.starts_with("0081;"));
        assert!(val.contains(";TotalDrop;"));
    }

    #[test]
    fn collect_targets_walks_nested_bundle_and_skips_symlinks() {
        let temp_root = std::env::temp_dir().join(format!(
            "totaldrop-mac-quarantine-walk-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&temp_root);
        let bundle = temp_root.join("Untrusted.app");
        let macos_dir = bundle.join("Contents").join("MacOS");
        std::fs::create_dir_all(&macos_dir).unwrap();
        let bin = macos_dir.join("Launcher");
        std::fs::write(&bin, b"#!/bin/sh\necho hi\n").unwrap();

        let outside = temp_root.join("outside-target.txt");
        std::fs::write(&outside, b"do not touch").unwrap();
        #[cfg(unix)]
        std::os::unix::fs::symlink(&outside, bundle.join("Contents").join("escape-link")).unwrap();

        let targets = collect_non_symlink_targets(std::slice::from_ref(&bundle)).unwrap();
        assert!(targets.contains(&bundle));
        assert!(targets.contains(&bundle.join("Contents")));
        assert!(targets.contains(&macos_dir));
        assert!(targets.contains(&bin));
        assert!(!targets.contains(&outside));
        assert!(!targets.contains(&bundle.join("Contents").join("escape-link")));

        let count = apply_quarantine_to_placed(std::slice::from_ref(&bundle)).unwrap();
        assert_eq!(count, targets.len());

        #[cfg(target_os = "macos")]
        {
            for path in [&bundle, &macos_dir, &bin] {
                let attr = read_quarantine_xattr(path).unwrap();
                let val = attr.expect("expected com.apple.quarantine xattr on received item");
                assert!(
                    val.starts_with("0081;"),
                    "unexpected quarantine flags: {val}"
                );
                assert!(
                    val.contains(";TotalDrop;"),
                    "unexpected quarantine agent: {val}"
                );
            }
            assert_eq!(
                read_quarantine_xattr(&outside).unwrap(),
                None,
                "symlink target outside placed directory must never be quarantined"
            );
        }

        let _ = std::fs::remove_dir_all(&temp_root);
    }
}
