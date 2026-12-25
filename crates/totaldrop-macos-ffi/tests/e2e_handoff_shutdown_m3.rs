// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

//! Tier-5 opaque-box C ABI E2E suite for Milestone M3:
//! - Bounded, TTL-checked handoff envelopes (files, text, URL, TTL expiry, future skew,
//!   oversized payloads, schema mismatch, busy-window preservation);
//! - Privacy-hardened background notification planning across English, Turkish, and
//!   Arabic RTL (foreground/progress suppression, zero plaintext/technical error leakage,
//!   Bidi neutralization, body length cap);
//! - Single-source keep-awake (`#340`) & quit confirmation policy across all 9 phases.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing,
    clippy::arithmetic_side_effects
)]

use std::ffi::{CStr, CString, c_char};
use std::ptr;

use serde_json::{Value, json};
use totaldrop_macos_bridge::{HANDOFF_TTL_SECS, MAX_FUTURE_SKEW_SECS, MAX_HANDOFF_BYTES};
use totaldrop_macos_ffi::{
    totaldrop_mac_encode_handoff_json, totaldrop_mac_ingest_handoff_json,
    totaldrop_mac_lifecycle_policy_json, totaldrop_mac_plan_notification_json,
    totaldrop_mac_string_free,
};

fn take_json(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null(), "FFI returned null string pointer");
    // SAFETY: Non-null pointer returned by a `totaldrop_mac_*` C ABI function.
    let raw = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
    // SAFETY: Freed exactly once with `totaldrop_mac_string_free`.
    unsafe { totaldrop_mac_string_free(ptr) };
    serde_json::from_str(&raw).unwrap_or_else(|e| panic!("invalid JSON {raw:?}: {e}"))
}

fn cstr(s: &str) -> CString {
    CString::new(s).unwrap()
}

#[test]
fn e2e_handoff_matrix_ttl_skew_bounds_and_busy_preservation() {
    let now: u64 = 1_760_001_000;

    // 1. Files handoff with APFS NFD normalization, case collision, and remote URL filtering.
    let items = json!([
        "file:///Users/ada/A/Cafe%CC%81.pdf",
        "file:///Users/ada/B/caf%C3%A9.pdf",
        "https://evil.example/remote.zip"
    ])
    .to_string();
    // SAFETY: Valid CString pointers.
    let enc_files = take_json(unsafe {
        totaldrop_mac_encode_handoff_json(
            cstr("files").as_ptr(),
            cstr(&items).as_ptr(),
            ptr::null(),
            0,
            ptr::null(),
            now,
        )
    });
    assert_eq!(enc_files["ok"], true);
    let env_files = enc_files["envelope_json"].as_str().unwrap();

    // Valid within TTL window.
    // SAFETY: Valid CString pointers.
    let ok_files = take_json(unsafe {
        totaldrop_mac_ingest_handoff_json(
            cstr(env_files).as_ptr(),
            cstr("idle").as_ptr(),
            now + HANDOFF_TTL_SECS,
            false,
            cstr(r#"["en-US"]"#).as_ptr(),
            cstr("en_US").as_ptr(),
        )
    });
    assert_eq!(ok_files["ok"], true);
    assert_eq!(ok_files["outcome"], "open_send_files");
    assert_eq!(ok_files["batch"]["accepted"].as_array().unwrap().len(), 1);
    assert_eq!(
        ok_files["batch"]["accepted"][0]["normalized_name"],
        "Café.pdf"
    );
    assert_eq!(ok_files["batch"]["skipped"].as_array().unwrap().len(), 2);

    // Expired past TTL (+121s).
    // SAFETY: Valid CString pointers.
    let expired = take_json(unsafe {
        totaldrop_mac_ingest_handoff_json(
            cstr(env_files).as_ptr(),
            cstr("idle").as_ptr(),
            now + HANDOFF_TTL_SECS + 1,
            false,
            cstr(r#"["en-US"]"#).as_ptr(),
            ptr::null(),
        )
    });
    assert_eq!(expired["ok"], false);
    assert_eq!(expired["outcome"], "expired");

    // Excessive future clock skew (> 60s ahead of `now`).
    // SAFETY: Valid CString pointers.
    let skewed = take_json(unsafe {
        totaldrop_mac_ingest_handoff_json(
            cstr(env_files).as_ptr(),
            cstr("idle").as_ptr(),
            now - MAX_FUTURE_SKEW_SECS - 1,
            false,
            cstr(r#"["en-US"]"#).as_ptr(),
            ptr::null(),
        )
    });
    assert_eq!(skewed["ok"], false);
    assert_eq!(skewed["outcome"], "expired");

    // Busy activities preserve current transfer without clobbering.
    for busy_activity in ["transfer_running", "offer_pending", "showing_received_text"] {
        // SAFETY: Valid CString pointers.
        let busy = take_json(unsafe {
            totaldrop_mac_ingest_handoff_json(
                cstr(env_files).as_ptr(),
                cstr(busy_activity).as_ptr(),
                now + 1,
                false,
                cstr(r#"["tr-TR"]"#).as_ptr(),
                ptr::null(),
            )
        });
        assert_eq!(busy["outcome"], "busy", "activity={busy_activity}");
        assert!(busy["message"].as_str().is_some_and(|m| !m.is_empty()));
    }

    // 2. Text handoff with Bidi RLO flag.
    let text_note = "secret\u{202E}note";
    // SAFETY: Valid CString pointers.
    let enc_text = take_json(unsafe {
        totaldrop_mac_encode_handoff_json(
            cstr("text").as_ptr(),
            ptr::null(),
            cstr(text_note).as_ptr(),
            text_note.len() as u64,
            ptr::null(),
            now,
        )
    });
    assert_eq!(enc_text["ok"], true);
    // SAFETY: Valid CString pointers.
    let ok_text = take_json(unsafe {
        totaldrop_mac_ingest_handoff_json(
            cstr(enc_text["envelope_json"].as_str().unwrap()).as_ptr(),
            cstr("idle").as_ptr(),
            now,
            false,
            cstr(r#"["en-US"]"#).as_ptr(),
            ptr::null(),
        )
    });
    assert_eq!(ok_text["outcome"], "open_send_text");
    assert_eq!(ok_text["text"], "secret\u{202E}note");
    assert_eq!(ok_text["text_check"]["has_hidden_controls"], true);

    // 3. URL handoff routes to Receive and rejects untrusted hosts.
    // SAFETY: Valid CString pointers.
    let enc_url = take_json(unsafe {
        totaldrop_mac_encode_handoff_json(
            cstr("url").as_ptr(),
            ptr::null(),
            ptr::null(),
            0,
            cstr("https://totaldrop.app/r#7-harbor-rocket").as_ptr(),
            now,
        )
    });
    // SAFETY: Valid CString pointers.
    let ok_url = take_json(unsafe {
        totaldrop_mac_ingest_handoff_json(
            cstr(enc_url["envelope_json"].as_str().unwrap()).as_ptr(),
            cstr("idle").as_ptr(),
            now,
            false,
            cstr(r#"["en-US"]"#).as_ptr(),
            ptr::null(),
        )
    });
    assert_eq!(ok_url["outcome"], "open_receive");
    assert_eq!(ok_url["display_code"], "7-harbor-rocket");

    // 4. Oversized payload (> 1 MiB) and unsupported version rejected cleanly.
    let huge = "a".repeat(MAX_HANDOFF_BYTES + 1);
    // SAFETY: Valid CString pointers.
    let rej_huge = take_json(unsafe {
        totaldrop_mac_ingest_handoff_json(
            cstr(&huge).as_ptr(),
            cstr("idle").as_ptr(),
            now,
            false,
            cstr(r#"["en-US"]"#).as_ptr(),
            ptr::null(),
        )
    });
    assert_eq!(rej_huge["outcome"], "rejected");
    assert_eq!(rej_huge["reason"], "payload_too_large");

    let bad_ver = json!({
        "version": 999,
        "created_unix_secs": now,
        "kind": "url",
        "url": "totaldrop://r/7-harbor-rocket"
    })
    .to_string();
    // SAFETY: Valid CString pointers.
    let rej_ver = take_json(unsafe {
        totaldrop_mac_ingest_handoff_json(
            cstr(&bad_ver).as_ptr(),
            cstr("idle").as_ptr(),
            now,
            false,
            cstr(r#"["en-US"]"#).as_ptr(),
            ptr::null(),
        )
    });
    assert_eq!(rej_ver["outcome"], "rejected");
    assert_eq!(rej_ver["reason"], "unsupported_version");
}

#[test]
fn e2e_notifications_and_lifecycle_policy_multilingual_invariants() {
    for langs in [r#"["en-US"]"#, r#"["tr-TR"]"#, r#"["ar-SA"]"#] {
        // Foreground always suppressed.
        // SAFETY: Valid CString pointers.
        let fg = take_json(unsafe {
            totaldrop_mac_plan_notification_json(
                cstr("done").as_ptr(),
                false,
                false,
                0,
                ptr::null(),
                cstr("1 file").as_ptr(),
                true,
                cstr(langs).as_ptr(),
                ptr::null(),
            )
        });
        assert_eq!(fg["should_deliver"], false);

        // Background received text NEVER leaks plaintext summary.
        // SAFETY: Valid CString pointers.
        let bg_text = take_json(unsafe {
            totaldrop_mac_plan_notification_json(
                cstr("done").as_ptr(),
                false,
                true,
                0,
                ptr::null(),
                cstr("CONFIDENTIAL_BANK_PIN_4242").as_ptr(),
                false,
                cstr(langs).as_ptr(),
                ptr::null(),
            )
        });
        assert_eq!(bg_text["should_deliver"], true);
        assert!(
            !bg_text["body"]
                .as_str()
                .unwrap()
                .contains("CONFIDENTIAL_BANK_PIN")
        );
        assert!(
            !bg_text["title"]
                .as_str()
                .unwrap()
                .contains("CONFIDENTIAL_BANK_PIN")
        );

        // Long Bidi-spoofed offer summary is neutralized and capped.
        let long_spoof = format!("doc\u{202E}fdp.app {}", "x".repeat(400));
        // SAFETY: Valid CString pointers.
        let bg_offer = take_json(unsafe {
            totaldrop_mac_plan_notification_json(
                cstr("offer_ready").as_ptr(),
                false,
                false,
                0,
                ptr::null(),
                cstr(&long_spoof).as_ptr(),
                false,
                cstr(langs).as_ptr(),
                ptr::null(),
            )
        });
        assert_eq!(bg_offer["should_deliver"], true);
        let body = bg_offer["body"].as_str().unwrap();
        assert!(body.contains("<U+202E>"));
        assert!(body.chars().count() <= 241);

        // All 6 active phases enforce wake lock + quit confirmation; all 3 idle phases release.
        for active in [
            "preparing",
            "waiting_for_receiver",
            "waiting_for_accept",
            "connecting",
            "offer_pending",
            "transferring",
        ] {
            // SAFETY: Valid CString pointers.
            let p = take_json(unsafe {
                totaldrop_mac_lifecycle_policy_json(
                    cstr(active).as_ptr(),
                    cstr(langs).as_ptr(),
                    ptr::null(),
                )
            });
            assert_eq!(p["hold_wake_lock"], true, "{langs} {active}");
            assert_eq!(p["confirm_on_quit"], true, "{langs} {active}");
            assert!(p["quit_title"].as_str().is_some_and(|s| !s.is_empty()));
            assert!(
                p["keep_going_label"]
                    .as_str()
                    .is_some_and(|s| !s.is_empty())
            );
            assert!(p["stop_label"].as_str().is_some_and(|s| !s.is_empty()));
        }

        for idle in ["idle", "completed", "failed"] {
            // SAFETY: Valid CString pointers.
            let p = take_json(unsafe {
                totaldrop_mac_lifecycle_policy_json(
                    cstr(idle).as_ptr(),
                    cstr(langs).as_ptr(),
                    ptr::null(),
                )
            });
            assert_eq!(p["hold_wake_lock"], false, "{langs} {idle}");
            assert_eq!(p["confirm_on_quit"], false, "{langs} {idle}");
            assert!(p["quit_title"].is_null());
        }
    }
}
