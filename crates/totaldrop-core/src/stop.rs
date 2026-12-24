// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: MIT OR Apache-2.0
//
//! Stopping a transfer from another task, so the other side hears about it.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use tokio::sync::Notify;

/// A handle that stops a transfer. Clones share one state; stopping is
/// final. A stopped sender or receiver tells the other side (a `cancel`
/// message, best effort), stops its streams, removes partial files and
/// returns [`crate::Error::Stopped`].
#[derive(Debug, Clone, Default)]
pub struct Stop(Arc<Inner>);

#[derive(Debug, Default)]
struct Inner {
    notify: Notify,
    stopped: AtomicBool,
    cleanup_notify: Notify,
    active_cleanups: AtomicUsize,
}

/// Guard keeping [`Stop::wait_cleanup`] pending until dropped.
pub(crate) struct CleanupGuard(Arc<Inner>);

impl Drop for CleanupGuard {
    fn drop(&mut self) {
        if self.0.active_cleanups.fetch_sub(1, Ordering::SeqCst) == 1 {
            self.0.cleanup_notify.notify_waiters();
        }
    }
}

impl Stop {
    /// A handle that has not been stopped.
    pub fn new() -> Self {
        Self::default()
    }

    /// Stop the transfer. Calling it again does nothing.
    pub fn stop(&self) {
        if !self.0.stopped.swap(true, Ordering::SeqCst) {
            self.0.notify.notify_waiters();
        }
    }

    /// Whether [`Stop::stop`] was called.
    pub fn is_stopped(&self) -> bool {
        self.0.stopped.load(Ordering::SeqCst)
    }

    /// Resolves once the transfer is stopped; at once if it already is.
    pub async fn stopped(&self) {
        let notified = self.0.notify.notified();
        tokio::pin!(notified);
        // Register before checking, so a stop in between is not missed.
        notified.as_mut().enable();
        if self.is_stopped() {
            return;
        }
        notified.await;
    }

    /// Marks a background cleanup activity as in flight until the returned
    /// guard is dropped.
    pub(crate) fn begin_cleanup(&self) -> CleanupGuard {
        self.0.active_cleanups.fetch_add(1, Ordering::SeqCst);
        CleanupGuard(Arc::clone(&self.0))
    }

    /// Records a background cleanup task (such as receive stream shutdown)
    /// that must finish before teardown reports complete.
    pub(crate) fn register_cleanup(&self, handle: tokio::task::JoinHandle<()>) {
        if handle.is_finished() {
            return;
        }
        let Ok(rt) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let guard = self.begin_cleanup();
        rt.spawn(async move {
            let _guard = guard;
            let _ = handle.await;
        });
    }

    /// Waits for every background cleanup task registered on this handle.
    ///
    /// Cancel-safe and multi-waiter-safe: cancelling or repeating a call never
    /// discards completion tracking for in-flight cleanup work.
    pub async fn wait_cleanup(&self) {
        loop {
            let notified = self.0.cleanup_notify.notified();
            tokio::pin!(notified);
            // Register before checking, so a completion in between is not missed.
            notified.as_mut().enable();
            if self.0.active_cleanups.load(Ordering::SeqCst) == 0 {
                return;
            }
            notified.await;
        }
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;
    use std::time::Duration;

    #[tokio::test]
    async fn stopped_resolves_for_every_waiter_and_after_the_fact() {
        let stop = Stop::new();
        let a = tokio::spawn({
            let s = stop.clone();
            async move { s.stopped().await }
        });
        let b = tokio::spawn({
            let s = stop.clone();
            async move { s.stopped().await }
        });
        tokio::time::sleep(Duration::from_millis(20)).await;
        stop.stop();
        tokio::time::timeout(Duration::from_secs(1), a)
            .await
            .unwrap()
            .unwrap();
        tokio::time::timeout(Duration::from_secs(1), b)
            .await
            .unwrap()
            .unwrap();
        // A waiter that comes later returns at once.
        tokio::time::timeout(Duration::from_millis(50), stop.stopped())
            .await
            .unwrap();
        assert!(stop.is_stopped());
    }

    #[tokio::test]
    async fn wait_cleanup_awaits_registered_tasks() {
        let stop = Stop::new();
        let (release_tx, release_rx) = tokio::sync::oneshot::channel::<()>();
        let done = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&done);
        let handle = tokio::spawn(async move {
            let _ = release_rx.await;
            flag.store(true, Ordering::SeqCst);
        });
        stop.register_cleanup(handle);
        let waiter = tokio::spawn({
            let s = stop.clone();
            async move { s.wait_cleanup().await }
        });
        assert!(!done.load(Ordering::SeqCst));
        assert!(!waiter.is_finished());
        let _ = release_tx.send(());
        tokio::time::timeout(Duration::from_secs(1), waiter)
            .await
            .unwrap()
            .unwrap();
        assert!(done.load(Ordering::SeqCst));
    }

    #[tokio::test]
    async fn wait_cleanup_blocks_concurrent_and_retry_waiters_until_exit() {
        let stop = Stop::new();
        let (release_tx, release_rx) = tokio::sync::oneshot::channel::<()>();
        let done = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&done);
        let handle = tokio::spawn(async move {
            let _ = release_rx.await;
            flag.store(true, Ordering::SeqCst);
        });
        stop.register_cleanup(handle);

        let mut first = tokio::spawn({
            let s = stop.clone();
            async move { s.wait_cleanup().await }
        });
        assert!(
            tokio::time::timeout(Duration::from_millis(30), &mut first)
                .await
                .is_err(),
            "first wait_cleanup returned while cleanup task was still active"
        );
        first.abort();
        let _ = first.await;

        let mut second = tokio::spawn({
            let s = stop.clone();
            async move { s.wait_cleanup().await }
        });
        let mut third = tokio::spawn({
            let s = stop.clone();
            async move { s.wait_cleanup().await }
        });
        assert!(
            tokio::time::timeout(Duration::from_millis(30), &mut second)
                .await
                .is_err(),
            "retry wait_cleanup returned while cleanup task was still active"
        );
        assert!(
            tokio::time::timeout(Duration::from_millis(30), &mut third)
                .await
                .is_err(),
            "concurrent wait_cleanup returned while cleanup task was still active"
        );
        assert!(!done.load(Ordering::SeqCst));

        let _ = release_tx.send(());
        tokio::time::timeout(Duration::from_secs(1), second)
            .await
            .unwrap()
            .unwrap();
        tokio::time::timeout(Duration::from_secs(1), third)
            .await
            .unwrap()
            .unwrap();
        assert!(done.load(Ordering::SeqCst));
    }
}
