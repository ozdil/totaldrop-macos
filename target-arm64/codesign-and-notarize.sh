#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# ADR 0009 two-stage macOS codesign and notarization script for Apple Silicon:
# - Without Apple Developer secrets (CI stage 1-4): applies a valid ad-hoc
#   signature (`codesign -s -`), required by Apple Silicon's kernel policy.
# - With Developer ID + App Store Connect API secrets (CI release stage 5):
#   signs with Hardened Runtime, submits to Apple Notary Service, and staples.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_BUNDLE="${1:-${ROOT_DIR}/dist/arm64/TotalDrop.app}"
DMG_PATH="${2:-}"

EXT_BUNDLE="${APP_BUNDLE}/Contents/PlugIns/FinderShareExtension.appex"

if [[ -z "${APPLE_DEVELOPER_ID_APPLICATION:-}" ]]; then
  echo "==> [arm64] Applying ad-hoc signature (ADR 0009 account-free CI mode)"
  if [[ -d "${EXT_BUNDLE}" ]]; then
    codesign --force --sign - "${EXT_BUNDLE}"
  fi
  codesign --force --deep --sign - "${APP_BUNDLE}"
  codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
  exit 0
fi

echo "==> [arm64] Signing with Developer ID Application + Hardened Runtime"

embed_and_verify_profile() {
  local profile_path="$1"
  local target_bundle="$2"
  local expected_bundle_id="$3"
  local label="$4"

  if [[ -z "${profile_path}" || ! -f "${profile_path}" ]]; then
    echo "error: missing Developer ID provisioning profile for ${label} (set APPLE_APP_PROVISIONING_PROFILE / APPLE_EXT_PROVISIONING_PROFILE)" >&2
    exit 1
  fi

  python3 - "${profile_path}" "${expected_bundle_id}" <<'PY'
import plistlib, subprocess, sys

profile_path, expected_bundle_id = sys.argv[1], sys.argv[2]
xml_bytes = subprocess.check_output(["security", "cms", "-D", "-i", profile_path])
doc = plistlib.loads(xml_bytes)
ent = doc.get("Entitlements") or {}
app_id = str(ent.get("com.apple.application-identifier") or ent.get("application-identifier") or "")
groups = [str(g) for g in (ent.get("com.apple.security.application-groups") or [])]

if not app_id.endswith("." + expected_bundle_id) and app_id != expected_bundle_id:
    raise SystemExit(
        f"error: provisioning profile {profile_path} authorizes {app_id!r}, expected suffix '.{expected_bundle_id}'"
    )
if "group.app.totaldrop.mac" not in groups:
    raise SystemExit(
        f"error: provisioning profile {profile_path} does not authorize App Group 'group.app.totaldrop.mac' (got {groups!r})"
    )
PY

  cp "${profile_path}" "${target_bundle}/Contents/embedded.provisionprofile"
}

embed_and_verify_profile \
  "${APPLE_APP_PROVISIONING_PROFILE:-}" \
  "${APP_BUNDLE}" \
  "app.totaldrop.mac" \
  "TotalDrop.app"

if [[ -d "${EXT_BUNDLE}" ]]; then
  embed_and_verify_profile \
    "${APPLE_EXT_PROVISIONING_PROFILE:-}" \
    "${EXT_BUNDLE}" \
    "app.totaldrop.mac.FinderShareExtension" \
    "FinderShareExtension.appex"
  codesign \
    --force \
    --options runtime \
    --timestamp \
    --entitlements "${SCRIPT_DIR}/entitlements.plist" \
    --sign "${APPLE_DEVELOPER_ID_APPLICATION}" \
    "${EXT_BUNDLE}"
fi
codesign \
  --force \
  --options runtime \
  --timestamp \
  --entitlements "${SCRIPT_DIR}/entitlements.plist" \
  --sign "${APPLE_DEVELOPER_ID_APPLICATION}" \
  "${APP_BUNDLE}"

codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

if [[ -n "${DMG_PATH}" && -n "${APPLE_ASC_KEY_ID:-}" && -n "${APPLE_ASC_ISSUER_ID:-}" && -n "${APPLE_ASC_KEY_PATH:-}" ]]; then
  echo "==> [arm64] Submitting ${DMG_PATH} to Apple Notary Service"
  xcrun notarytool submit "${DMG_PATH}" \
    --key "${APPLE_ASC_KEY_PATH}" \
    --key-id "${APPLE_ASC_KEY_ID}" \
    --issuer "${APPLE_ASC_ISSUER_ID}" \
    --wait
  xcrun stapler staple "${DMG_PATH}"
  spctl --assess --type open --context context:primary-signature --verbose "${DMG_PATH}"
fi
