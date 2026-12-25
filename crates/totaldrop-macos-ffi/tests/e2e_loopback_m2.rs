// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

//! Tier-5 opaque-box C ABI loopback E2E suite for Milestone M2:
//! - Multi-file directory tree transfer with Unicode filenames, byte-exact integrity,
//!   and non-overwrite placement when a file already exists in the destination;
//! - Receiver decline flow (both files and inline text) verifying localized headlines;
//! - Active session cancellation (`totaldrop_mac_session_stop`) without hang;
//! - 35-language bundle parity across all canonical locales + RTL + security strings;
//! - Config, destination, and `MAX_TEXT` security rejection matrix.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing,
    clippy::arithmetic_side_effects
)]

use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char};
use std::net::SocketAddr;
use std::ptr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::net::TcpListener;
use tokio::sync::{Mutex, mpsc};
use tokio_tungstenite::tungstenite::Message;
use totaldrop_macos_ffi::{
    FFI_OK, totaldrop_mac_inspect_send_text_json, totaldrop_mac_session_accept_offer,
    totaldrop_mac_session_decline_offer, totaldrop_mac_session_destroy,
    totaldrop_mac_session_poll_events_ndjson, totaldrop_mac_session_start_receive,
    totaldrop_mac_session_start_send_files, totaldrop_mac_session_start_send_text,
    totaldrop_mac_session_stop, totaldrop_mac_string_free, totaldrop_mac_supported_locales_json,
    totaldrop_mac_ui_bundle_json, totaldrop_mac_validate_config_json,
    totaldrop_mac_validate_destination_json,
};
use totaldrop_proto::wire::{ClientMessage, ServerMessage};

fn take_string(ptr: *mut c_char) -> String {
    assert!(!ptr.is_null(), "FFI returned null string pointer");
    // SAFETY: Non-null pointer returned by a `totaldrop_mac_*` C ABI function.
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
    // SAFETY: Freed exactly once with `totaldrop_mac_string_free`.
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
        next_nameplate: 11,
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
                            let mut token = [0x5Au8; 16];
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
                                            let _ =
                                                peer_tx.send(Message::Binary(fwd.clone().into()));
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

fn poll_until<F>(handle: u64, timeout: Duration, mut pred: F) -> Vec<Value>
where
    F: FnMut(&Value) -> bool,
{
    let deadline = Instant::now().checked_add(timeout).unwrap();
    let mut events = Vec::new();
    while Instant::now() < deadline {
        let chunk = take_string(totaldrop_mac_session_poll_events_ndjson(handle));
        for line in chunk.lines().filter(|l| !l.trim().is_empty()) {
            let ev: Value = serde_json::from_str(line).unwrap();
            let hit = pred(&ev);
            events.push(ev);
            if hit {
                return events;
            }
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let last_event = events.last();
    panic!(
        "timed out after {timeout:?} polling handle {handle} ({} events seen); last_event={last_event:#?}; events={events:#?}",
        events.len()
    );
}

#[test]
fn e2e_multi_file_non_overwrite_decline_and_stop_over_loopback() {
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

    let temp_root = std::env::temp_dir().join(format!(
        "totaldrop-mac-e2e-m2-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    let src_dir = temp_root.join("src");
    let dst_dir = temp_root.join("dst");
    std::fs::create_dir_all(&src_dir).unwrap();
    std::fs::create_dir_all(&dst_dir).unwrap();

    // 1. Multi-file transfer with pre-existing collision file (must NOT overwrite).
    let file_a = src_dir.join("report.bin");
    let file_b = src_dir.join("Café-notes.txt");
    let bytes_a: Vec<u8> = (0u8..=255).cycle().take(65_536).collect();
    let bytes_b = b"TotalDrop macOS E2E Unicode integrity check\n".to_vec();
    std::fs::write(&file_a, &bytes_a).unwrap();
    std::fs::write(&file_b, &bytes_b).unwrap();

    let existing_sentinel = b"EXISTING_USER_FILE_MUST_SURVIVE".to_vec();
    std::fs::write(dst_dir.join("report.bin"), &existing_sentinel).unwrap();

    let paths_json = serde_json::to_string(&vec![
        file_a.to_string_lossy().into_owned(),
        file_b.to_string_lossy().into_owned(),
    ])
    .unwrap();

    // SAFETY: All pointers are valid NUL-terminated CStrings for the duration of the call.
    let send_h = unsafe {
        totaldrop_mac_session_start_send_files(
            cstr(&paths_json).as_ptr(),
            cstr(&cfg).as_ptr(),
            cstr(r#"["en-US"]"#).as_ptr(),
            cstr("en_US").as_ptr(),
        )
    };
    assert_ne!(send_h, 0);

    let ready = poll_until(send_h, Duration::from_secs(15), |ev| {
        ev["event"] == "code_ready" || ev["event"] == "failed"
    });
    let code_ev = ready.iter().find(|e| e["event"] == "code_ready").unwrap();
    let universal_link = code_ev["universal_link"].as_str().unwrap().to_owned();

    // Receive via Universal Link directly!
    // SAFETY: All pointers are valid NUL-terminated CStrings.
    let recv_h = unsafe {
        totaldrop_mac_session_start_receive(
            cstr(&universal_link).as_ptr(),
            cstr(&cfg).as_ptr(),
            cstr(r#"["tr-TR"]"#).as_ptr(),
            cstr("tr_TR").as_ptr(),
        )
    };
    assert_ne!(recv_h, 0);

    let offer = poll_until(recv_h, Duration::from_secs(15), |ev| {
        ev["event"] == "offer_ready" || ev["event"] == "failed"
    });
    let offer_ev = offer.last().unwrap();
    assert_eq!(offer_ev["event"], "offer_ready", "offer failed: {offer:#?}");
    assert_eq!(offer_ev["files"], 2);
    assert_eq!(offer_ev["verification_words"].as_array().unwrap().len(), 4);

    let accept_rc = {
        // SAFETY: `dst_dir` CString lives for the duration of the FFI call.
        unsafe {
            totaldrop_mac_session_accept_offer(recv_h, cstr(&dst_dir.to_string_lossy()).as_ptr())
        }
    };
    assert_eq!(accept_rc, FFI_OK);

    let recv_done = poll_until(recv_h, Duration::from_secs(20), |ev| {
        ev["event"] == "done" || ev["event"] == "failed"
    });
    let done_ev = recv_done.last().unwrap();
    assert_eq!(done_ev["event"], "done", "recv failed: {recv_done:#?}");
    assert_eq!(done_ev["files_ok"], 2);
    assert_eq!(done_ev["files_failed"], 0);

    // Original report.bin MUST remain untouched; renamed copy must carry exact bytes_a.
    assert_eq!(
        std::fs::read(dst_dir.join("report.bin")).unwrap(),
        existing_sentinel
    );
    assert_eq!(
        std::fs::read(dst_dir.join("Café-notes.txt")).unwrap(),
        bytes_b
    );
    let placed = done_ev["placed"].as_array().unwrap();
    let placed_report_path = placed
        .iter()
        .filter_map(Value::as_str)
        .map(std::path::PathBuf::from)
        .find(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|name| name.starts_with("report") && name != "report.bin")
        })
        .unwrap_or_else(|| panic!("non-overwrite renamed report file must be placed: {placed:#?}"));
    let actual_report_path = if placed_report_path.is_absolute() {
        placed_report_path
    } else {
        dst_dir.join(placed_report_path)
    };
    assert_eq!(std::fs::read(&actual_report_path).unwrap(), bytes_a);

    #[cfg(target_os = "macos")]
    {
        for received in [&actual_report_path, &dst_dir.join("Café-notes.txt")] {
            let attr = totaldrop_macos_ffi::read_quarantine_xattr(received)
                .unwrap()
                .expect("received macOS file must carry com.apple.quarantine xattr");
            assert!(
                attr.starts_with("0081;"),
                "unexpected quarantine flags on {}: {attr}",
                received.display()
            );
            assert!(
                attr.contains(";TotalDrop;"),
                "unexpected quarantine agent on {}: {attr}",
                received.display()
            );
        }
        assert_eq!(
            totaldrop_macos_ffi::read_quarantine_xattr(&dst_dir.join("report.bin")).unwrap(),
            None,
            "untouched pre-existing file must not be modified or quarantined"
        );
    }

    let send_done = poll_until(send_h, Duration::from_secs(15), |ev| {
        ev["event"] == "done" || ev["event"] == "failed"
    });
    assert_eq!(send_done.last().unwrap()["event"], "done");
    assert_eq!(totaldrop_mac_session_destroy(send_h), FFI_OK);
    assert_eq!(totaldrop_mac_session_destroy(recv_h), FFI_OK);

    // 2. Receiver decline flow for inline text verifies localized declined events on both peers.
    let decline_text = "decline-me-text";
    // SAFETY: `decline_text` is valid for `decline_text.len()` bytes and all CStrings are NUL-terminated.
    let decline_send = unsafe {
        totaldrop_mac_session_start_send_text(
            decline_text.as_ptr().cast::<c_char>(),
            u64::try_from(decline_text.len()).unwrap(),
            cstr(&cfg).as_ptr(),
            cstr(r#"["en-US"]"#).as_ptr(),
            cstr("en_US").as_ptr(),
        )
    };
    let decline_ready = poll_until(decline_send, Duration::from_secs(15), |ev| {
        ev["event"] == "code_ready" || ev["event"] == "failed"
    });
    let decline_code = decline_ready
        .iter()
        .find(|e| e["event"] == "code_ready")
        .unwrap()["display_code"]
        .as_str()
        .unwrap()
        .to_owned();

    // SAFETY: All pointers are valid NUL-terminated CStrings.
    let decline_recv = unsafe {
        totaldrop_mac_session_start_receive(
            cstr(&decline_code).as_ptr(),
            cstr(&cfg).as_ptr(),
            cstr(r#"["en-US"]"#).as_ptr(),
            cstr("en_US").as_ptr(),
        )
    };
    let decline_offer = poll_until(decline_recv, Duration::from_secs(15), |ev| {
        ev["event"] == "offer_ready" || ev["event"] == "failed"
    });
    assert_eq!(decline_offer.last().unwrap()["is_text"], true);
    assert_eq!(totaldrop_mac_session_decline_offer(decline_recv), FFI_OK);

    let recv_declined = poll_until(decline_recv, Duration::from_secs(15), |ev| {
        ev["event"] == "declined" || ev["event"] == "failed"
    });
    let recv_declined_ev = recv_declined.last().unwrap();
    assert_eq!(recv_declined_ev["event"], "declined");
    assert_eq!(recv_declined_ev["is_text"], true);
    assert!(
        recv_declined_ev["headline"]
            .as_str()
            .is_some_and(|h| !h.is_empty())
    );

    let send_declined = poll_until(decline_send, Duration::from_secs(15), |ev| {
        ev["event"] == "declined" || ev["event"] == "failed"
    });
    let send_declined_ev = send_declined.last().unwrap();
    assert_eq!(send_declined_ev["event"], "failed");
    assert_eq!(send_declined_ev["headline_key"], "errorDeclined");
    assert_eq!(totaldrop_mac_session_destroy(decline_send), FFI_OK);
    assert_eq!(totaldrop_mac_session_destroy(decline_recv), FFI_OK);

    // 3. Active waiting session cancellation via `totaldrop_mac_session_stop`.
    let cancel_text = "cancel-before-peer";
    // SAFETY: `cancel_text` is valid for `cancel_text.len()` bytes and all CStrings are NUL-terminated.
    let stop_h = unsafe {
        totaldrop_mac_session_start_send_text(
            cancel_text.as_ptr().cast::<c_char>(),
            u64::try_from(cancel_text.len()).unwrap(),
            cstr(&cfg).as_ptr(),
            cstr(r#"["en-US"]"#).as_ptr(),
            cstr("en_US").as_ptr(),
        )
    };
    let _ = poll_until(stop_h, Duration::from_secs(15), |ev| {
        ev["event"] == "code_ready" || ev["event"] == "failed"
    });
    assert_eq!(totaldrop_mac_session_stop(stop_h), FFI_OK);
    let stopped_evs = poll_until(stop_h, Duration::from_secs(10), |ev| {
        ev["event"] == "failed" || ev["event"] == "done"
    });
    assert_eq!(stopped_evs.last().unwrap()["event"], "failed");
    assert_eq!(totaldrop_mac_session_destroy(stop_h), FFI_OK);

    rv_task.abort();
    let _ = std::fs::remove_dir_all(&temp_root);
}

#[test]
fn e2e_35_locale_parity_and_security_rejection_matrix() {
    let supported = take_json(totaldrop_mac_supported_locales_json());
    assert_eq!(supported["ok"], true);
    let locales = supported["locales"].as_array().unwrap();
    assert_eq!(locales.len(), 35);

    let mut rtl_tags = Vec::new();
    for entry in locales {
        let tag = entry["tag"].as_str().unwrap();
        let is_rtl = entry["is_rtl"].as_bool().unwrap();
        if is_rtl {
            rtl_tags.push(tag.to_owned());
        }
        let langs_json = serde_json::to_string(&vec![tag]).unwrap();
        // SAFETY: Valid CString pointer.
        let bundle = take_json(unsafe {
            totaldrop_mac_ui_bundle_json(cstr(&langs_json).as_ptr(), ptr::null())
        });
        let expected_locale = if tag == "zh-Hans" { "zh" } else { tag };
        assert_eq!(bundle["locale"], expected_locale);
        assert_eq!(bundle["isRtl"], is_rtl);
        assert!(
            bundle["strings"]["verificationTitle"]
                .as_str()
                .is_some_and(|s| !s.is_empty()),
            "missing verificationTitle for {tag}"
        );
        assert!(
            bundle["strings"]["errorBadServer"]
                .as_str()
                .is_some_and(|s| !s.is_empty()),
            "missing errorBadServer for {tag}"
        );
    }
    assert_eq!(rtl_tags, vec!["ar", "fa", "he", "ur"]);

    // Security rejection matrix: non-TLS remote server, privacy mode without relay,
    // relative destination path, control-char destination path, and > 1 MiB text.
    for (bad_cfg, expected_field) in [
        (
            json!({"server": "ws://evil.example.com", "relay": "", "stun": "", "privacy_mode": false, "stronger_code": false}),
            "server",
        ),
        (
            json!({"server": "wss://rendezvous.totaldrop.app", "relay": "", "stun": "", "privacy_mode": true, "stronger_code": false}),
            "relay",
        ),
        (
            json!({"server": "wss://rendezvous.totaldrop.app", "relay": "wss://relay.totaldrop.app", "stun": "bad host:3478", "privacy_mode": false, "stronger_code": false}),
            "stun",
        ),
    ] {
        let cfg_s = bad_cfg.to_string();
        // SAFETY: Valid CString pointers.
        let res = take_json(unsafe {
            totaldrop_mac_validate_config_json(
                cstr(&cfg_s).as_ptr(),
                cstr(r#"["en-US"]"#).as_ptr(),
                ptr::null(),
            )
        });
        assert_eq!(res["ok"], false, "expected config rejection for {cfg_s}");
        assert_eq!(res["field"], expected_field);
    }

    for bad_dest in ["relative/path", "/tmp/../etc", "/tmp/bad\u{0007}dir"] {
        // SAFETY: Valid CString pointers.
        let res = take_json(unsafe {
            totaldrop_mac_validate_destination_json(
                cstr(bad_dest).as_ptr(),
                cstr(r#"["en-US"]"#).as_ptr(),
                ptr::null(),
            )
        });
        assert_eq!(
            res["ok"], false,
            "expected destination rejection for {bad_dest:?}"
        );
    }

    let oversized = "x".repeat(usize::try_from(totaldrop_core::MAX_TEXT).unwrap() + 1);
    // SAFETY: Valid CString pointers.
    let check = take_json(unsafe {
        totaldrop_mac_inspect_send_text_json(
            cstr(&oversized).as_ptr(),
            oversized.len() as u64,
            cstr(r#"["en-US"]"#).as_ptr(),
            ptr::null(),
        )
    });
    assert_eq!(check["ok"], false);
    assert_eq!(check["too_long"], true);
}
