# TotalDrop for macOS — Release & Distribution Runbook

This runbook covers building, signing, notarizing, verifying, and publishing
**TotalDrop for macOS** (`totaldrop-app/totaldrop-macos`) across Apple Silicon
(`arm64`), Intel (`x86_64`), and Universal (`arm64 + x86_64`) targets in
accordance with `ADR 0009`, `ADR 0015`, `ADR 0019`, and `ADR 0020`.

---

## 1. Distribution Channels

| Artifact | Target Architecture | Primary Audience | Signing Identity |
| --- | --- | --- | --- |
| `TotalDrop-<ver>-arm64.dmg` | Apple Silicon (`arm64`) | Direct download & Homebrew Cask | Developer ID Application + Notary |
| `TotalDrop-<ver>-x86_64.dmg` | Intel Mac (`x86_64`) | Direct download & Homebrew Cask | Developer ID Application + Notary |
| `TotalDrop-<ver>-universal.dmg` | Universal (`arm64 + x86_64`) | Single-link direct download | Developer ID Application + Notary |
| `TotalDrop-<ver>-arm64.pkg` | Apple Silicon (`arm64`) | MDM / Enterprise / Installer UI | Developer ID Installer + Notary |
| `TotalDrop-<ver>-x86_64.pkg` | Intel Mac (`x86_64`) | MDM / Enterprise / Installer UI | Developer ID Installer + Notary |
| `TotalDrop-<ver>-universal.pkg` | Universal (`arm64 + x86_64`) | Universal MDM / Installer UI | Developer ID Installer + Notary |
| `Casks/totaldrop.rb` | Dual-arch (`arm64` + `x86_64`) | `brew install --cask totaldrop-app/tap/totaldrop` | Backed by notarized `.dmg` + SHA-256 |

All installers enforce `LSMinimumSystemVersion = 15.0` (macOS 15 Sequoia) and
include:
- `Contents/MacOS/TotalDropMac` linked statically to `libtotaldrop_macos_ffi.a`
- `Contents/PlugIns/FinderShareExtension.appex/Contents/MacOS/FinderShareExtension` (`MH_EXECUTE`, `NSExtensionMain`, 35-language Rust UI)
- Deterministic Beam Drop (ADR 0030) `Contents/Resources/AppIcon.icns` (7 PNG slots: `16..1024`)
- 35-language `Contents/Resources/Localizable.xcstrings` (including RTL `ar`, `fa`, `he`, `ur`)
- `Contents/Resources/apple-app-site-association` (`applinks:totaldrop.app`)
- Non-relocatable `.pkg` component plist (`BundleIsRelocatable = false`) so upgrades always update `/Applications/TotalDrop.app` cleanly.

---

## 2. Single-Source Versioning

Before cutting a release tag `macos-v<VERSION>`, update and verify:
1. `crates/totaldrop-macos-ffi/Cargo.toml` (`version = "<VERSION>"`)
2. `crates/totaldrop-macos-ffi/src/lib.rs` (`BUNDLE_VERSION = "<MONOTONIC_INTEGER>"` for Apple `CFBundleVersion`)
3. `tools/check-versions.py` (`EXPECTED_APP_VERSION`, `EXPECTED_BUILD_NUMBER`)
4. Default version fallbacks in `target-arm64/*.sh`, `target-x86_64/*.sh`, and all 6 `subplatforms/*/*/RECIPE.toml` + `.github/workflows/pkg-*.yml`
5. Regenerate checked-in Homebrew Cask templates:
   ```bash
   python3 tools/render-homebrew-cask.py --write
   python3 tools/render-homebrew-cask.py --check
   ```
6. Run all local gates before opening the release-prep PR:
   ```bash
   cargo fmt --all -- --check
   cargo clippy --workspace --all-targets --locked -- -D warnings
   cargo test --workspace --locked
   ./tools/check-spdx.sh
   python3 tools/check-versions.py
   python3 tools/render-macos-assets.py --check
   python3 tools/verify-macos-bundle.py --self-test
   python3 tools/check-xcstrings-parity.py --check
   python3 tools/verify-subplatforms.py
   ```

---

## 3. Cloud Release Execution (`.github/workflows/macos-release.yml`)

### Step A — Dry-Run Verification (`workflow_dispatch`)
Before tagging, trigger **macOS Release (.dmg, .pkg, Homebrew Cask)** manually
on `main` (`workflow_dispatch`; the workflow rejects non-`main` refs, enforces
`origin/main` ancestry, and gates behind the protected `macos-release`
environment with required co-maintainer approval) to verify:
- Full `arm64` + `x86_64` + `universal` builds on pinned `macos-15`
- Inside-out Hardened Runtime signing (`entitlements-direct.plist` + `FinderShareExtension-entitlements.plist`)
- Real UDZO `.dmg`, XAR `.pkg`, `SHA256SUMS`, and rendered `Casks/totaldrop.rb` (`ruby -c` verified)
- Set `require_notarization=true` once Apple Developer secrets are configured inside the `macos-release` environment to fail fast on any secret misconfiguration.

### Step B — Tag & Release (`macos-v<VERSION>`)
1. Confirm the target commit is already merged on `main` after co-maintainer review (`GOVERNANCE.md`).
2. Create and push an annotated tag:
   ```bash
   git tag -a macos-v0.3.0-beta.6 -m "TotalDrop for macOS 0.3.0-beta.6"
   git push origin macos-v0.3.0-beta.6
   ```
3. `.github/workflows/macos-release.yml` automatically enforces:
   - Tag version matches `crates/totaldrop-macos-ffi/Cargo.toml`
   - Tagged commit is an ancestor of `origin/main`
   - Inside-out TN3127 Developer ID signing + Apple Notary Service submission + stapling + `spctl --assess`
   - Sigstore OIDC build provenance attestations (`actions/attest-build-provenance`) for all 6 installers.
4. Publish the GitHub Release for `macos-v<VERSION>` attaching the 6 installers and consolidated `SHA256SUMS`.

---

## 4. Publishing to Homebrew Tap (`totaldrop-app/homebrew-tap`)

1. Download the `totaldrop-macos-release-<VERSION>` workflow artifact (or render locally from the published `SHA256SUMS`):
   ```bash
   python3 tools/render-homebrew-cask.py \
     --render-release dual \
     --version 0.3.0-beta.6 \
     --sha256sums SHA256SUMS \
     --output Casks/totaldrop.rb
   ```
2. Verify zero `REPLACE_WITH_` placeholders remain and Ruby syntax passes:
   ```bash
   ruby -c Casks/totaldrop.rb
   ```
3. Open a PR against `totaldrop-app/homebrew-tap` updating `Casks/totaldrop.rb`, verify `brew audit --cask --strict` on macOS 15, and merge after co-maintainer approval.

---

## 5. Account-Free Beta Fallback (`ADR 0009`)

When building without Apple Developer credentials (PR CI runs, fork builds, or
pre-notarization beta previews):
- `codesign-and-notarize.sh` applies a valid inside-out ad-hoc signature (`codesign --force --sign -`) required by Apple Silicon's kernel execution policy.
- Users testing unsigned preview builds on macOS 15 must explicitly allow the app once via **System Settings -> Privacy & Security -> Open Anyway** (or `xattr -dr com.apple.quarantine /Applications/TotalDrop.app`).
- Production releases distributed via `totaldrop.app` and Homebrew Cask MUST be Developer ID signed and Apple notarized so macOS Gatekeeper accepts them without overrides.
