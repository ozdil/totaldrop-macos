// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

//! Thin audited C ABI FFI boundary for TotalDrop on macOS (ADR 0009).
//!
//! This crate isolates all `extern "C"` FFI exports into a minimal
//! `staticlib` + `rlib` boundary (`libtotaldrop_macos_ffi.a`) so that
//! `totaldrop-crypto`, `totaldrop-proto`, `totaldrop-core`, `totaldrop-l10n`,
//! and `totaldrop-macos-bridge` remain strictly `#![forbid(unsafe_code)]`.
//!
//! # Memory Ownership & Safety Invariants
//!
//! - Every function returning `*mut c_char` allocates a NUL-terminated UTF-8
//!   JSON or NDJSON buffer via Rust's allocator. Callers MUST release every
//!   non-null pointer via [`totaldrop_mac_string_free`].
//! - Every `extern "C"` entry point wraps its body in
//!   [`std::panic::catch_unwind`] so a Rust panic can never unwind across the
//!   C ABI boundary.
//! - Interior NUL bytes are stripped before constructing [`CString`] buffers so
//!   serialization never fails or truncates mid-payload.

mod quarantine;
mod sessions;

#[cfg(target_os = "macos")]
pub use quarantine::read_quarantine_xattr;

use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::ptr;

use serde::Serialize;
use totaldrop_macos_bridge::{
    CUSTOM_SCHEME_PREFIX, FinderSkipReason, MacHandoffKind, MacHandoffOutcome, MacLinkOutcome,
    MacLocalizationBundle, MacNotificationEventKind, MacTransferConfig, UNIVERSAL_LINK_PREFIX,
    WindowActivity, encode_handoff_envelope, evaluate_lifecycle_policy, format_selection_summary,
    format_transfer_progress, handle_macos_open_url, ingest_handoff_envelope, inspect_send_text,
    plan_macos_notification, supported_locale_descriptors, validate_destination_path,
    validate_finder_file_urls, validate_transfer_config,
};
use totaldrop_proto::TransferCode;

use crate::sessions::FfiTransferConfig;

/// Independent SemVer of the TotalDrop for macOS application (`CFBundleShortVersionString`).
pub const APP_VERSION: &str = env!("CARGO_PKG_VERSION");

/// Version of the synced pure-Rust TotalDrop core workspace crates.
pub const CORE_VERSION: &str = "0.2.0-beta.5";

/// Monotonic numeric Apple bundle build version (`CFBundleVersion`).
pub const BUNDLE_VERSION: &str = "6";

/// Standardized `i32` status code: operation succeeded.
pub const FFI_OK: i32 = 0;

/// Standardized `i32` status code: required pointer argument was null.
pub const FFI_ERR_NULL_POINTER: i32 = -1;

/// Standardized `i32` status code: C string argument was not valid UTF-8.
pub const FFI_ERR_INVALID_UTF8: i32 = -2;

/// Standardized `i32` status code: session handle was `0`, unknown, or destroyed.
pub const FFI_ERR_INVALID_HANDLE: i32 = -3;

/// Standardized `i32` status code: operation invalid for current session state.
pub const FFI_ERR_INVALID_STATE: i32 = -4;

/// Standardized `i32` status code: argument failed domain validation.
pub const FFI_ERR_INVALID_ARG: i32 = -5;

/// Standardized `i32` status code: internal panic or poisoned lock caught at boundary.
pub const FFI_ERR_INTERNAL: i32 = -99;

const FALLBACK_PANIC_JSON: &str = r#"{"ok":false,"error":{"kind":"internal","l10n_key":"errorOther","message":"internal FFI panic"}}"#;
const FALLBACK_SERIALIZE_JSON: &str = r#"{"ok":false,"error":{"kind":"internal","l10n_key":"errorOther","message":"internal JSON serialization failure"}}"#;

#[derive(Serialize)]
struct VersionInfo {
    ok: bool,
    app_version: &'static str,
    core_version: &'static str,
    bundle_version: &'static str,
}

#[derive(Serialize)]
struct FfiErrorEnvelope<'a> {
    ok: bool,
    error: FfiErrorBody<'a>,
}

#[derive(Serialize)]
struct FfiErrorBody<'a> {
    kind: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    l10n_key: Option<&'a str>,
    message: String,
}

#[derive(Serialize)]
struct HandleUrlDto {
    ok: bool,
    outcome: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    display_code: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    canonical_code: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    universal_link: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
}

#[derive(Serialize)]
struct ExtractedCodeDto {
    ok: bool,
    display_code: String,
    canonical_code: String,
    universal_link: String,
    scheme_link: String,
}

#[derive(Serialize)]
struct FinderItemDto {
    path: String,
    normalized_name: String,
    collision_key: String,
    is_directory: bool,
    byte_size: u64,
}

#[derive(Serialize)]
struct FinderSkippedDto {
    raw_url: String,
    reason: &'static str,
}

#[derive(Serialize)]
struct FinderBatchDto {
    ok: bool,
    busy: bool,
    accepted: Vec<FinderItemDto>,
    skipped: Vec<FinderSkippedDto>,
    total_bytes: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    summary_text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    notice: Option<String>,
}

#[derive(Serialize)]
struct SanitizedFilenameDto {
    ok: bool,
    sanitized: String,
    has_hidden_controls: bool,
}

#[derive(Serialize)]
struct SanitizedTextDto {
    ok: bool,
    display_text: String,
    shortened: bool,
    had_hidden_controls: bool,
}

#[derive(Serialize)]
struct FormattedProgressDto {
    ok: bool,
    percent_value: u8,
    percent_text: String,
    done_bytes_text: String,
    total_bytes_text: String,
    fraction_text: String,
    menu_bar_label: String,
}

#[derive(Serialize)]
struct FormattedSelectionDto {
    ok: bool,
    summary: String,
}

#[derive(Serialize)]
struct LocaleDescriptorDto {
    tag: &'static str,
    autonym: &'static str,
    is_rtl: bool,
    is_draft: bool,
}

#[derive(Serialize)]
struct SupportedLocalesDto {
    ok: bool,
    locales: Vec<LocaleDescriptorDto>,
}

#[derive(Serialize)]
struct ConfigValidationDto {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    field: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
}

#[derive(Serialize)]
struct DestinationValidationDto {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    normalized_path: Option<String>,
    display_path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
}

#[derive(Serialize)]
struct SendTextCheckDto {
    ok: bool,
    byte_len: u64,
    max_bytes: u64,
    too_long: bool,
    has_hidden_controls: bool,
    shortened_preview: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    too_long_message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    hidden_controls_message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    shortened_message: Option<String>,
}

#[derive(Serialize)]
struct EncodedHandoffDto {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    envelope_json: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reason: Option<&'static str>,
}

#[derive(Serialize)]
struct IngestedHandoffDto {
    ok: bool,
    outcome: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    reason: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    batch: Option<FinderBatchDto>,
    #[serde(skip_serializing_if = "Option::is_none")]
    text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    text_check: Option<SendTextCheckDto>,
    #[serde(skip_serializing_if = "Option::is_none")]
    display_code: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    canonical_code: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    universal_link: Option<String>,
}

#[derive(Serialize)]
struct NotificationPlanDto {
    ok: bool,
    should_deliver: bool,
    identifier: &'static str,
    title: String,
    body: String,
}

#[derive(Serialize)]
struct LifecyclePolicyDto {
    ok: bool,
    hold_wake_lock: bool,
    wake_lock_reason: String,
    confirm_on_quit: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    quit_title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    quit_body: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    keep_going_label: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    stop_label: Option<String>,
}

fn into_c_string_ptr(mut text: String) -> *mut c_char {
    if text.as_bytes().contains(&0) {
        text.retain(|ch| ch != '\0');
    }
    match CString::new(text) {
        Ok(cstr) => cstr.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

fn serialize_or_error<T: Serialize>(value: &T) -> *mut c_char {
    match serde_json::to_string(value) {
        Ok(json) => into_c_string_ptr(json),
        Err(_) => into_c_string_ptr(FALLBACK_SERIALIZE_JSON.to_owned()),
    }
}

fn error_json(kind: &str, l10n_key: Option<&str>, message: impl Into<String>) -> *mut c_char {
    let raw = message.into();
    let sanitized = totaldrop_l10n::reveal_controls(&raw);
    let envelope = FfiErrorEnvelope {
        ok: false,
        error: FfiErrorBody {
            kind,
            l10n_key,
            message: sanitized,
        },
    };
    serialize_or_error(&envelope)
}

fn guard_ffi_json<F>(f: F) -> *mut c_char
where
    F: FnOnce() -> *mut c_char,
{
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(ptr) => ptr,
        Err(_) => into_c_string_ptr(FALLBACK_PANIC_JSON.to_owned()),
    }
}

fn guard_ffi_u64<F>(f: F) -> u64
where
    F: FnOnce() -> u64,
{
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(0)
}

fn guard_ffi_i32<F>(f: F) -> i32
where
    F: FnOnce() -> i32,
{
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(FFI_ERR_INTERNAL)
}

/// Reads an optional NUL-terminated UTF-8 C string pointer.
///
/// # Safety
///
/// If `ptr` is non-null, it must point to a valid, readable NUL-terminated C
/// string that remains alive for `'a`.
unsafe fn read_optional_c_str<'a>(ptr: *const c_char) -> Result<Option<&'a str>, &'static str> {
    if ptr.is_null() {
        return Ok(None);
    }
    // SAFETY: Caller guarantees non-null `ptr` points to a readable
    // NUL-terminated C string valid for lifetime `'a`.
    let cstr = unsafe { CStr::from_ptr(ptr) };
    match cstr.to_str() {
        Ok(valid) => Ok(Some(valid)),
        Err(_) => Err("input string is not valid UTF-8"),
    }
}

fn parse_preferred_languages(raw: Option<&str>) -> Vec<String> {
    let Some(text) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return vec!["en".to_owned()];
    };
    if text.starts_with('[')
        && let Ok(parsed) = serde_json::from_str::<Vec<String>>(text)
    {
        let filtered: Vec<String> = parsed
            .into_iter()
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty())
            .collect();
        if !filtered.is_empty() {
            return filtered;
        }
    }
    let split: Vec<String> = text
        .split([',', ';'])
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    if split.is_empty() {
        vec!["en".to_owned()]
    } else {
        split
    }
}

fn build_bundle(
    preferred_langs: Option<&str>,
    numeric_locale: Option<&str>,
) -> MacLocalizationBundle {
    let langs = parse_preferred_languages(preferred_langs);
    let numeric = numeric_locale.map(str::trim).filter(|s| !s.is_empty());
    MacLocalizationBundle::from_macos_preferences(&langs, numeric)
}

fn parse_activity(raw: Option<&str>) -> WindowActivity {
    match raw.map(str::trim) {
        Some("transfer_running" | "transferRunning") => WindowActivity::TransferRunning,
        Some("offer_pending" | "offerPending") => WindowActivity::OfferPending,
        Some("showing_received_text" | "showingReceivedText") => {
            WindowActivity::ShowingReceivedText
        }
        _ => WindowActivity::Idle,
    }
}

fn skip_reason_str(reason: &FinderSkipReason) -> &'static str {
    match reason {
        FinderSkipReason::NotLocalFileUrl => "not_local_file_url",
        FinderSkipReason::MissingFileName => "missing_file_name",
        FinderSkipReason::UnsafeFileName => "unsafe_file_name",
        FinderSkipReason::CaseCollision => "case_collision",
        FinderSkipReason::TooManyEntries => "too_many_entries",
        FinderSkipReason::UnreadableOnDisk => "unreadable_on_disk",
    }
}

fn parse_config(raw: Option<&str>) -> Result<MacTransferConfig, &'static str> {
    let Some(text) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(MacTransferConfig::default());
    };
    let dto: FfiTransferConfig =
        serde_json::from_str(text).map_err(|_| "invalid transfer configuration JSON")?;
    Ok(dto.into_mac_config())
}

/// Releases a NUL-terminated UTF-8 string previously allocated by this crate.
///
/// Passing `NULL` is a safe no-op.
///
/// # Safety
///
/// `ptr` must either be null or be a pointer previously returned by a
/// `totaldrop_mac_*` function that has not already been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_string_free(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: Caller guarantees `ptr` came from `CString::into_raw` in this
        // crate and has not been freed before.
        let _ = unsafe { CString::from_raw(ptr) };
    }));
}

/// Returns JSON containing `app_version`, `core_version`, and `bundle_version`.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
#[unsafe(no_mangle)]
pub extern "C" fn totaldrop_mac_version_json() -> *mut c_char {
    guard_ffi_json(|| {
        let info = VersionInfo {
            ok: true,
            app_version: APP_VERSION,
            core_version: CORE_VERSION,
            bundle_version: BUNDLE_VERSION,
        };
        serialize_or_error(&info)
    })
}

/// Exports the negotiated 35-language macOS localization bundle JSON
/// (`locale`, `isRtl`, `isDraft`, `versionLabel`, `strings`).
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string for the
/// duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_ui_bundle_json(
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let raw_json = bundle.export_swiftui_json();
        match serde_json::from_str::<serde_json::Value>(&raw_json) {
            Ok(mut val) => {
                if let Some(obj) = val.as_object_mut() {
                    obj.insert(
                        "versionLabel".to_owned(),
                        serde_json::Value::String(bundle.format_version_label(APP_VERSION)),
                    );
                }
                serialize_or_error(&val)
            }
            Err(_) => into_c_string_ptr(raw_json),
        }
    })
}

/// Returns JSON listing all 35 supported TotalDrop locales (`tag`, `autonym`,
/// `is_rtl`, `is_draft`) computed directly from `totaldrop-l10n`.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
#[unsafe(no_mangle)]
pub extern "C" fn totaldrop_mac_supported_locales_json() -> *mut c_char {
    guard_ffi_json(|| {
        let locales = supported_locale_descriptors()
            .into_iter()
            .map(|d| LocaleDescriptorDto {
                tag: d.tag,
                autonym: d.autonym,
                is_rtl: d.is_rtl,
                is_draft: d.is_draft,
            })
            .collect();
        let dto = SupportedLocalesDto { ok: true, locales };
        serialize_or_error(&dto)
    })
}

/// Routes an incoming `totaldrop://r/...` or `https://totaldrop.app/r#...` URL
/// through [`handle_macos_open_url`].
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string for the
/// duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_handle_url_json(
    raw_url: *const c_char,
    activity: *const c_char,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let url_opt = match unsafe { read_optional_c_str(raw_url) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorInvalidCode"), msg),
        };
        let Some(url) = url_opt else {
            return error_json(
                "null_pointer",
                Some("errorInvalidCode"),
                "raw_url must not be null",
            );
        };
        // SAFETY: Forwarded from this function's safety contract.
        let act = match unsafe { read_optional_c_str(activity) } {
            Ok(v) => parse_activity(v),
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let dto = match handle_macos_open_url(url, act, &bundle) {
            MacLinkOutcome::OpenReceive {
                display_code,
                canonical_code,
                universal_link,
            } => HandleUrlDto {
                ok: true,
                outcome: "open_receive",
                display_code: Some(display_code),
                canonical_code: Some(canonical_code),
                universal_link: Some(universal_link),
                message: None,
            },
            MacLinkOutcome::Busy { message } => HandleUrlDto {
                ok: true,
                outcome: "busy",
                display_code: None,
                canonical_code: None,
                universal_link: None,
                message: Some(message),
            },
            MacLinkOutcome::Rejected => HandleUrlDto {
                ok: false,
                outcome: "rejected",
                display_code: None,
                canonical_code: None,
                universal_link: None,
                message: Some(bundle.text("errorInvalidCode")),
            },
        };
        serialize_or_error(&dto)
    })
}

/// Extracts a normalized TotalDrop transfer code from clipboard or QR text.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// `raw_text` must either be null or point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_extract_clipboard_code_json(
    raw_text: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let text_opt = match unsafe { read_optional_c_str(raw_text) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorInvalidCode"), msg),
        };
        let Some(text) = text_opt else {
            return error_json(
                "null_pointer",
                Some("errorInvalidCode"),
                "raw_text must not be null",
            );
        };
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return error_json(
                "empty",
                Some("receiveCodeInvalid"),
                "clipboard text is empty",
            );
        }
        let found = TransferCode::from_link(trimmed)
            .or_else(|| TransferCode::parse(trimmed).ok())
            .or_else(|| TransferCode::find(trimmed));
        let Some(code) = found else {
            return error_json(
                "no_code_found",
                Some("errorInvalidCode"),
                "no valid TotalDrop transfer code found",
            );
        };
        let display_code = code.to_english();
        let dto = ExtractedCodeDto {
            ok: true,
            canonical_code: code.canonical(),
            universal_link: format!("{UNIVERSAL_LINK_PREFIX}{display_code}"),
            scheme_link: format!("{CUSTOM_SCHEME_PREFIX}{display_code}"),
            display_code,
        };
        serialize_or_error(&dto)
    })
}

/// Validates a JSON array of `file://` URLs handed over by Finder or
/// drag-and-drop through [`validate_finder_file_urls`].
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_validate_finder_urls_json(
    urls_json: *const c_char,
    activity: *const c_char,
    verify_on_disk: bool,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let urls_opt = match unsafe { read_optional_c_str(urls_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let Some(urls_str) = urls_opt else {
            return error_json(
                "null_pointer",
                Some("errorOther"),
                "urls_json must not be null",
            );
        };
        let raw_urls: Vec<String> = match serde_json::from_str(urls_str) {
            Ok(list) => list,
            Err(_) => {
                return error_json(
                    "invalid_json",
                    Some("errorOther"),
                    "urls_json must be a JSON array of strings",
                );
            }
        };
        // SAFETY: Forwarded from this function's safety contract.
        let act = match unsafe { read_optional_c_str(activity) } {
            Ok(v) => parse_activity(v),
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let batch = validate_finder_file_urls(&raw_urls, act, verify_on_disk, &bundle);
        let dto = FinderBatchDto {
            ok: true,
            busy: batch.busy,
            accepted: batch
                .accepted
                .into_iter()
                .map(|item| FinderItemDto {
                    path: item.path.to_string_lossy().into_owned(),
                    normalized_name: item.normalized_name,
                    collision_key: item.collision_key,
                    is_directory: item.is_directory,
                    byte_size: item.byte_size,
                })
                .collect(),
            skipped: batch
                .skipped
                .into_iter()
                .map(|(raw_url, reason)| FinderSkippedDto {
                    raw_url: totaldrop_l10n::reveal_controls(&raw_url),
                    reason: skip_reason_str(&reason),
                })
                .collect(),
            total_bytes: batch.total_bytes,
            summary_text: batch.summary_text,
            notice: batch.notice,
        };
        serialize_or_error(&dto)
    })
}

/// Sanitizes a peer-supplied filename via `totaldrop_l10n::reveal_controls`.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// `raw_name` must either be null or point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_sanitize_filename_json(
    raw_name: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let name_opt = match unsafe { read_optional_c_str(raw_name) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let Some(name) = name_opt else {
            return error_json(
                "null_pointer",
                Some("errorOther"),
                "raw_name must not be null",
            );
        };
        let sanitized = totaldrop_l10n::reveal_controls(name);
        let has_hidden_controls = sanitized != name;
        let dto = SanitizedFilenameDto {
            ok: true,
            sanitized,
            has_hidden_controls,
        };
        serialize_or_error(&dto)
    })
}

/// Sanitizes received text for display via
/// [`MacLocalizationBundle::sanitize_received_text`].
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// `raw_text` must either be null or point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_sanitize_text_json(raw_text: *const c_char) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let text_opt = match unsafe { read_optional_c_str(raw_text) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let Some(text) = text_opt else {
            return error_json(
                "null_pointer",
                Some("errorOther"),
                "raw_text must not be null",
            );
        };
        let bundle = build_bundle(None, None);
        let res = bundle.sanitize_received_text(text);
        let dto = SanitizedTextDto {
            ok: true,
            display_text: res.display_text,
            shortened: res.shortened,
            had_hidden_controls: res.had_hidden_controls,
        };
        serialize_or_error(&dto)
    })
}

/// Formats regional transfer progress strings and compact `MenuBarExtra` text.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_format_progress_json(
    done_bytes: u64,
    total_bytes: u64,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let prog = format_transfer_progress(done_bytes, total_bytes, &bundle);
        let dto = FormattedProgressDto {
            ok: true,
            percent_value: prog.percent_value,
            percent_text: prog.percent_text,
            done_bytes_text: prog.done_bytes_text,
            total_bytes_text: prog.total_bytes_text,
            fraction_text: prog.fraction_text,
            menu_bar_label: prog.menu_bar_label,
        };
        serialize_or_error(&dto)
    })
}

/// Formats localized item count and byte total (`itemsAndSize`).
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_format_selection_json(
    item_count: u64,
    total_bytes: u64,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let count_usize = usize::try_from(item_count).unwrap_or(usize::MAX);
        let dto = FormattedSelectionDto {
            ok: true,
            summary: format_selection_summary(count_usize, total_bytes, &bundle),
        };
        serialize_or_error(&dto)
    })
}

/// Validates a transfer configuration JSON object (`server`, `relay`, `stun`,
/// `privacy_mode`) strictly in Rust.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_validate_config_json(
    config_json: *const c_char,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let cfg_str = match unsafe { read_optional_c_str(config_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorBadServer"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let config = match parse_config(cfg_str) {
            Ok(c) => c,
            Err(_) => {
                let dto = ConfigValidationDto {
                    ok: false,
                    field: Some("server"),
                    message: Some(bundle.text("errorBadServer")),
                };
                return serialize_or_error(&dto);
            }
        };
        let res = validate_transfer_config(&config, &bundle);
        let dto = ConfigValidationDto {
            ok: res.ok,
            field: res.field,
            message: res.message,
        };
        serialize_or_error(&dto)
    })
}

/// Validates a macOS receive destination directory path strictly in Rust.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_validate_destination_json(
    dest_path: *const c_char,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let path_opt = match unsafe { read_optional_c_str(dest_path) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorStorage"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let raw_path = path_opt.unwrap_or_default();
        let res = validate_destination_path(raw_path, &bundle);
        let dto = DestinationValidationDto {
            ok: res.ok,
            normalized_path: res.normalized_path,
            display_path: res.display_path,
            message: res.message,
        };
        serialize_or_error(&dto)
    })
}

/// Inspects Send text strictly in Rust for `MAX_TEXT` byte limit, hidden
/// Bidi/control characters, and inline display truncation.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// When `text_len > 0`, `raw_text` must point to at least `text_len` readable
/// bytes. Each non-null C-string pointer must point to a valid NUL-terminated
/// C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_inspect_send_text_json(
    raw_text: *const c_char,
    text_len: u64,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        let text = if raw_text.is_null() || text_len == 0 {
            ""
        } else {
            let Ok(len) = usize::try_from(text_len) else {
                return error_json("invalid_utf8", Some("errorOther"), "text length overflow");
            };
            // SAFETY: Forwarded from this function's safety contract (`raw_text`
            // is non-null and valid for `len` bytes).
            let raw_bytes = unsafe { std::slice::from_raw_parts(raw_text.cast::<u8>(), len) };
            match std::str::from_utf8(raw_bytes) {
                Ok(s) => s,
                Err(_) => return error_json("invalid_utf8", Some("errorOther"), "invalid UTF-8"),
            }
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let check = inspect_send_text(text, &bundle);
        let dto = SendTextCheckDto {
            ok: check.ok,
            byte_len: check.byte_len,
            max_bytes: check.max_bytes,
            too_long: check.too_long,
            has_hidden_controls: check.has_hidden_controls,
            shortened_preview: check.shortened_preview,
            too_long_message: check.too_long_message,
            hidden_controls_message: check.hidden_controls_message,
            shortened_message: check.shortened_message,
        };
        serialize_or_error(&dto)
    })
}

/// Encodes a bounded, versioned JSON handoff envelope (`"files"`, `"text"`, or `"url"`)
/// for `FinderShareExtension`, macOS Services, or Dock drops.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// When `text_len > 0`, `text` must point to at least `text_len` readable UTF-8
/// bytes (which may contain embedded NUL bytes). Every other non-null pointer
/// must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_encode_handoff_json(
    kind: *const c_char,
    items_json: *const c_char,
    text: *const c_char,
    text_len: u64,
    url: *const c_char,
    now_unix_secs: u64,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let kind_opt = match unsafe { read_optional_c_str(kind) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let Some(parsed_kind) = kind_opt.and_then(MacHandoffKind::parse) else {
            return serialize_or_error(&EncodedHandoffDto {
                ok: false,
                envelope_json: None,
                reason: Some("unknown_kind"),
            });
        };
        // SAFETY: Forwarded from this function's safety contract.
        let items_opt = match unsafe { read_optional_c_str(items_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let items: Vec<String> = match items_opt.map(str::trim).filter(|s| !s.is_empty()) {
            Some(raw) => match serde_json::from_str::<Vec<String>>(raw) {
                Ok(list) => list,
                Err(_) => {
                    return serialize_or_error(&EncodedHandoffDto {
                        ok: false,
                        envelope_json: None,
                        reason: Some("invalid_items_json"),
                    });
                }
            },
            None => Vec::new(),
        };
        let text_opt = if text.is_null() {
            if text_len > 0 {
                return error_json(
                    "invalid_utf8",
                    Some("errorOther"),
                    "null text pointer with nonzero length",
                );
            }
            None
        } else if text_len == 0 {
            Some("")
        } else {
            let Ok(len) = usize::try_from(text_len) else {
                return error_json("invalid_utf8", Some("errorOther"), "text length overflow");
            };
            // SAFETY: Forwarded from this function's safety contract (`text` is
            // non-null and valid for `len` bytes).
            let raw_bytes = unsafe { std::slice::from_raw_parts(text.cast::<u8>(), len) };
            match std::str::from_utf8(raw_bytes) {
                Ok(s) => Some(s),
                Err(_) => return error_json("invalid_utf8", Some("errorOther"), "invalid UTF-8"),
            }
        };
        // SAFETY: Forwarded from this function's safety contract.
        let url_opt = match unsafe { read_optional_c_str(url) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };

        match encode_handoff_envelope(parsed_kind, &items, text_opt, url_opt, now_unix_secs) {
            Ok(envelope) => serialize_or_error(&EncodedHandoffDto {
                ok: true,
                envelope_json: Some(envelope),
                reason: None,
            }),
            Err(reason) => serialize_or_error(&EncodedHandoffDto {
                ok: false,
                envelope_json: None,
                reason: Some(reason),
            }),
        }
    })
}

/// Validates and routes a bounded, TTL-checked handoff envelope strictly in Rust.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_ingest_handoff_json(
    envelope_json: *const c_char,
    activity: *const c_char,
    now_unix_secs: u64,
    verify_on_disk: bool,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let env_opt = match unsafe { read_optional_c_str(envelope_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let act = match unsafe { read_optional_c_str(activity) } {
            Ok(v) => parse_activity(v),
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let raw_env = env_opt.unwrap_or_default();

        let dto =
            match ingest_handoff_envelope(raw_env, act, now_unix_secs, verify_on_disk, &bundle) {
                MacHandoffOutcome::OpenSendFiles { batch } => IngestedHandoffDto {
                    ok: true,
                    outcome: "open_send_files",
                    reason: None,
                    message: batch.notice.clone(),
                    batch: Some(FinderBatchDto {
                        ok: true,
                        busy: batch.busy,
                        accepted: batch
                            .accepted
                            .into_iter()
                            .map(|item| FinderItemDto {
                                path: item.path.to_string_lossy().into_owned(),
                                normalized_name: item.normalized_name,
                                collision_key: item.collision_key,
                                is_directory: item.is_directory,
                                byte_size: item.byte_size,
                            })
                            .collect(),
                        skipped: batch
                            .skipped
                            .into_iter()
                            .map(|(raw_url, reason)| FinderSkippedDto {
                                raw_url: totaldrop_l10n::reveal_controls(&raw_url),
                                reason: skip_reason_str(&reason),
                            })
                            .collect(),
                        total_bytes: batch.total_bytes,
                        summary_text: batch.summary_text,
                        notice: batch.notice,
                    }),
                    text: None,
                    text_check: None,
                    display_code: None,
                    canonical_code: None,
                    universal_link: None,
                },
                MacHandoffOutcome::OpenSendText { text, check } => IngestedHandoffDto {
                    ok: true,
                    outcome: "open_send_text",
                    reason: None,
                    message: check.hidden_controls_message.clone(),
                    batch: None,
                    text: Some(text),
                    text_check: Some(SendTextCheckDto {
                        ok: check.ok,
                        byte_len: check.byte_len,
                        max_bytes: check.max_bytes,
                        too_long: check.too_long,
                        has_hidden_controls: check.has_hidden_controls,
                        shortened_preview: check.shortened_preview,
                        too_long_message: check.too_long_message,
                        hidden_controls_message: check.hidden_controls_message,
                        shortened_message: check.shortened_message,
                    }),
                    display_code: None,
                    canonical_code: None,
                    universal_link: None,
                },
                MacHandoffOutcome::OpenReceive {
                    display_code,
                    canonical_code,
                    universal_link,
                } => IngestedHandoffDto {
                    ok: true,
                    outcome: "open_receive",
                    reason: None,
                    message: None,
                    batch: None,
                    text: None,
                    text_check: None,
                    display_code: Some(display_code),
                    canonical_code: Some(canonical_code),
                    universal_link: Some(universal_link),
                },
                MacHandoffOutcome::Busy { message } => IngestedHandoffDto {
                    ok: true,
                    outcome: "busy",
                    reason: Some("busy"),
                    message: Some(message),
                    batch: None,
                    text: None,
                    text_check: None,
                    display_code: None,
                    canonical_code: None,
                    universal_link: None,
                },
                MacHandoffOutcome::Expired => IngestedHandoffDto {
                    ok: false,
                    outcome: "expired",
                    reason: Some("expired"),
                    message: None,
                    batch: None,
                    text: None,
                    text_check: None,
                    display_code: None,
                    canonical_code: None,
                    universal_link: None,
                },
                MacHandoffOutcome::Rejected { reason, message } => IngestedHandoffDto {
                    ok: false,
                    outcome: "rejected",
                    reason: Some(reason),
                    message,
                    batch: None,
                    text: None,
                    text_check: None,
                    display_code: None,
                    canonical_code: None,
                    universal_link: None,
                },
            };
        serialize_or_error(&dto)
    })
}

/// Plans a privacy-hardened macOS `UNUserNotificationCenter` notification
/// strictly in Rust (background-only, zero plaintext or technical error leakage).
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_plan_notification_json(
    event_kind: *const c_char,
    is_sender: bool,
    is_text: bool,
    files_failed: u64,
    headline: *const c_char,
    summary: *const c_char,
    app_is_active: bool,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let kind_opt = match unsafe { read_optional_c_str(event_kind) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let headline_opt = match unsafe { read_optional_c_str(headline) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let summary_opt = match unsafe { read_optional_c_str(summary) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let parsed_kind = kind_opt
            .map(MacNotificationEventKind::parse)
            .unwrap_or(MacNotificationEventKind::Other);
        let plan = plan_macos_notification(
            parsed_kind,
            is_sender,
            is_text,
            files_failed,
            headline_opt,
            summary_opt,
            app_is_active,
            &bundle,
        );
        let dto = NotificationPlanDto {
            ok: true,
            should_deliver: plan.should_deliver,
            identifier: plan.identifier,
            title: plan.title,
            body: plan.body,
        };
        serialize_or_error(&dto)
    })
}

/// Evaluates macOS keep-awake (`IOPMAssertion`) and graceful quit confirmation
/// policy strictly in Rust.
///
/// The returned pointer must be freed with [`totaldrop_mac_string_free`].
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_lifecycle_policy_json(
    phase: *const c_char,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> *mut c_char {
    guard_ffi_json(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let phase_opt = match unsafe { read_optional_c_str(phase) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let langs = match unsafe { read_optional_c_str(preferred_langs_json) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        // SAFETY: Forwarded from this function's safety contract.
        let numeric = match unsafe { read_optional_c_str(numeric_locale) } {
            Ok(v) => v,
            Err(msg) => return error_json("invalid_utf8", Some("errorOther"), msg),
        };
        let bundle = build_bundle(langs, numeric);
        let policy = evaluate_lifecycle_policy(phase_opt.unwrap_or("idle"), &bundle);
        let dto = LifecyclePolicyDto {
            ok: true,
            hold_wake_lock: policy.hold_wake_lock,
            wake_lock_reason: policy.wake_lock_reason,
            confirm_on_quit: policy.confirm_on_quit,
            quit_title: policy.quit_title,
            quit_body: policy.quit_body,
            keep_going_label: policy.keep_going_label,
            stop_label: policy.stop_label,
        };
        serialize_or_error(&dto)
    })
}

/// Starts an asynchronous file/folder send session.
///
/// Returns a monotonic non-zero handle, or `0` on invalid input.
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_session_start_send_files(
    paths_json: *const c_char,
    config_json: *const c_char,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> u64 {
    guard_ffi_u64(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(Some(paths_str)) = (unsafe { read_optional_c_str(paths_json) }) else {
            return 0;
        };
        let Ok(raw_paths) = serde_json::from_str::<Vec<String>>(paths_str) else {
            return 0;
        };
        let paths: Vec<PathBuf> = raw_paths
            .into_iter()
            .filter(|p| !p.trim().is_empty())
            .map(PathBuf::from)
            .collect();
        if paths.is_empty() {
            return 0;
        }
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(cfg_str) = (unsafe { read_optional_c_str(config_json) }) else {
            return 0;
        };
        let Ok(config) = parse_config(cfg_str) else {
            return 0;
        };
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(langs) = (unsafe { read_optional_c_str(preferred_langs_json) }) else {
            return 0;
        };
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(numeric) = (unsafe { read_optional_c_str(numeric_locale) }) else {
            return 0;
        };
        let bundle = build_bundle(langs, numeric);
        if !validate_transfer_config(&config, &bundle).ok {
            return 0;
        }
        sessions::start_send_files(paths, config, bundle)
    })
}

/// Starts an asynchronous inline text send session.
///
/// Accepts an explicit UTF-8 byte buffer (`text_utf8`, `text_len`) so embedded
/// NUL code points (`U+0000`) are preserved rather than silently truncated.
///
/// Returns a monotonic non-zero handle, or `0` on invalid input.
///
/// # Safety
///
/// `text_utf8` must be non-null and valid for reads of `text_len` bytes.
/// Each other non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_session_start_send_text(
    text_utf8: *const c_char,
    text_len: u64,
    config_json: *const c_char,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> u64 {
    guard_ffi_u64(|| {
        if text_utf8.is_null() || text_len == 0 || text_len > totaldrop_core::MAX_TEXT {
            return 0;
        }
        let Ok(len) = usize::try_from(text_len) else {
            return 0;
        };
        // SAFETY: Forwarded from this function's safety contract (`text_utf8`
        // is non-null and valid for `len` bytes).
        let raw_bytes = unsafe { std::slice::from_raw_parts(text_utf8.cast::<u8>(), len) };
        let Ok(raw_text) = std::str::from_utf8(raw_bytes) else {
            return 0;
        };
        if raw_text.is_empty()
            || u64::try_from(raw_text.len()).unwrap_or(u64::MAX) > totaldrop_core::MAX_TEXT
        {
            return 0;
        }
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(cfg_str) = (unsafe { read_optional_c_str(config_json) }) else {
            return 0;
        };
        let Ok(config) = parse_config(cfg_str) else {
            return 0;
        };
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(langs) = (unsafe { read_optional_c_str(preferred_langs_json) }) else {
            return 0;
        };
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(numeric) = (unsafe { read_optional_c_str(numeric_locale) }) else {
            return 0;
        };
        let bundle = build_bundle(langs, numeric);
        if !validate_transfer_config(&config, &bundle).ok {
            return 0;
        }
        sessions::start_send_text(raw_text.to_owned(), config, bundle)
    })
}

/// Starts an asynchronous receive session for `code_or_link`.
///
/// Returns a monotonic non-zero handle, or `0` on invalid input.
///
/// # Safety
///
/// Each non-null pointer must point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_session_start_receive(
    code_or_link: *const c_char,
    config_json: *const c_char,
    preferred_langs_json: *const c_char,
    numeric_locale: *const c_char,
) -> u64 {
    guard_ffi_u64(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(Some(raw_code)) = (unsafe { read_optional_c_str(code_or_link) }) else {
            return 0;
        };
        let trimmed = raw_code.trim();
        if trimmed.is_empty() {
            return 0;
        }
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(cfg_str) = (unsafe { read_optional_c_str(config_json) }) else {
            return 0;
        };
        let Ok(config) = parse_config(cfg_str) else {
            return 0;
        };
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(langs) = (unsafe { read_optional_c_str(preferred_langs_json) }) else {
            return 0;
        };
        // SAFETY: Forwarded from this function's safety contract.
        let Ok(numeric) = (unsafe { read_optional_c_str(numeric_locale) }) else {
            return 0;
        };
        let bundle = build_bundle(langs, numeric);
        if !validate_transfer_config(&config, &bundle).ok {
            return 0;
        }
        sessions::start_receive(trimmed.to_owned(), config, bundle)
    })
}

/// Accepts a pending incoming offer for `handle`.
///
/// Preserves the exact destination path verbatim (without trimming whitespace);
/// `NULL` and empty strings are treated as `None` (valid for text offers).
///
/// # Safety
///
/// `dest_dir` must either be null (for text offers) or point to a valid
/// NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn totaldrop_mac_session_accept_offer(
    handle: u64,
    dest_dir: *const c_char,
) -> i32 {
    guard_ffi_i32(|| {
        // SAFETY: Forwarded from this function's safety contract.
        let dir_opt = match unsafe { read_optional_c_str(dest_dir) } {
            Ok(v) => v.filter(|s| !s.is_empty()).map(PathBuf::from),
            Err(_) => return FFI_ERR_INVALID_UTF8,
        };
        sessions::accept_offer(handle, dir_opt)
    })
}

/// Declines a pending incoming offer for `handle`.
#[unsafe(no_mangle)]
pub extern "C" fn totaldrop_mac_session_decline_offer(handle: u64) -> i32 {
    guard_ffi_i32(|| sessions::decline_offer(handle))
}

/// Signals cancellation for an active transfer session `handle`.
#[unsafe(no_mangle)]
pub extern "C" fn totaldrop_mac_session_stop(handle: u64) -> i32 {
    guard_ffi_i32(|| sessions::stop_session(handle))
}

/// Drains pending NDJSON event lines for `handle`.
///
/// Returns an empty string when no new events are queued, or an error JSON line
/// if `handle` is unknown. Caller must free with [`totaldrop_mac_string_free`].
#[unsafe(no_mangle)]
pub extern "C" fn totaldrop_mac_session_poll_events_ndjson(handle: u64) -> *mut c_char {
    guard_ffi_json(|| match sessions::poll_events_ndjson(handle) {
        Some(ndjson) => into_c_string_ptr(ndjson),
        None => error_json(
            "invalid_handle",
            Some("errorOther"),
            "unknown session handle",
        ),
    })
}

/// Cancels (if active) and destroys `handle`.
#[unsafe(no_mangle)]
pub extern "C" fn totaldrop_mac_session_destroy(handle: u64) -> i32 {
    guard_ffi_i32(|| sessions::destroy_session(handle))
}

/// Polls whether background teardown cleanup for `handle` has completed.
/// Returns `1` when complete, `0` while still running (aborting the inner task
/// immediately when `force_abort` is true), or `FFI_ERR_INVALID_HANDLE` if `handle == 0`.
#[unsafe(no_mangle)]
pub extern "C" fn totaldrop_mac_session_poll_destroy(handle: u64, force_abort: bool) -> i32 {
    guard_ffi_i32(|| sessions::poll_destroy_session(handle, force_abort))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::unwrap_used,
        clippy::expect_used,
        clippy::panic,
        clippy::indexing_slicing,
        clippy::undocumented_unsafe_blocks
    )]

    use std::collections::HashMap;
    use std::net::SocketAddr;
    use std::sync::Arc;
    use std::time::{Duration, Instant};

    use futures_util::{SinkExt, StreamExt};
    use serde_json::{Value, json};
    use tokio::net::TcpListener;
    use tokio::sync::{Mutex, mpsc};
    use tokio_tungstenite::tungstenite::Message;

    use super::*;

    fn take_string(ptr: *mut c_char) -> String {
        assert!(!ptr.is_null(), "FFI returned null string pointer");
        let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
        unsafe { totaldrop_mac_string_free(ptr) };
        text
    }

    fn take_json(ptr: *mut c_char) -> Value {
        let raw = take_string(ptr);
        serde_json::from_str(&raw).unwrap_or_else(|e| panic!("invalid JSON {raw:?}: {e}"))
    }

    fn cstr(s: &str) -> CString {
        CString::new(s).unwrap()
    }

    #[test]
    fn version_and_string_free_contract() {
        unsafe { totaldrop_mac_string_free(ptr::null_mut()) };
        let v = take_json(totaldrop_mac_version_json());
        assert_eq!(v["ok"], true);
        assert_eq!(v["app_version"], APP_VERSION);
        assert_eq!(v["core_version"], CORE_VERSION);
        assert_eq!(v["bundle_version"], BUNDLE_VERSION);
        assert!(
            BUNDLE_VERSION.chars().all(|c| c.is_ascii_digit()),
            "CFBundleVersion must be strictly numeric"
        );
    }

    #[test]
    fn ui_bundle_negotiates_english_turkish_and_arabic_rtl() {
        let en = take_json(unsafe {
            totaldrop_mac_ui_bundle_json(cstr(r#"["en-US"]"#).as_ptr(), cstr("en_US").as_ptr())
        });
        assert_eq!(en["locale"], "en");
        assert_eq!(en["isRtl"], false);
        assert!(en["strings"]["verificationTitle"].is_string());

        let tr = take_json(unsafe {
            totaldrop_mac_ui_bundle_json(cstr("tr-TR,en-US").as_ptr(), cstr("tr_TR").as_ptr())
        });
        assert_eq!(tr["locale"], "tr");
        assert_eq!(tr["isRtl"], false);

        let ar = take_json(unsafe {
            totaldrop_mac_ui_bundle_json(cstr(r#"["ar-SA"]"#).as_ptr(), cstr("ar_SA").as_ptr())
        });
        assert_eq!(ar["locale"], "ar");
        assert_eq!(ar["isRtl"], true);
    }

    #[test]
    fn handle_url_and_clipboard_code_extraction() {
        let ok = take_json(unsafe {
            totaldrop_mac_handle_url_json(
                cstr("https://totaldrop.app/r#7-harbor-rocket").as_ptr(),
                cstr("idle").as_ptr(),
                ptr::null(),
                ptr::null(),
            )
        });
        assert_eq!(ok["ok"], true);
        assert_eq!(ok["outcome"], "open_receive");
        assert_eq!(ok["display_code"], "7-harbor-rocket");

        let busy = take_json(unsafe {
            totaldrop_mac_handle_url_json(
                cstr("totaldrop://r/7-harbor-rocket").as_ptr(),
                cstr("transfer_running").as_ptr(),
                cstr("en-US").as_ptr(),
                ptr::null(),
            )
        });
        assert_eq!(busy["outcome"], "busy");
        assert!(busy["message"].as_str().is_some_and(|m| !m.is_empty()));

        let rejected = take_json(unsafe {
            totaldrop_mac_handle_url_json(
                cstr("https://evil.example/r#7-harbor-rocket").as_ptr(),
                cstr("idle").as_ptr(),
                ptr::null(),
                ptr::null(),
            )
        });
        assert_eq!(rejected["ok"], false);
        assert_eq!(rejected["outcome"], "rejected");

        let clip = take_json(unsafe {
            totaldrop_mac_extract_clipboard_code_json(
                cstr("Get my files with TotalDrop. Code: 9-harbor-rocket").as_ptr(),
            )
        });
        assert_eq!(clip["ok"], true);
        assert_eq!(clip["display_code"], "9-harbor-rocket");
        assert_eq!(
            clip["universal_link"],
            "https://totaldrop.app/r#9-harbor-rocket"
        );

        let null_err = take_json(unsafe { totaldrop_mac_extract_clipboard_code_json(ptr::null()) });
        assert_eq!(null_err["ok"], false);
        assert_eq!(null_err["error"]["kind"], "null_pointer");
    }

    #[test]
    fn finder_url_validation_normalizes_nfd_and_detects_case_collisions() {
        let urls = serde_json::to_string(&vec![
            "file:///Users/ada/A/Cafe%CC%81.pdf",
            "file:///Users/ada/B/caf%C3%A9.pdf",
            "https://example.org/not-local.txt",
        ])
        .unwrap();
        let res = take_json(unsafe {
            totaldrop_mac_validate_finder_urls_json(
                cstr(&urls).as_ptr(),
                cstr("idle").as_ptr(),
                false,
                cstr("en-US").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(res["ok"], true);
        assert_eq!(res["busy"], false);
        assert_eq!(res["accepted"].as_array().unwrap().len(), 1);
        assert_eq!(res["accepted"][0]["normalized_name"], "Café.pdf");
        assert_eq!(res["skipped"].as_array().unwrap().len(), 2);
        assert_eq!(res["skipped"][0]["reason"], "case_collision");
        assert_eq!(res["skipped"][1]["reason"], "not_local_file_url");
    }

    #[test]
    fn sanitize_and_progress_helpers() {
        let name = take_json(unsafe {
            totaldrop_mac_sanitize_filename_json(cstr("invoice\u{202E}fdp.app").as_ptr())
        });
        assert_eq!(name["ok"], true);
        assert_eq!(name["has_hidden_controls"], true);
        assert_eq!(name["sanitized"], "invoice<U+202E>fdp.app");

        let text = take_json(unsafe {
            totaldrop_mac_sanitize_text_json(cstr("hello\u{202E}world\r\nline2").as_ptr())
        });
        assert_eq!(text["ok"], true);
        assert_eq!(text["had_hidden_controls"], true);
        assert_eq!(text["shortened"], false);
        assert_eq!(text["display_text"], "hello<U+202E>world\nline2");

        let prog = take_json(unsafe {
            totaldrop_mac_format_progress_json(
                999_999,
                1_000_000,
                cstr("de-DE").as_ptr(),
                cstr("de_DE").as_ptr(),
            )
        });
        assert_eq!(prog["ok"], true);
        assert_eq!(prog["percent_value"], 99);
        assert!(prog["done_bytes_text"].as_str().unwrap().contains(','));

        let sel = take_json(unsafe {
            totaldrop_mac_format_selection_json(
                3,
                1_500_000,
                cstr("en-US").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(sel["ok"], true);
        assert!(sel["summary"].as_str().is_some_and(|s| !s.is_empty()));
    }

    #[test]
    fn invalid_session_handles_return_documented_error_codes() {
        assert_eq!(
            unsafe { totaldrop_mac_session_accept_offer(0, ptr::null()) },
            FFI_ERR_INVALID_HANDLE
        );
        assert_eq!(
            totaldrop_mac_session_decline_offer(999_999),
            FFI_ERR_INVALID_HANDLE
        );
        assert_eq!(totaldrop_mac_session_stop(999_999), FFI_ERR_INVALID_HANDLE);
        assert_eq!(
            totaldrop_mac_session_destroy(999_999),
            FFI_ERR_INVALID_HANDLE
        );
        let poll = take_json(totaldrop_mac_session_poll_events_ndjson(999_999));
        assert_eq!(poll["ok"], false);
        assert_eq!(poll["error"]["kind"], "invalid_handle");
    }

    // -----------------------------------------------------------------------
    // Embedded loopback rendezvous server for real C ABI E2E transfer tests
    // -----------------------------------------------------------------------

    use totaldrop_proto::wire::{ClientMessage, ServerMessage};

    #[derive(Default)]
    struct MockRendezvousState {
        next_nameplate: u32,
        mailboxes: HashMap<u32, MockMailbox>,
    }

    struct MockMailbox {
        id: [u8; 16],
        messages: Vec<(usize, String, Vec<u8>)>,
        peers: Vec<(usize, mpsc::UnboundedSender<Message>)>,
    }

    async fn spawn_loopback_rendezvous() -> (SocketAddr, tokio::task::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let state = Arc::new(Mutex::new(MockRendezvousState {
            next_nameplate: 7,
            mailboxes: HashMap::new(),
        }));
        let handle = tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                let state = Arc::clone(&state);
                tokio::spawn(async move {
                    let Ok(ws) = tokio_tungstenite::accept_async(stream).await else {
                        return;
                    };
                    let (mut sink, mut stream) = ws.split();
                    let (tx, mut rx) = mpsc::unbounded_channel::<Message>();
                    let writer = tokio::spawn(async move {
                        while let Some(msg) = rx.recv().await {
                            let is_close = matches!(msg, Message::Close(_));
                            if sink.send(msg).await.is_err() || is_close {
                                break;
                            }
                        }
                    });

                    let mut my_peer_id: usize = 0;
                    let mut my_nameplate: Option<u32> = None;

                    while let Some(Ok(Message::Binary(raw))) = stream.next().await {
                        let Ok(client_msg) = ClientMessage::decode(&raw) else {
                            continue;
                        };
                        match client_msg {
                            ClientMessage::Allocate => {
                                let mut guard = state.lock().await;
                                let np = guard.next_nameplate;
                                guard.next_nameplate = guard.next_nameplate.saturating_add(1);
                                let mut mailbox_id = [0u8; 16];
                                mailbox_id[0..4].copy_from_slice(&np.to_be_bytes());
                                let mut token = [0xA5u8; 16];
                                token[0..4].copy_from_slice(&np.to_be_bytes());
                                guard.mailboxes.insert(
                                    np,
                                    MockMailbox {
                                        id: mailbox_id,
                                        messages: Vec::new(),
                                        peers: Vec::new(),
                                    },
                                );
                                let reply = ServerMessage::Allocated {
                                    nameplate: np,
                                    token,
                                };
                                let _ = tx.send(Message::Binary(reply.encode().into()));
                            }
                            ClientMessage::Claim { nameplate, .. } => {
                                let mut guard = state.lock().await;
                                if let Some(mb) = guard.mailboxes.get_mut(&nameplate) {
                                    let reply = ServerMessage::Claimed { mailbox: mb.id };
                                    let _ = tx.send(Message::Binary(reply.encode().into()));
                                    my_peer_id = mb.peers.len();
                                    for (from, phase, body) in &mb.messages {
                                        if *from != my_peer_id {
                                            let fwd = ServerMessage::Message {
                                                phase: phase.clone(),
                                                body: body.clone(),
                                            };
                                            let _ = tx.send(Message::Binary(fwd.encode().into()));
                                        }
                                    }
                                    mb.peers.push((my_peer_id, tx.clone()));
                                    my_nameplate = Some(nameplate);
                                } else {
                                    let reply = ServerMessage::Error {
                                        reason: "unknown nameplate".to_owned(),
                                    };
                                    let _ = tx.send(Message::Binary(reply.encode().into()));
                                }
                            }
                            ClientMessage::Add { phase, body } => {
                                if let Some(np) = my_nameplate {
                                    let mut guard = state.lock().await;
                                    if let Some(mb) = guard.mailboxes.get_mut(&np) {
                                        mb.messages.push((my_peer_id, phase.clone(), body.clone()));
                                        let fwd = ServerMessage::Message { phase, body }.encode();
                                        for (peer_id, peer_tx) in &mb.peers {
                                            if *peer_id != my_peer_id {
                                                let _ = peer_tx
                                                    .send(Message::Binary(fwd.clone().into()));
                                            }
                                        }
                                    }
                                }
                            }
                            ClientMessage::Close { .. } => {
                                let _ = tx.send(Message::Close(None));
                                break;
                            }
                        }
                    }
                    drop(tx);
                    let _ = writer.await;
                });
            }
        });
        (addr, handle)
    }

    fn poll_events_until<F>(handle: u64, timeout: Duration, mut pred: F) -> Vec<Value>
    where
        F: FnMut(&Value) -> bool,
    {
        let deadline = Instant::now().checked_add(timeout).unwrap();
        let mut all = Vec::new();
        while Instant::now() < deadline {
            let chunk = take_string(totaldrop_mac_session_poll_events_ndjson(handle));
            for line in chunk.lines().filter(|l| !l.trim().is_empty()) {
                let ev: Value = serde_json::from_str(line).unwrap();
                let done = pred(&ev);
                all.push(ev);
                if done {
                    return all;
                }
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        panic!("timed out polling handle {handle}; events seen so far: {all:#?}");
    }

    #[test]
    fn loopback_e2e_file_transfer_and_text_transfer_via_c_abi() {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let (rv_addr, rv_task) = rt.block_on(spawn_loopback_rendezvous());
        let cfg = json!({
            "server": format!("ws://{rv_addr}"),
            "relay": "",
            "stun": "",
            "privacy_mode": false,
            "stronger_code": false
        })
        .to_string();

        // 1. Real file send -> receive over loopback QUIC + Noise XXpsk3 + ML-KEM-768 + BLAKE3.
        let temp_root =
            std::env::temp_dir().join(format!("totaldrop-macos-ffi-e2e-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&temp_root);
        let src_dir = temp_root.join("src");
        // Trailing space verifies `totaldrop_mac_session_accept_offer` preserves exact paths without trimming.
        let dst_dir = temp_root.join("dst ");
        std::fs::create_dir_all(&src_dir).unwrap();
        std::fs::create_dir_all(&dst_dir).unwrap();
        let src_file = src_dir.join("mac-e2e-sample.bin");
        let payload: Vec<u8> = (0..65_536u32).map(|i| (i % 251) as u8).collect();
        std::fs::write(&src_file, &payload).unwrap();

        let paths_json = serde_json::to_string(&vec![src_file.to_string_lossy()]).unwrap();
        let send_handle = unsafe {
            totaldrop_mac_session_start_send_files(
                cstr(&paths_json).as_ptr(),
                cstr(&cfg).as_ptr(),
                cstr("en-US").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        };
        assert_ne!(send_handle, 0);

        let send_ready = poll_events_until(send_handle, Duration::from_secs(10), |ev| {
            ev["event"] == "code_ready"
        });
        let code = send_ready
            .iter()
            .find(|ev| ev["event"] == "code_ready")
            .unwrap()["display_code"]
            .as_str()
            .unwrap()
            .to_owned();

        let recv_handle = unsafe {
            totaldrop_mac_session_start_receive(
                cstr(&code).as_ptr(),
                cstr(&cfg).as_ptr(),
                cstr("tr-TR").as_ptr(),
                cstr("tr_TR").as_ptr(),
            )
        };
        assert_ne!(recv_handle, 0);

        let offer_events = poll_events_until(recv_handle, Duration::from_secs(15), |ev| {
            ev["event"] == "offer_ready" || ev["event"] == "failed"
        });
        let offer = offer_events
            .iter()
            .find(|ev| ev["event"] == "offer_ready")
            .unwrap_or_else(|| panic!("expected offer_ready, got {offer_events:#?}"));
        assert_eq!(offer["files"], 1);
        assert_eq!(offer["total_bytes"], 65_536);
        assert_eq!(offer["is_text"], false);
        assert_eq!(offer["verification_words"].as_array().unwrap().len(), 4);

        let accept_rc = unsafe {
            totaldrop_mac_session_accept_offer(
                recv_handle,
                cstr(&dst_dir.to_string_lossy()).as_ptr(),
            )
        };
        assert_eq!(accept_rc, FFI_OK);

        let recv_done = poll_events_until(recv_handle, Duration::from_secs(15), |ev| {
            ev["event"] == "done" || ev["event"] == "failed"
        });
        let recv_final = recv_done.last().unwrap();
        assert_eq!(recv_final["event"], "done", "recv failed: {recv_done:#?}");
        assert_eq!(recv_final["files_ok"], 1);
        assert_eq!(recv_final["bytes"], 65_536);

        let send_done = poll_events_until(send_handle, Duration::from_secs(15), |ev| {
            ev["event"] == "done" || ev["event"] == "failed"
        });
        let send_final = send_done.last().unwrap();
        assert_eq!(send_final["event"], "done", "send failed: {send_done:#?}");
        assert_eq!(send_final["files_ok"], 1);

        let received_file = dst_dir.join("mac-e2e-sample.bin");
        let arrived = std::fs::read(&received_file).unwrap();
        assert_eq!(arrived, payload);
        #[cfg(target_os = "macos")]
        {
            let q = crate::read_quarantine_xattr(&received_file)
                .unwrap()
                .expect("received macOS file must carry com.apple.quarantine xattr");
            assert!(q.starts_with("0081;"), "unexpected quarantine flags: {q}");
            assert!(
                q.contains(";TotalDrop;"),
                "unexpected quarantine agent: {q}"
            );
        }
        assert_eq!(totaldrop_mac_session_destroy(send_handle), FFI_OK);
        assert_eq!(totaldrop_mac_session_destroy(recv_handle), FFI_OK);

        // 2. Real inline text send -> receive preserving embedded NUL and revealing Bidi controls.
        let secret_note = "macOS note \0\u{202E}rtl-check";
        let secret_bytes = secret_note.as_bytes();
        let text_send = unsafe {
            totaldrop_mac_session_start_send_text(
                secret_bytes.as_ptr().cast::<c_char>(),
                u64::try_from(secret_bytes.len()).unwrap(),
                cstr(&cfg).as_ptr(),
                cstr("en-US").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        };
        assert_ne!(text_send, 0);
        let text_ready = poll_events_until(text_send, Duration::from_secs(10), |ev| {
            ev["event"] == "code_ready"
        });
        let text_code = text_ready
            .iter()
            .find(|ev| ev["event"] == "code_ready")
            .unwrap()["display_code"]
            .as_str()
            .unwrap()
            .to_owned();

        let text_recv = unsafe {
            totaldrop_mac_session_start_receive(
                cstr(&text_code).as_ptr(),
                cstr(&cfg).as_ptr(),
                cstr("en-US").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        };
        let text_offer = poll_events_until(text_recv, Duration::from_secs(15), |ev| {
            ev["event"] == "offer_ready" || ev["event"] == "failed"
        });
        assert_eq!(text_offer.last().unwrap()["is_text"], true);
        assert_eq!(
            unsafe { totaldrop_mac_session_accept_offer(text_recv, ptr::null()) },
            FFI_OK
        );

        let text_done = poll_events_until(text_recv, Duration::from_secs(15), |ev| {
            ev["event"] == "done" || ev["event"] == "failed"
        });
        let final_text = text_done.last().unwrap();
        assert_eq!(
            final_text["event"], "done",
            "text recv failed: {text_done:#?}"
        );
        assert_eq!(final_text["is_text"], true);
        assert_eq!(final_text["received_text"], secret_note);
        assert_eq!(
            final_text["sanitized_text"],
            "macOS note <U+0000><U+202E>rtl-check"
        );
        assert_eq!(final_text["text_had_hidden_controls"], true);
        assert!(
            final_text["summary_text"]
                .as_str()
                .is_some_and(|s| !s.is_empty())
        );

        let _ = poll_events_until(text_send, Duration::from_secs(15), |ev| {
            ev["event"] == "done" || ev["event"] == "failed"
        });
        assert_eq!(totaldrop_mac_session_destroy(text_send), FFI_OK);
        assert_eq!(totaldrop_mac_session_destroy(text_recv), FFI_OK);

        // 3. Sender stopping while receiver reviews an offer must dismiss the pending offer.
        let abort_bytes = b"cancel-me";
        let abort_send = unsafe {
            totaldrop_mac_session_start_send_text(
                abort_bytes.as_ptr().cast::<c_char>(),
                u64::try_from(abort_bytes.len()).unwrap(),
                cstr(&cfg).as_ptr(),
                cstr("en-US").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        };
        assert_ne!(abort_send, 0);
        let abort_ready = poll_events_until(abort_send, Duration::from_secs(10), |ev| {
            ev["event"] == "code_ready"
        });
        let abort_code = abort_ready
            .iter()
            .find(|ev| ev["event"] == "code_ready")
            .unwrap()["display_code"]
            .as_str()
            .unwrap()
            .to_owned();

        let abort_recv = unsafe {
            totaldrop_mac_session_start_receive(
                cstr(&abort_code).as_ptr(),
                cstr(&cfg).as_ptr(),
                cstr("en-US").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        };
        let abort_offer = poll_events_until(abort_recv, Duration::from_secs(15), |ev| {
            ev["event"] == "offer_ready" || ev["event"] == "failed"
        });
        assert_eq!(abort_offer.last().unwrap()["event"], "offer_ready");

        assert_eq!(totaldrop_mac_session_stop(abort_send), FFI_OK);
        let recv_after_stop = poll_events_until(abort_recv, Duration::from_secs(10), |ev| {
            ev["event"] == "failed"
        });
        assert_eq!(recv_after_stop.last().unwrap()["event"], "failed");
        assert_eq!(
            unsafe { totaldrop_mac_session_accept_offer(abort_recv, ptr::null()) },
            FFI_ERR_INVALID_STATE
        );
        assert_eq!(totaldrop_mac_session_destroy(abort_send), FFI_OK);
        assert_eq!(totaldrop_mac_session_destroy(abort_recv), FFI_OK);

        rv_task.abort();
        let _ = std::fs::remove_dir_all(&temp_root);
    }

    #[test]
    fn supported_locales_and_version_label_contract() {
        let supported = take_json(totaldrop_mac_supported_locales_json());
        assert_eq!(supported["ok"], true);
        let locales = supported["locales"].as_array().unwrap();
        assert_eq!(locales.len(), 35);
        let ar = locales.iter().find(|l| l["tag"] == "ar").unwrap();
        assert_eq!(ar["is_rtl"], true);
        assert_eq!(ar["autonym"], "العربية");

        let bundle = take_json(unsafe {
            totaldrop_mac_ui_bundle_json(cstr("[\"tr-TR\"]").as_ptr(), cstr("tr_TR").as_ptr())
        });
        assert_eq!(bundle["locale"], "tr");
        assert!(
            bundle["versionLabel"]
                .as_str()
                .is_some_and(|v| v.contains(APP_VERSION))
        );
    }

    #[test]
    fn config_destination_and_send_text_validators_and_session_guards() {
        let valid_cfg = take_json(unsafe {
            totaldrop_mac_validate_config_json(
                ptr::null(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(valid_cfg["ok"], true);

        let bad_cfg_str = json!({
            "server": "http://insecure.example.com",
            "relay": "wss://relay.totaldrop.app/v0/relay",
            "stun": "stun.cloudflare.com:3478",
            "privacy_mode": false,
            "stronger_code": false
        })
        .to_string();
        let bad_cfg = take_json(unsafe {
            totaldrop_mac_validate_config_json(
                cstr(&bad_cfg_str).as_ptr(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(bad_cfg["ok"], false);
        assert_eq!(bad_cfg["field"], "server");

        // Session starters must refuse invalid configs cleanly with handle 0.
        let hello = "hello";
        assert_eq!(
            unsafe {
                totaldrop_mac_session_start_send_text(
                    hello.as_ptr().cast(),
                    u64::try_from(hello.len()).unwrap(),
                    cstr(&bad_cfg_str).as_ptr(),
                    cstr("[\"en-US\"]").as_ptr(),
                    cstr("en_US").as_ptr(),
                )
            },
            0
        );
        assert_eq!(
            unsafe {
                totaldrop_mac_session_start_receive(
                    cstr("7-harbor-rocket").as_ptr(),
                    cstr(&bad_cfg_str).as_ptr(),
                    cstr("[\"en-US\"]").as_ptr(),
                    cstr("en_US").as_ptr(),
                )
            },
            0
        );

        let dest_bad = take_json(unsafe {
            totaldrop_mac_validate_destination_json(
                cstr("/tmp/../etc").as_ptr(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(dest_bad["ok"], false);

        let dest_ok = take_json(unsafe {
            totaldrop_mac_validate_destination_json(
                cstr(&std::env::temp_dir().to_string_lossy()).as_ptr(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(dest_ok["ok"], true);

        let bidi_sample = "hello\u{202E}world";
        let text_bidi = take_json(unsafe {
            totaldrop_mac_inspect_send_text_json(
                bidi_sample.as_ptr().cast::<c_char>(),
                u64::try_from(bidi_sample.len()).unwrap(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(text_bidi["ok"], true);
        assert_eq!(text_bidi["has_hidden_controls"], true);
        assert!(text_bidi["hidden_controls_message"].is_string());

        let nul_sample = "A\0\u{202E}B";
        let text_nul = take_json(unsafe {
            totaldrop_mac_inspect_send_text_json(
                nul_sample.as_ptr().cast::<c_char>(),
                u64::try_from(nul_sample.len()).unwrap(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(text_nul["ok"], true);
        assert_eq!(text_nul["byte_len"], 6);
        assert_eq!(text_nul["has_hidden_controls"], true);

        let too_big = "a".repeat(usize::try_from(totaldrop_core::MAX_TEXT).unwrap() + 1);
        let text_big = take_json(unsafe {
            totaldrop_mac_inspect_send_text_json(
                too_big.as_ptr().cast::<c_char>(),
                u64::try_from(too_big.len()).unwrap(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(text_big["ok"], false);
        assert_eq!(text_big["too_long"], true);
        assert!(text_big["too_long_message"].is_string());
        assert_eq!(
            unsafe {
                totaldrop_mac_session_start_send_text(
                    too_big.as_ptr().cast(),
                    u64::try_from(too_big.len()).unwrap(),
                    ptr::null(),
                    cstr("[\"en-US\"]").as_ptr(),
                    cstr("en_US").as_ptr(),
                )
            },
            0
        );
    }

    #[test]
    fn m3_handoff_notification_and_lifecycle_ffi_contract() {
        let items_json = json!([
            "file:///Users/ada/A/Cafe%CC%81.pdf",
            "file:///Users/ada/B/caf%C3%A9.pdf"
        ])
        .to_string();
        let encoded = take_json(unsafe {
            totaldrop_mac_encode_handoff_json(
                cstr("files").as_ptr(),
                cstr(&items_json).as_ptr(),
                ptr::null(),
                0,
                ptr::null(),
                1_760_000_000,
            )
        });
        assert_eq!(encoded["ok"], true);
        let env_str = encoded["envelope_json"].as_str().unwrap();

        let nul_text = b"A\0B";
        let nul_encoded = take_json(unsafe {
            totaldrop_mac_encode_handoff_json(
                cstr("text").as_ptr(),
                ptr::null(),
                nul_text.as_ptr().cast::<c_char>(),
                nul_text.len() as u64,
                ptr::null(),
                1_760_000_000,
            )
        });
        assert_eq!(nul_encoded["ok"], true);
        let nul_env = nul_encoded["envelope_json"].as_str().unwrap();
        let nul_ingested = take_json(unsafe {
            totaldrop_mac_ingest_handoff_json(
                cstr(nul_env).as_ptr(),
                cstr("idle").as_ptr(),
                1_760_000_010,
                false,
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(nul_ingested["ok"], true);
        assert_eq!(nul_ingested["outcome"], "open_send_text");
        assert_eq!(nul_ingested["text"], "A\0B");

        let ingested = take_json(unsafe {
            totaldrop_mac_ingest_handoff_json(
                cstr(env_str).as_ptr(),
                cstr("idle").as_ptr(),
                1_760_000_010,
                false,
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(ingested["ok"], true);
        assert_eq!(ingested["outcome"], "open_send_files");
        assert_eq!(ingested["batch"]["accepted"].as_array().unwrap().len(), 1);

        let expired = take_json(unsafe {
            totaldrop_mac_ingest_handoff_json(
                cstr(env_str).as_ptr(),
                cstr("idle").as_ptr(),
                1_760_000_500,
                false,
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(expired["ok"], false);
        assert_eq!(expired["outcome"], "expired");

        let fg_notice = take_json(unsafe {
            totaldrop_mac_plan_notification_json(
                cstr("done").as_ptr(),
                false,
                false,
                0,
                ptr::null(),
                cstr("Saved to TotalDrop").as_ptr(),
                true,
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(fg_notice["should_deliver"], false);

        let partial_notice = take_json(unsafe {
            totaldrop_mac_plan_notification_json(
                cstr("done").as_ptr(),
                false,
                false,
                1,
                ptr::null(),
                cstr("1 saved, 1 failed").as_ptr(),
                false,
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(partial_notice["should_deliver"], true);
        assert_eq!(partial_notice["title"], "Something went wrong.");
        assert_eq!(partial_notice["body"], "1 saved, 1 failed");

        let bg_notice = take_json(unsafe {
            totaldrop_mac_plan_notification_json(
                cstr("offer_ready").as_ptr(),
                false,
                false,
                0,
                ptr::null(),
                cstr("file\u{202E}fdp.app · 4 kB").as_ptr(),
                false,
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(bg_notice["should_deliver"], true);
        assert!(bg_notice["body"].as_str().unwrap().contains("<U+202E>"));

        let active_policy = take_json(unsafe {
            totaldrop_mac_lifecycle_policy_json(
                cstr("transferring").as_ptr(),
                cstr("[\"tr-TR\"]").as_ptr(),
                cstr("tr_TR").as_ptr(),
            )
        });
        assert_eq!(active_policy["hold_wake_lock"], true);
        assert_eq!(active_policy["confirm_on_quit"], true);
        assert!(active_policy["quit_title"].is_string());

        let idle_policy = take_json(unsafe {
            totaldrop_mac_lifecycle_policy_json(
                cstr("idle").as_ptr(),
                cstr("[\"en-US\"]").as_ptr(),
                cstr("en_US").as_ptr(),
            )
        });
        assert_eq!(idle_policy["hold_wake_lock"], false);
        assert_eq!(idle_policy["confirm_on_quit"], false);
    }
}
