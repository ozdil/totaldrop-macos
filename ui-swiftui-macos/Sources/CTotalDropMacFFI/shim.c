/* SPDX-FileCopyrightText: 2026 The TotalDrop Contributors */
/* SPDX-License-Identifier: GPL-3.0-or-later */

#if defined(TOTALDROP_CODEQL_LINK_STUBS) && TOTALDROP_CODEQL_LINK_STUBS == 1
/*
 * Fail-closed link-only stubs compiled strictly during GitHub CodeQL Swift
 * Default Setup (`autobuild`), where `swift build` runs without a pre-built
 * Rust `libtotaldrop_macos_ffi.a`. Packaging scripts (`target-{arm64,x86_64}/build.sh`)
 * refuse to run when any stub-enabling env var is set, `Package.swift` disables
 * stubs whenever a Rust archive exists or `TOTALDROP_FORBID_CODEQL_LINK_STUBS=1`
 * is set, and packaging links `libtotaldrop_macos_ffi.a` via `-force_load` so
 * stubs can never silently shadow real Rust FFI symbols in a shipped binary.
 */
#include <stdlib.h>
#include "totaldrop_macos_ffi.h"

void totaldrop_mac_string_free(char *ptr) {
    (void)ptr;
    abort();
}

char *totaldrop_mac_version_json(void) {
    abort();
}

char *totaldrop_mac_ui_bundle_json(
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_supported_locales_json(void) {
    abort();
}

char *totaldrop_mac_handle_url_json(
    const char *raw_url,
    const char *activity,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)raw_url;
    (void)activity;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_extract_clipboard_code_json(const char *raw_text) {
    (void)raw_text;
    abort();
}

char *totaldrop_mac_validate_finder_urls_json(
    const char *urls_json,
    const char *activity,
    bool verify_on_disk,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)urls_json;
    (void)activity;
    (void)verify_on_disk;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_sanitize_filename_json(const char *raw_name) {
    (void)raw_name;
    abort();
}

char *totaldrop_mac_sanitize_text_json(const char *raw_text) {
    (void)raw_text;
    abort();
}

char *totaldrop_mac_format_progress_json(
    uint64_t done_bytes,
    uint64_t total_bytes,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)done_bytes;
    (void)total_bytes;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_format_selection_json(
    uint64_t item_count,
    uint64_t total_bytes,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)item_count;
    (void)total_bytes;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_validate_config_json(
    const char *config_json,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)config_json;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_validate_destination_json(
    const char *dest_path,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)dest_path;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_inspect_send_text_json(
    const char *raw_text,
    uint64_t text_len,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)raw_text;
    (void)text_len;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_encode_handoff_json(
    const char *kind,
    const char *items_json,
    const char *text,
    uint64_t text_len,
    const char *url,
    uint64_t now_unix_secs
) {
    (void)kind;
    (void)items_json;
    (void)text;
    (void)text_len;
    (void)url;
    (void)now_unix_secs;
    abort();
}

char *totaldrop_mac_ingest_handoff_json(
    const char *envelope_json,
    const char *activity,
    uint64_t now_unix_secs,
    bool verify_on_disk,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)envelope_json;
    (void)activity;
    (void)now_unix_secs;
    (void)verify_on_disk;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_plan_notification_json(
    const char *event_kind,
    bool is_sender,
    bool is_text,
    uint64_t files_failed,
    const char *headline,
    const char *summary,
    bool app_is_active,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)event_kind;
    (void)is_sender;
    (void)is_text;
    (void)files_failed;
    (void)headline;
    (void)summary;
    (void)app_is_active;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

char *totaldrop_mac_lifecycle_policy_json(
    const char *phase,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)phase;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

uint64_t totaldrop_mac_session_start_send_files(
    const char *paths_json,
    const char *config_json,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)paths_json;
    (void)config_json;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

uint64_t totaldrop_mac_session_start_send_text(
    const char *text_utf8,
    uint64_t text_len,
    const char *config_json,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)text_utf8;
    (void)text_len;
    (void)config_json;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

uint64_t totaldrop_mac_session_start_receive(
    const char *code_or_link,
    const char *config_json,
    const char *preferred_langs_json,
    const char *numeric_locale
) {
    (void)code_or_link;
    (void)config_json;
    (void)preferred_langs_json;
    (void)numeric_locale;
    abort();
}

int32_t totaldrop_mac_session_accept_offer(
    uint64_t handle,
    const char *dest_dir
) {
    (void)handle;
    (void)dest_dir;
    abort();
}

int32_t totaldrop_mac_session_decline_offer(uint64_t handle) {
    (void)handle;
    abort();
}

int32_t totaldrop_mac_session_stop(uint64_t handle) {
    (void)handle;
    abort();
}

char *totaldrop_mac_session_poll_events_ndjson(uint64_t handle) {
    (void)handle;
    abort();
}

int32_t totaldrop_mac_session_destroy(uint64_t handle) {
    (void)handle;
    abort();
}

int32_t totaldrop_mac_session_poll_destroy(uint64_t handle, bool force_abort) {
    (void)handle;
    (void)force_abort;
    abort();
}
#else
/* Translation unit satisfying SwiftPM C target compilation for CTotalDropMacFFI. */
typedef int totaldrop_macos_ffi_shim_unused_t;
#endif
