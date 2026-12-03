// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

//! Static 2-thread Tokio runtime, monotonic `u64` transfer session registry,
//! and NDJSON event stream engine for `totaldrop-macos-ffi`.

use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::sync::oneshot;
use totaldrop_core::{
    Error as CoreError, Event, PrePublishHook, PreparedSend, TEXT_FILE, check_destination,
};
use totaldrop_macos_bridge::{
    MacLocalizationBundle, MacOfferPreview, MacStopHandle, MacTransferConfig, build_share_payload,
    connect_macos_receive, describe_core_error, format_transfer_progress, prepare_macos_file_send,
    validate_destination_path,
};

use crate::{FFI_ERR_INVALID_ARG, FFI_ERR_INVALID_HANDLE, FFI_ERR_INVALID_STATE, FFI_OK};

/// Maximum queued events per session before progress ticks are evicted or
/// non-progress overflow ends the session with a terminal failure.
const MAX_QUEUED_EVENTS: usize = 256;

/// Bounded grace period matching `totaldrop-core`'s `STOP_NOTICE` so an aborted
/// session can flush its encrypted `Control::Cancel` notice before hard abort.
const STOP_NOTICE_GRACE: Duration = Duration::from_secs(2);

/// Acquires `mutex`, recovering the inner value if a prior panic poisoned it so
/// transfer event polling and cleanup never silently stall.
fn lock_recover<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Static 2-thread Tokio runtime driving all async network, QUIC, crypto, and
/// disk I/O off the SwiftUI `@MainActor` thread (ADR 0009).
static RUNTIME: LazyLock<tokio::runtime::Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .thread_name("totaldrop-mac")
        .build()
        .unwrap_or_else(|_| std::process::abort())
});

static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);

static SESSIONS: LazyLock<Mutex<HashMap<u64, Arc<SessionEntry>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

static DESTROYING: LazyLock<Mutex<HashMap<u64, tokio::task::AbortHandle>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// JSON-deserializable network and transfer config allowing omitted optional
/// fields to inherit [`MacTransferConfig::default`] while preserving explicit
/// empty strings (such as `"relay": ""`, `"stun": ""` in loopback tests).
#[derive(Debug, Default, Deserialize)]
pub(crate) struct FfiTransferConfig {
    server: Option<String>,
    relay: Option<String>,
    stun: Option<String>,
    #[serde(default)]
    privacy_mode: bool,
    #[serde(default)]
    stronger_code: bool,
}

impl FfiTransferConfig {
    pub(crate) fn into_mac_config(self) -> MacTransferConfig {
        let defaults = MacTransferConfig::default();
        MacTransferConfig {
            server: self.server.unwrap_or(defaults.server),
            relay: self.relay.unwrap_or(defaults.relay),
            stun: self.stun.unwrap_or(defaults.stun),
            privacy_mode: self.privacy_mode,
            stronger_code: self.stronger_code,
        }
    }
}

#[derive(Debug)]
enum OfferDecision {
    Accept { dest_dir: Option<PathBuf> },
    Decline,
}

#[derive(Debug)]
enum OfferWaitOutcome {
    Decision(Option<OfferDecision>),
    PeerClosed(CoreError),
}

/// NDJSON event emitted by `totaldrop_mac_session_poll_events_ndjson`.
#[derive(Debug, Clone, Serialize)]
#[serde(tag = "event", rename_all = "snake_case")]
pub(crate) enum MacSessionEvent {
    CodeReady {
        display_code: String,
        canonical_code: String,
        universal_link: String,
        scheme_link: String,
        share_message: String,
        entries: usize,
        total_bytes: u64,
        formatted_total: String,
        skipped: usize,
        is_text: bool,
    },
    Waiting {
        headline: String,
    },
    Connected {
        verification_words: Vec<String>,
        joined_words_ltr: String,
    },
    OfferReady {
        files: usize,
        dirs: usize,
        total_bytes: u64,
        formatted_size: String,
        is_text: bool,
        headline: String,
        summary_line: String,
        top_level_names: Vec<String>,
        remaining_names: usize,
        more_names_line: Option<String>,
        has_hidden_controls: bool,
        verification_words: Vec<String>,
        joined_words_ltr: String,
    },
    Progress {
        done_bytes: u64,
        total_bytes: u64,
        percent_value: u8,
        percent_text: String,
        done_bytes_text: String,
        total_bytes_text: String,
        fraction_text: String,
        menu_bar_label: String,
    },
    Done {
        files_ok: usize,
        files_failed: usize,
        bytes: u64,
        formatted_bytes: String,
        summary_text: String,
        is_text: bool,
        saved_to: Option<String>,
        placed: Vec<String>,
        received_text: Option<String>,
        sanitized_text: Option<String>,
        text_shortened: bool,
        text_had_hidden_controls: bool,
    },
    Declined {
        is_text: bool,
        headline: String,
    },
    Failed {
        headline_key: String,
        headline: String,
        cause: Option<String>,
        technical_detail: String,
    },
}

impl MacSessionEvent {
    fn from_core_error(error: &CoreError, is_sender: bool, bundle: &MacLocalizationBundle) -> Self {
        let alert = describe_core_error(error, is_sender, bundle);
        Self::Failed {
            headline_key: alert.headline_key.to_owned(),
            headline: alert.headline,
            cause: alert.cause,
            technical_detail: alert.technical_detail,
        }
    }

    fn text_verification_failed(is_sender: bool, bundle: &MacLocalizationBundle) -> Self {
        let detail = if is_sender {
            "receiver rejected text integrity verification"
        } else {
            "received text failed BLAKE3 or UTF-8 verification"
        };
        Self::Failed {
            headline_key: "errorOther".to_owned(),
            headline: bundle.text("errorOther"),
            cause: None,
            technical_detail: detail.to_owned(),
        }
    }

    fn queue_overflow_failed(headline: &str) -> Self {
        Self::Failed {
            headline_key: "errorOther".to_owned(),
            headline: headline.to_owned(),
            cause: None,
            technical_detail: format!(
                "session event queue exceeded {MAX_QUEUED_EVENTS} non-progress events without polling"
            ),
        }
    }

    fn task_panicked_failed(bundle: &MacLocalizationBundle) -> Self {
        Self::Failed {
            headline_key: "errorOther".to_owned(),
            headline: bundle.text("errorOther"),
            cause: None,
            technical_detail: "internal transfer task panicked".to_owned(),
        }
    }
}

struct AbortOnDrop(tokio::task::AbortHandle);

impl Drop for AbortOnDrop {
    fn drop(&mut self) {
        self.0.abort();
    }
}

fn spawn_monitored_session<F>(entry: &Arc<SessionEntry>, bundle: Arc<MacLocalizationBundle>, fut: F)
where
    F: std::future::Future<Output = ()> + Send + 'static,
{
    let inner = RUNTIME.spawn(fut);
    let inner_abort = inner.abort_handle();
    let abort_guard = AbortOnDrop(inner_abort.clone());
    let watch_entry = Arc::clone(entry);
    let monitor = RUNTIME.spawn(async move {
        let _abort_guard = abort_guard;
        if let Err(join_err) = inner.await
            && join_err.is_panic()
        {
            watch_entry.clear_pending_decision();
            watch_entry.push_event(MacSessionEvent::task_panicked_failed(&bundle));
        }
    });
    *lock_recover(&entry.task) = Some((monitor, inner_abort));
}

struct EventQueue {
    items: VecDeque<MacSessionEvent>,
    overflowed: bool,
}

struct SessionEntry {
    stop: MacStopHandle,
    error_other_headline: String,
    events: Mutex<EventQueue>,
    pending_decision: Mutex<Option<oneshot::Sender<OfferDecision>>>,
    pending_is_text: Mutex<Option<bool>>,
    task: Mutex<Option<(tokio::task::JoinHandle<()>, tokio::task::AbortHandle)>>,
}

impl SessionEntry {
    fn new(error_other_headline: String) -> Arc<Self> {
        Arc::new(Self {
            stop: MacStopHandle::new(),
            error_other_headline,
            events: Mutex::new(EventQueue {
                items: VecDeque::new(),
                overflowed: false,
            }),
            pending_decision: Mutex::new(None),
            pending_is_text: Mutex::new(None),
            task: Mutex::new(None),
        })
    }

    fn push_event(&self, event: MacSessionEvent) {
        let mut overflow_triggered = false;
        {
            let mut queue = lock_recover(&self.events);
            if queue.overflowed {
                return;
            }
            // Coalesce consecutive progress events so polling never falls behind on large streams.
            if matches!(event, MacSessionEvent::Progress { .. })
                && matches!(queue.items.back(), Some(MacSessionEvent::Progress { .. }))
            {
                let _ = queue.items.pop_back();
                queue.items.push_back(event);
                return;
            }
            if queue.items.len() >= MAX_QUEUED_EVENTS {
                if let Some(pos) = queue
                    .items
                    .iter()
                    .position(|ev| matches!(ev, MacSessionEvent::Progress { .. }))
                {
                    let _ = queue.items.remove(pos);
                    queue.items.push_back(event);
                } else if matches!(event, MacSessionEvent::Progress { .. }) {
                    // Never evict non-progress lifecycle events to make room for progress ticks.
                } else {
                    // Non-progress queue capacity exceeded: fail closed and end the session
                    // instead of silently dropping lifecycle events like `offer_ready`.
                    queue.overflowed = true;
                    queue.items.clear();
                    queue
                        .items
                        .push_back(MacSessionEvent::queue_overflow_failed(
                            &self.error_other_headline,
                        ));
                    overflow_triggered = true;
                }
                if !overflow_triggered {
                    return;
                }
            } else {
                queue.items.push_back(event);
                return;
            }
        }

        if overflow_triggered {
            self.stop.cancel();
            self.clear_pending_decision();
        }
    }

    fn drain_ndjson(&self) -> String {
        let drained: Vec<MacSessionEvent> = {
            let mut queue = lock_recover(&self.events);
            queue.items.drain(..).collect()
        };
        if drained.is_empty() {
            return String::new();
        }
        let mut out = String::new();
        for ev in drained {
            if let Ok(line) = serde_json::to_string(&ev) {
                out.push_str(&line);
                out.push('\n');
            }
        }
        out
    }

    fn set_pending_decision(&self, tx: oneshot::Sender<OfferDecision>, is_text: bool) {
        *lock_recover(&self.pending_is_text) = Some(is_text);
        *lock_recover(&self.pending_decision) = Some(tx);
    }

    fn clear_pending_decision(&self) {
        *lock_recover(&self.pending_decision) = None;
        *lock_recover(&self.pending_is_text) = None;
    }

    fn take_pending_decision(&self) -> Option<(oneshot::Sender<OfferDecision>, bool)> {
        let tx = lock_recover(&self.pending_decision).take()?;
        let is_text = lock_recover(&self.pending_is_text).take().unwrap_or(false);
        Some((tx, is_text))
    }
}

fn register_session(entry: Arc<SessionEntry>) -> u64 {
    let id = NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed);
    lock_recover(&SESSIONS).insert(id, entry);
    id
}

fn lookup_session(handle: u64) -> Option<Arc<SessionEntry>> {
    if handle == 0 {
        return None;
    }
    lock_recover(&SESSIONS).get(&handle).cloned()
}

fn join_words_ltr(words: &[String]) -> String {
    let joined = words.join(" \u{00B7} ");
    format!("\u{2066}{joined}\u{2069}")
}

fn make_event_callback(
    entry: Arc<SessionEntry>,
    bundle: Arc<MacLocalizationBundle>,
) -> totaldrop_core::Events {
    Arc::new(move |ev| match ev {
        Event::Waiting => {
            entry.push_event(MacSessionEvent::Waiting {
                headline: bundle.text("sendWaiting"),
            });
        }
        Event::Connected { words } => {
            let joined_words_ltr = join_words_ltr(&words);
            entry.push_event(MacSessionEvent::Connected {
                verification_words: words,
                joined_words_ltr,
            });
        }
        Event::Progress { done, total } => {
            let formatted = format_transfer_progress(done, total, &bundle);
            let clamped = if total > 0 { done.min(total) } else { done };
            entry.push_event(MacSessionEvent::Progress {
                done_bytes: clamped,
                total_bytes: total,
                percent_value: formatted.percent_value,
                percent_text: formatted.percent_text,
                done_bytes_text: formatted.done_bytes_text,
                total_bytes_text: formatted.total_bytes_text,
                fraction_text: formatted.fraction_text,
                menu_bar_label: formatted.menu_bar_label,
            });
        }
    })
}

pub(crate) fn start_send_files(
    paths: Vec<PathBuf>,
    config: MacTransferConfig,
    bundle: MacLocalizationBundle,
) -> u64 {
    let entry = SessionEntry::new(bundle.text("errorOther"));
    let handle = register_session(Arc::clone(&entry));
    let bundle = Arc::new(bundle);
    let task_entry = Arc::clone(&entry);
    let task_bundle = Arc::clone(&bundle);

    spawn_monitored_session(&entry, bundle, async move {
        let prepared = match prepare_macos_file_send(&config, &paths, &task_entry.stop).await {
            Ok(p) => p,
            Err(err) => {
                task_entry.push_event(MacSessionEvent::from_core_error(&err, true, &task_bundle));
                return;
            }
        };
        run_prepared_send(prepared, false, task_entry, task_bundle).await;
    });
    handle
}

pub(crate) fn start_send_text(
    text: String,
    config: MacTransferConfig,
    bundle: MacLocalizationBundle,
) -> u64 {
    let entry = SessionEntry::new(bundle.text("errorOther"));
    let handle = register_session(Arc::clone(&entry));
    let bundle = Arc::new(bundle);
    let task_entry = Arc::clone(&entry);
    let task_bundle = Arc::clone(&bundle);

    spawn_monitored_session(&entry, bundle, async move {
        if task_entry.stop.is_cancelled() {
            task_entry.push_event(MacSessionEvent::from_core_error(
                &CoreError::Stopped,
                true,
                &task_bundle,
            ));
            return;
        }
        let opts = config.send_options();
        let prepared = tokio::select! {
            biased;
            res = PreparedSend::text(&opts, &text, TEXT_FILE) => res,
            () = task_entry.stop.as_core_stop().stopped() => Err(CoreError::Stopped),
        };
        let prepared = match prepared {
            Ok(p) => p,
            Err(err) => {
                task_entry.push_event(MacSessionEvent::from_core_error(&err, true, &task_bundle));
                return;
            }
        };
        run_prepared_send(prepared, true, task_entry, task_bundle).await;
    });
    handle
}

async fn run_prepared_send(
    prepared: PreparedSend,
    is_text: bool,
    entry: Arc<SessionEntry>,
    bundle: Arc<MacLocalizationBundle>,
) {
    let code = prepared.code().clone();
    let share = build_share_payload(&code, &bundle);
    let (entries, total_bytes) = prepared.totals();
    let skipped = prepared.skipped();
    entry.push_event(MacSessionEvent::CodeReady {
        display_code: share.code,
        canonical_code: code.canonical(),
        universal_link: share.universal_link,
        scheme_link: share.scheme_link,
        share_message: share.message,
        entries,
        total_bytes,
        formatted_total: bundle.format_bytes(total_bytes),
        skipped,
        is_text,
    });

    let cb = make_event_callback(Arc::clone(&entry), Arc::clone(&bundle));
    let stop_clone = entry.stop.as_core_stop().clone();
    match prepared.run_with(cb, stop_clone).await {
        Ok(report) => {
            if is_text && (report.files_failed > 0 || report.files_ok == 0) {
                entry.push_event(MacSessionEvent::text_verification_failed(true, &bundle));
                return;
            }
            entry.push_event(MacSessionEvent::Done {
                files_ok: report.files_ok,
                files_failed: report.files_failed,
                bytes: report.bytes,
                formatted_bytes: bundle.format_bytes(report.bytes),
                summary_text: bundle.format_transfer_done_summary(
                    report.files_ok,
                    report.files_failed,
                    report.bytes,
                    is_text,
                    true,
                    None,
                ),
                is_text,
                saved_to: None,
                placed: Vec::new(),
                received_text: None,
                sanitized_text: None,
                text_shortened: false,
                text_had_hidden_controls: false,
            });
        }
        Err(err) => {
            entry.push_event(MacSessionEvent::from_core_error(&err, true, &bundle));
        }
    }
}

pub(crate) fn start_receive(
    code_or_link: String,
    config: MacTransferConfig,
    bundle: MacLocalizationBundle,
) -> u64 {
    let entry = SessionEntry::new(bundle.text("errorOther"));
    let handle = register_session(Arc::clone(&entry));
    let bundle = Arc::new(bundle);
    let task_entry = Arc::clone(&entry);
    let task_bundle = Arc::clone(&bundle);

    spawn_monitored_session(&entry, bundle, async move {
        let offer = match connect_macos_receive(&config, &code_or_link, &task_entry.stop).await {
            Ok(o) => o,
            Err(err) => {
                task_entry.push_event(MacSessionEvent::from_core_error(&err, false, &task_bundle));
                return;
            }
        };

        let preview = MacOfferPreview::from_offer_summary(offer.summary(), &task_bundle);
        let is_text = preview.is_text_offer;
        let words = offer.words().to_vec();
        let joined_words_ltr = join_words_ltr(&words);

        let (tx, rx) = oneshot::channel::<OfferDecision>();
        task_entry.set_pending_decision(tx, is_text);

        task_entry.push_event(MacSessionEvent::OfferReady {
            files: preview.files,
            dirs: preview.dirs,
            total_bytes: preview.total_bytes,
            formatted_size: preview.formatted_size,
            is_text,
            headline: preview.headline,
            summary_line: preview.summary_line,
            top_level_names: preview.top_level_names,
            remaining_names: preview.remaining_names,
            more_names_line: preview.more_names_line,
            has_hidden_controls: preview.has_hidden_controls,
            verification_words: words,
            joined_words_ltr,
        });

        let wait_outcome = tokio::select! {
            biased;
            res = rx => OfferWaitOutcome::Decision(res.ok()),
            () = task_entry.stop.as_core_stop().stopped() => OfferWaitOutcome::Decision(None),
            err = offer.closed() => OfferWaitOutcome::PeerClosed(err),
        };
        task_entry.clear_pending_decision();

        let decision = match wait_outcome {
            OfferWaitOutcome::Decision(d) => d,
            OfferWaitOutcome::PeerClosed(err) => {
                drop(offer);
                task_entry.push_event(MacSessionEvent::from_core_error(&err, false, &task_bundle));
                return;
            }
        };

        match decision {
            None => {
                let err = offer.stop().await;
                task_entry.push_event(MacSessionEvent::from_core_error(&err, false, &task_bundle));
            }
            Some(OfferDecision::Decline) => match offer.decline().await {
                Ok(()) => {
                    let headline = if is_text {
                        task_bundle.text("receiveTextDeclined")
                    } else {
                        task_bundle.text("receiveDeclined")
                    };
                    task_entry.push_event(MacSessionEvent::Declined { is_text, headline });
                }
                Err(err) => {
                    task_entry.push_event(MacSessionEvent::from_core_error(
                        &err,
                        false,
                        &task_bundle,
                    ));
                }
            },
            Some(OfferDecision::Accept { dest_dir }) => {
                if is_text {
                    match offer.accept_text_with(task_entry.stop.as_core_stop()).await {
                        Ok(report) => {
                            let Some(raw_text) = report.text.clone() else {
                                task_entry.push_event(MacSessionEvent::text_verification_failed(
                                    false,
                                    &task_bundle,
                                ));
                                return;
                            };
                            if report.files_failed > 0 {
                                task_entry.push_event(MacSessionEvent::text_verification_failed(
                                    false,
                                    &task_bundle,
                                ));
                                return;
                            }
                            let sanitized = task_bundle.sanitize_received_text(&raw_text);
                            task_entry.push_event(MacSessionEvent::Done {
                                files_ok: report.files_ok,
                                files_failed: report.files_failed,
                                bytes: report.bytes,
                                formatted_bytes: task_bundle.format_bytes(report.bytes),
                                summary_text: task_bundle.format_transfer_done_summary(
                                    report.files_ok,
                                    report.files_failed,
                                    report.bytes,
                                    true,
                                    false,
                                    None,
                                ),
                                is_text: true,
                                saved_to: None,
                                placed: Vec::new(),
                                received_text: Some(raw_text),
                                sanitized_text: Some(sanitized.display_text),
                                text_shortened: sanitized.shortened,
                                text_had_hidden_controls: sanitized.had_hidden_controls,
                            });
                        }
                        Err(err) => {
                            task_entry.push_event(MacSessionEvent::from_core_error(
                                &err,
                                false,
                                &task_bundle,
                            ));
                        }
                    }
                } else {
                    let Some(dest) = dest_dir else {
                        let err = offer.stop().await;
                        task_entry.push_event(MacSessionEvent::from_core_error(
                            &err,
                            false,
                            &task_bundle,
                        ));
                        return;
                    };
                    if let Err(err) = check_destination(&dest) {
                        let _ = offer.stop().await;
                        task_entry.push_event(MacSessionEvent::from_core_error(
                            &err,
                            false,
                            &task_bundle,
                        ));
                        return;
                    }
                    let cb = make_event_callback(Arc::clone(&task_entry), Arc::clone(&task_bundle));
                    // Enforce macOS Gatekeeper quarantine (`com.apple.quarantine`) on every
                    // created directory and every staged `.part` file *before* atomic placement
                    // so neither Stop nor a concurrent no-clobber rename can ever expose an
                    // untagged received file at its final path.
                    let pre_publish: PrePublishHook =
                        Arc::new(|path: &Path| crate::quarantine::apply_quarantine_to_path(path));
                    match offer
                        .accept_with_hook(
                            &dest,
                            cb,
                            task_entry.stop.as_core_stop(),
                            Some(pre_publish),
                        )
                        .await
                    {
                        Ok(report) => {
                            let dest_str = dest.to_string_lossy().into_owned();
                            let folder_label = dest
                                .file_name()
                                .map(|n| n.to_string_lossy().into_owned())
                                .unwrap_or_else(|| dest_str.clone());
                            let placed: Vec<String> = report
                                .placed
                                .iter()
                                .map(|p| task_bundle.sanitize_filename(&p.to_string_lossy()))
                                .collect();
                            task_entry.push_event(MacSessionEvent::Done {
                                files_ok: report.files_ok,
                                files_failed: report.files_failed,
                                bytes: report.bytes,
                                formatted_bytes: task_bundle.format_bytes(report.bytes),
                                summary_text: task_bundle.format_transfer_done_summary(
                                    report.files_ok,
                                    report.files_failed,
                                    report.bytes,
                                    false,
                                    false,
                                    Some(&folder_label),
                                ),
                                is_text: false,
                                saved_to: Some(dest_str),
                                placed,
                                received_text: None,
                                sanitized_text: None,
                                text_shortened: false,
                                text_had_hidden_controls: false,
                            });
                        }
                        Err(err) => {
                            task_entry.push_event(MacSessionEvent::from_core_error(
                                &err,
                                false,
                                &task_bundle,
                            ));
                        }
                    }
                }
            }
        }
    });
    handle
}

pub(crate) fn accept_offer(handle: u64, dest_dir: Option<PathBuf>) -> i32 {
    let Some(entry) = lookup_session(handle) else {
        return FFI_ERR_INVALID_HANDLE;
    };
    let Some(is_text) = *lock_recover(&entry.pending_is_text) else {
        return FFI_ERR_INVALID_STATE;
    };
    if !is_text {
        let Some(ref dir) = dest_dir else {
            return FFI_ERR_INVALID_ARG;
        };
        let Some(dir_str) = dir.to_str() else {
            return FFI_ERR_INVALID_ARG;
        };
        let bundle = MacLocalizationBundle::from_macos_preferences(&["en".to_owned()], None);
        if !validate_destination_path(dir_str, &bundle).ok {
            return FFI_ERR_INVALID_ARG;
        }
    }
    let Some((tx, _)) = entry.take_pending_decision() else {
        return FFI_ERR_INVALID_STATE;
    };
    match tx.send(OfferDecision::Accept { dest_dir }) {
        Ok(()) => FFI_OK,
        Err(_) => FFI_ERR_INVALID_STATE,
    }
}

pub(crate) fn decline_offer(handle: u64) -> i32 {
    let Some(entry) = lookup_session(handle) else {
        return FFI_ERR_INVALID_HANDLE;
    };
    let Some((tx, _)) = entry.take_pending_decision() else {
        return FFI_ERR_INVALID_STATE;
    };
    match tx.send(OfferDecision::Decline) {
        Ok(()) => FFI_OK,
        Err(_) => FFI_ERR_INVALID_STATE,
    }
}

pub(crate) fn stop_session(handle: u64) -> i32 {
    let Some(entry) = lookup_session(handle) else {
        return FFI_ERR_INVALID_HANDLE;
    };
    entry.stop.cancel();
    entry.clear_pending_decision();
    FFI_OK
}

pub(crate) fn poll_events_ndjson(handle: u64) -> Option<String> {
    let entry = lookup_session(handle)?;
    Some(entry.drain_ndjson())
}

pub(crate) fn destroy_session(handle: u64) -> i32 {
    if handle == 0 {
        return FFI_ERR_INVALID_HANDLE;
    }
    let removed = lock_recover(&SESSIONS).remove(&handle);
    let Some(entry) = removed else {
        return FFI_ERR_INVALID_HANDLE;
    };
    entry.stop.cancel();
    entry.clear_pending_decision();
    let stop = entry.stop.clone();
    if let Some((mut join, inner_abort)) = lock_recover(&entry.task).take()
        && !join.is_finished()
    {
        lock_recover(&DESTROYING).insert(handle, inner_abort.clone());
        RUNTIME.spawn(async move {
            if tokio::time::timeout(STOP_NOTICE_GRACE, &mut join)
                .await
                .is_err()
            {
                inner_abort.abort();
                let _ = (&mut join).await;
            }
            stop.wait_cleanup().await;
            lock_recover(&DESTROYING).remove(&handle);
        });
    }
    FFI_OK
}

pub(crate) fn poll_destroy_session(handle: u64, force_abort: bool) -> i32 {
    if handle == 0 {
        return FFI_ERR_INVALID_HANDLE;
    }
    let maybe_abort = lock_recover(&DESTROYING).get(&handle).cloned();
    match maybe_abort {
        Some(abort_handle) => {
            if force_abort {
                abort_handle.abort();
            }
            0
        }
        None => 1,
    }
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

    fn progress_event(done: u64) -> MacSessionEvent {
        MacSessionEvent::Progress {
            done_bytes: done,
            total_bytes: 1000,
            percent_value: 10,
            percent_text: "10%".to_owned(),
            done_bytes_text: "100 B".to_owned(),
            total_bytes_text: "1 kB".to_owned(),
            fraction_text: "100 B / 1 kB".to_owned(),
            menu_bar_label: "10% · 100 B".to_owned(),
        }
    }

    fn waiting_event(n: usize) -> MacSessionEvent {
        MacSessionEvent::Waiting {
            headline: format!("waiting-{n}"),
        }
    }

    #[test]
    fn poisoned_events_mutex_recovers_instead_of_dropping_events() {
        let entry = SessionEntry::new("localized other error".to_owned());
        let entry_clone = Arc::clone(&entry);
        let _ = std::thread::spawn(move || {
            let _guard = entry_clone.events.lock().unwrap();
            panic!("deliberate poison");
        })
        .join();
        assert!(entry.events.is_poisoned());

        entry.push_event(waiting_event(1));
        let ndjson = entry.drain_ndjson();
        assert!(ndjson.contains("waiting-1"), "got {ndjson:?}");
    }

    #[test]
    fn non_progress_queue_overflow_fails_closed_and_cancels_session() {
        let entry = SessionEntry::new("localized other error".to_owned());
        for i in 0..MAX_QUEUED_EVENTS {
            entry.push_event(waiting_event(i));
        }
        assert!(!entry.stop.is_cancelled());

        // Pushing another non-progress event past capacity must fail the session
        // instead of silently evicting an earlier lifecycle event.
        entry.push_event(waiting_event(MAX_QUEUED_EVENTS));
        assert!(entry.stop.is_cancelled());

        let ndjson = entry.drain_ndjson();
        let lines: Vec<&str> = ndjson.lines().collect();
        assert_eq!(lines.len(), 1);
        let v: serde_json::Value = serde_json::from_str(lines[0]).unwrap();
        assert_eq!(v["event"], "failed");
        assert_eq!(v["headline"], "localized other error");
        assert!(
            v["technical_detail"]
                .as_str()
                .is_some_and(|s| s.contains("exceeded"))
        );
    }

    #[test]
    fn progress_tick_does_not_evict_non_progress_events_at_capacity() {
        let entry = SessionEntry::new("localized other error".to_owned());
        for i in 0..MAX_QUEUED_EVENTS {
            entry.push_event(waiting_event(i));
        }
        entry.push_event(progress_event(42));
        assert!(!entry.stop.is_cancelled());
        let ndjson = entry.drain_ndjson();
        assert_eq!(ndjson.lines().count(), MAX_QUEUED_EVENTS);
        assert!(ndjson.contains("waiting-0"));
    }

    #[test]
    fn spawned_session_panic_pushes_terminal_failed_event() {
        let bundle = Arc::new(MacLocalizationBundle::from_macos_preferences(
            &["en".to_owned()],
            None,
        ));
        let expected_headline = bundle.text("errorOther");
        let entry = SessionEntry::new(expected_headline.clone());
        let handle = register_session(Arc::clone(&entry));

        spawn_monitored_session(&entry, Arc::clone(&bundle), async move {
            panic!("simulated background task panic");
        });

        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        let ndjson = loop {
            let drained = entry.drain_ndjson();
            if !drained.is_empty() {
                break drained;
            }
            assert!(
                std::time::Instant::now() < deadline,
                "timed out waiting for terminal failed event after task panic"
            );
            std::thread::sleep(std::time::Duration::from_millis(10));
        };
        let _ = destroy_session(handle);
        let v: serde_json::Value = serde_json::from_str(ndjson.trim()).unwrap();
        assert_eq!(v["event"], "failed");
        assert_eq!(v["headline"], expected_headline);
        assert_eq!(v["technical_detail"], "internal transfer task panicked");
    }

    #[test]
    fn abort_guard_aborts_inner_when_monitor_dropped_before_poll() {
        let dropped = Arc::new(std::sync::atomic::AtomicBool::new(false));
        struct FlagOnDrop(Arc<std::sync::atomic::AtomicBool>);
        impl Drop for FlagOnDrop {
            fn drop(&mut self) {
                self.0.store(true, std::sync::atomic::Ordering::SeqCst);
            }
        }
        let flag = FlagOnDrop(Arc::clone(&dropped));
        let inner = RUNTIME.spawn(async move {
            let _flag = flag;
            std::future::pending::<()>().await;
        });
        let inner_abort = inner.abort_handle();
        let abort_guard = AbortOnDrop(inner_abort);
        drop(abort_guard);

        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while !dropped.load(std::sync::atomic::Ordering::SeqCst) {
            assert!(
                std::time::Instant::now() < deadline,
                "inner task was not aborted when AbortOnDrop dropped"
            );
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
    }

    #[test]
    fn poll_destroy_tracks_and_force_aborts_running_session_cleanup() {
        assert_eq!(poll_destroy_session(0, false), FFI_ERR_INVALID_HANDLE);
        let bundle = Arc::new(MacLocalizationBundle::from_macos_preferences(
            &["en".to_owned()],
            None,
        ));
        let entry = SessionEntry::new(bundle.text("errorOther"));
        let handle = register_session(Arc::clone(&entry));
        let cleaned = Arc::new(std::sync::atomic::AtomicBool::new(false));
        struct CleanFlag(Arc<std::sync::atomic::AtomicBool>);
        impl Drop for CleanFlag {
            fn drop(&mut self) {
                self.0.store(true, std::sync::atomic::Ordering::SeqCst);
            }
        }
        let clean_flag = CleanFlag(Arc::clone(&cleaned));
        spawn_monitored_session(&entry, bundle, async move {
            let _clean_flag = clean_flag;
            std::future::pending::<()>().await;
        });
        assert_eq!(destroy_session(handle), FFI_OK);
        assert_eq!(poll_destroy_session(handle, true), 0);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while poll_destroy_session(handle, true) == 0 {
            assert!(
                std::time::Instant::now() < deadline,
                "timed out waiting for poll_destroy_session to report completion"
            );
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        assert!(cleaned.load(std::sync::atomic::Ordering::SeqCst));
    }
}
