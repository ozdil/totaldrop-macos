# Apple Developer ID Signing & Notary Service Checklist

Use this checklist when onboarding or rotating Apple Developer Program
credentials for **TotalDrop for macOS** (`app.totaldrop.mac`).

> **Security invariant:** Never commit `.p12`, `.cer`, `.p8`, `.mobileprovision`,
> or private keys into any TotalDrop repository (`CI` `Secrets` job rejects them
> unconditionally). Store them strictly as encrypted GitHub Actions Repository /
> Environment secrets.

---

## 1. Apple Developer Portal Certificates

Create and export the following certificates from **Apple Developer Portal ->
Certificates, Identifiers & Profiles -> Certificates**:

1. **Developer ID Application** (required for `TotalDrop.app`, `FinderShareExtension.appex`, and `.dmg` images)
   - Export private key + certificate from Keychain Access as `dev-id-app.p12` with a strong random password.
   - Record the exact signing identity string shown by `security find-identity -v -p codesigning`, e.g.:
     `Developer ID Application: TotalDrop Contributors (TEAMID1234)`
2. **Developer ID Installer** (required for signed `.pkg` installers)
   - Export private key + certificate from Keychain Access as `dev-id-installer.p12` with a strong random password.
   - Record the exact signing identity string shown by `security find-identity -v`, e.g.:
     `Developer ID Installer: TotalDrop Contributors (TEAMID1234)`
3. **App Store Connect API Key** (required for non-interactive `xcrun notarytool`)
   - In **App Store Connect -> Users and Access -> Integrations -> App Store Connect API**, generate a key with the **Developer** (or **App Manager**) role.
   - Download `AuthKey_<KEYID>.p8` (one-time download) and record `Key ID` and `Issuer ID`.

---

## 2. Required GitHub Actions Environment Secrets (`macos-release` in `totaldrop-app/totaldrop-macos`)

Configure a protected GitHub Actions environment named **`macos-release`** with
**required co-maintainer reviewers** and deployment branch/tag policies
restricted strictly to `main` and `macos-v*` tags. Store all Apple signing and
Notary secrets **exclusively inside `macos-release`** (never as repository-wide
secrets).

Base64-encode binary `.p12` and `.p8` files cleanly with zero line wraps:
```bash
base64 -i dev-id-app.p12 | tr -d '\n'
base64 -i dev-id-installer.p12 | tr -d '\n'
base64 -i AuthKey_<KEYID>.p8 | tr -d '\n'
```

| Secret Name | Required For | Description |
| --- | --- | --- |
| `APPLE_DEVELOPER_ID_APPLICATION_P12_B64` | `.app`, `.dmg`, `.pkg` | Base64-encoded Developer ID Application `.p12` |
| `APPLE_DEVELOPER_ID_APPLICATION_P12_PASSWORD` | `.app`, `.dmg`, `.pkg` | Import password for Developer ID Application `.p12` |
| `APPLE_DEVELOPER_ID_APPLICATION` | `.app`, `.dmg`, `.pkg` | Exact `Developer ID Application: ... (TEAMID)` string |
| `APPLE_DEVELOPER_ID_INSTALLER_P12_B64` | Signed `.pkg` | Base64-encoded Developer ID Installer `.p12` |
| `APPLE_DEVELOPER_ID_INSTALLER_P12_PASSWORD` | Signed `.pkg` | Import password for Developer ID Installer `.p12` |
| `APPLE_DEVELOPER_ID_INSTALLER` | Signed `.pkg` | Exact `Developer ID Installer: ... (TEAMID)` string |
| `APPLE_ASC_KEY_ID` | Apple Notary Service | 10-character App Store Connect API Key ID |
| `APPLE_ASC_ISSUER_ID` | Apple Notary Service | App Store Connect API Issuer UUID |
| `APPLE_ASC_KEY_P8_B64` | Apple Notary Service | Base64-encoded `AuthKey_<KEYID>.p8` private key |

---

## 3. Entitlements & `amfid` Verification (`TN3127`)

Direct Developer ID distribution (`.dmg`, `.pkg`, Homebrew Cask) MUST NOT carry
provisioning-profile-restricted entitlements without an embedded provisioning
profile, or macOS `amfid` will terminate the process with `SIGKILL` (`Code Signature Invalid`) on launch.

- `target-arm64/entitlements-direct.plist` (default for `TotalDrop.app`):
  - Only `com.apple.security.network.client` and `com.apple.security.network.server`
  - Zero `com.apple.developer.*`, zero `com.apple.security.application-groups`, zero `com.apple.security.app-sandbox`
  - Zero Hardened Runtime relaxations (no `allow-jit`, no `disable-library-validation`, no `allow-dyld-environment-variables`)
- `target-arm64/FinderShareExtension-entitlements.plist` (default for `FinderShareExtension.appex`):
  - Contains `com.apple.security.app-sandbox = true` (no App Group entitlement, so no provisioning profile is required)
- `target-arm64/entitlements.plist` (reserved Mac App Store / provisioning-profile mode; `MACOS_SANDBOX_PROFILE=1` is currently refused until `crates/totaldrop-macos-ffi/src/quarantine.rs` supports sandboxed quarantine writes).

Enforced automatically by `python3 tools/check-versions.py` on every PR.

---

## 4. Post-Notarization Verification Commands (macOS 15)

Before publishing any signed release artifact to users or Homebrew:

- [ ] **Inside-out app bundle signature:**
  ```bash
  codesign --verify --strict --verbose=2 TotalDrop.app/Contents/PlugIns/FinderShareExtension.appex
  codesign --verify --deep --strict --verbose=2 TotalDrop.app
  codesign -dv --entitlements - TotalDrop.app
  ```
- [ ] **Gatekeeper & stapled Notary ticket (`.dmg`):**
  ```bash
  xcrun stapler validate TotalDrop-<ver>-arm64.dmg
  spctl --assess --type open --context context:primary-signature --verbose TotalDrop-<ver>-arm64.dmg
  ```
- [ ] **Gatekeeper & stapled Notary ticket (`.pkg`):**
  ```bash
  pkgutil --check-signature TotalDrop-<ver>-arm64.pkg
  xcrun stapler validate TotalDrop-<ver>-arm64.pkg
  spctl --assess --type install --verbose TotalDrop-<ver>-arm64.pkg
  ```
- [ ] **Clean-machine launch smoke test:**
  Mount `.dmg`, drag `TotalDrop.app` to `/Applications`, launch on a fresh macOS 15 user account, confirm zero Gatekeeper warnings, confirm Local Network prompt appears on LAN transfer, and verify Finder Share Sheet + `Send with TotalDrop` Services handoff.
- [ ] **If notarization rejects a submission:** inspect the exact Apple Notary JSON log immediately:
  ```bash
  xcrun notarytool log <SUBMISSION_ID> \
    --key AuthKey_<KEYID>.p8 \
    --key-id "$APPLE_ASC_KEY_ID" \
    --issuer "$APPLE_ASC_ISSUER_ID"
  ```
