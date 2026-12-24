<!-- SPDX-FileCopyrightText: 2026 The TotalDrop Contributors -->
<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/totaldrop-app/totaldrop/main/docs/assets/lockup-dark.svg">
  <img src="https://raw.githubusercontent.com/totaldrop-app/totaldrop/main/docs/assets/lockup-light.svg" alt="TotalDrop" width="220">
</picture>

# TotalDrop — Native macOS Module (`07-macos`)

[![CI](https://img.shields.io/github/actions/workflow/status/totaldrop-app/totaldrop-macos/ci.yml?branch=main&style=flat-square&label=CI&labelColor=09090B&color=27272E)](https://github.com/totaldrop-app/totaldrop-macos/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-GPL--3.0--or--later-27272E?style=flat-square&labelColor=09090B)](REUSE.toml)
[![Kanban](https://img.shields.io/badge/Kanban-Project%20%231-27272E?style=flat-square&labelColor=09090B)](https://github.com/orgs/totaldrop-app/projects/1)

</div>

Native macOS desktop application for [TotalDrop](https://totaldrop.app), built with **Swift 6 strict concurrency** (`SwiftUI` + `AppKit`) over the shared Rust client engine (`totaldrop-core`, `totaldrop-proto`, `totaldrop-crypto`, and `totaldrop-l10n`) and an audited C ABI staticlib (`totaldrop-macos-ffi`) in accordance with **ADR 0009**, **ADR 0019**, and **ADR 0020**.

## Architecture

| Layer | Path | Responsibility |
| --- | --- | --- |
| Protocol, Crypto & Core | `crates/totaldrop-{proto,crypto,core,l10n}` | CPace PAKE, QUIC + Noise `XXpsk3` + ML-KEM-768 hybrid transport, STREAM chunk AEAD, BLAKE3 file verification, and 35-language ICU localization (`unsafe_code = "forbid"`) |
| Safe macOS Rust Bridge | `crates/totaldrop-macos-bridge` | Workspace `unsafe_code = "forbid"` bridge for `totaldrop://` and Universal Link parsing (`https://totaldrop.app/r#<code>`), Finder `file://` APFS NFD-to-NFC validation, 35-language `Locale.preferredLanguages` negotiation, RTL direction, and regional progress formatting |
| Audited C ABI FFI Layer | `crates/totaldrop-macos-ffi` | Minimal `staticlib` + `rlib` C ABI boundary (`libtotaldrop_macos_ffi.a`, `totaldrop_macos_ffi.h`) with panic guards, 2-thread Tokio session runtime, and NDJSON event stream |
| Native Swift 6 UI | `ui-swiftui-macos/` | Swift 6 `TotalDropMac` (`CTotalDropMacFFI` + `RustMacBridge`, `NavigationSplitView` vibrancy materials, `MenuBarExtra`, `IOKit` sleep assertion, `Vision` QR picker & drag-and-drop reader, `CoreImage` QR generator, ADR 0030 Beam Drop `AppIcon.icns`) and `FinderShareExtension` |
| Apple Silicon Unit | `target-arm64/` | Isolated M1–M4 (`aarch64-apple-darwin`) build, ADR 0009 inside-out ad-hoc / Developer ID notarization, UDZO `.dmg` packaging, and Homebrew Cask recipe |
| Intel Mac Unit | `target-x86_64/` | Isolated Intel (`x86_64-apple-darwin`) build, codesigning/notarization, `.dmg` recipe, and `lipo` universal binary merge |

## Deep Links & Universal Links

- **Custom URL Scheme (active):** `totaldrop://r/<code>` registered in `target-arm64/Info.plist` (`CFBundleURLTypes`).
- **Universal Links (deferred to [#25](https://github.com/totaldrop-app/totaldrop-macos/issues/25)):** `https://totaldrop.app/r#<code>` link parsing is already supported in Rust so transfer codes stay in the client-only fragment; the template `ui-swiftui-macos/apple-app-site-association` is not yet published, and enabling `com.apple.developer.associated-domains` (`applinks:totaldrop.app`) on `target-arm64/entitlements-direct.plist` will follow Developer ID provisioning profile setup.
- Both link routes funnel through `totaldrop_mac_handle_url_json` (`TransferCode::from_link` in Rust), stripping invisible bidi marks, percent-decoding once, filling Receive without auto-connecting (`T19`), and guarding active transfers (`linkBusy`).

## Verification

Run the full Rust workspace lint, test, and static asset/version parity checks:

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
python3 tools/check-versions.py
python3 tools/render-macos-assets.py --check
python3 tools/verify-macos-bundle.py --self-test
python3 tools/verify-subplatforms.py
./tools/check-spdx.sh
```

On macOS 15+ (pinned GitHub `macos-15` runner per ADR 0009):

```bash
./target-arm64/build.sh
./target-arm64/codesign-and-notarize.sh dist/arm64/TotalDrop.app
./target-arm64/create-dmg.sh
python3 tools/verify-macos-bundle.py \
  --app dist/arm64/TotalDrop.app \
  --arch arm64 \
  --check-native \
  --dmg dist/arm64/TotalDrop-0.3.0-beta.6-arm64.dmg \
  --sha256sums dist/arm64/SHA256SUMS
```

Verify artifact provenance before opening an unnotarized CI build:

```bash
shasum -a 256 -c dist/arm64/SHA256SUMS
gh attestation verify dist/arm64/TotalDrop-0.3.0-beta.6-arm64.dmg --repo totaldrop-app/totaldrop-macos
```

## License

- Application, FFI boundary, and macOS bridge (`crates/totaldrop-macos-ffi`, `crates/totaldrop-macos-bridge`, `ui-swiftui-macos`, `target-*`): `GPL-3.0-or-later`
- Core protocol and localization libraries (`crates/totaldrop-{core,crypto,proto,l10n}`): `MIT OR Apache-2.0`
