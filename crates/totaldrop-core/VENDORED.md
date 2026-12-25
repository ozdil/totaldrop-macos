# Vendored `totaldrop-core` Provenance

`crates/totaldrop-core` in `totaldrop-macos` is vendored from the upstream monorepo (`https://github.com/totaldrop-app/totaldrop`, crate version `0.2.0-beta.5` at import time; see `Cargo.toml`).

## Synced Changes on This Branch (PR #26 / #24)

- `src/stop.rs`: Matches upstream `totaldrop#926` (`c16dc0d6`) plus `Stop::begin_cleanup()` from `totaldrop#966` (`CleanupDec`, `register_cleanup`, cancel-safe and multi-waiter-safe `wait_cleanup`).
- `src/transfer.rs` (`read_chunk`, `scan_file`, `walk`, `scan_with`, `#[cfg(test)]` chunk hook) and `src/lib.rs` (`ScanCleanupGuard`, `PreparedSend::new_with`, `prepare_with_scan`): Synced with upstream `totaldrop#966`.

## Known Differences from Upstream `totaldrop` (`c16dc0d6` / `#966`)

- This vendored snapshot does not yet include upstream's receive-side `PlacementGate` / `ReceiveCleanup`, `relay_directory`, or `check_hosted_relay_limit` additions (`totaldrop-macos#33` tracks `PlacementGate` parity).
- Full upstream crate resync should reconcile `src/lib.rs` and `src/transfer.rs` together rather than cherry-picking individual functions.
