#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# ADR 0009 two-stage macOS inside-out codesign and notarization script for Apple Silicon:
# - Without Apple Developer secrets (CI stage 1-4): applies valid inside-out ad-hoc
#   signatures (`codesign -s -`), required by Apple Silicon's kernel policy.
# - With Developer ID + App Store Connect API secrets (CI release stage 5):
#   signs inside-out with Hardened Runtime using direct Developer ID entitlements
#   (`entitlements-direct.plist` + `FinderShareExtension-entitlements.plist` by default,
#   avoiding provisioning-profile-only keys that cause `amfid` SIGKILL on direct installs;
#   `MACOS_SANDBOX_PROFILE=1` is currently refused until `quarantine.rs` supports App Sandbox),
#   submits `.dmg` or `.pkg` to Apple Notary Service, staples, and verifies with `spctl`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_BUNDLE="${1:-${ROOT_DIR}/dist/arm64/TotalDrop.app}"
ARTIFACT_PATH="${2:-}"

EXT_BUNDLE="${APP_BUNDLE}/Contents/PlugIns/FinderShareExtension.appex"
EXT_ENTITLEMENTS="${SCRIPT_DIR}/FinderShareExtension-entitlements.plist"

if [[ -z "${APPLE_DEVELOPER_ID_APPLICATION:-}" ]]; then
  echo "==> [arm64] Applying inside-out ad-hoc signature (ADR 0009 account-free CI mode)"
  if [[ -d "${EXT_BUNDLE}" ]]; then
    codesign --force --entitlements "${EXT_ENTITLEMENTS}" --sign - "${EXT_BUNDLE}"
    codesign --verify --strict --verbose=2 "${EXT_BUNDLE}"
  fi
  codesign --force --sign - "${APP_BUNDLE}"
  codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
  exit 0
fi

echo "==> [arm64] Signing inside-out with Developer ID Application + Hardened Runtime"

if [[ "${MACOS_SANDBOX_PROFILE:-0}" == "1" ]]; then
  echo "error: MACOS_SANDBOX_PROFILE=1 is currently refused because App Sandbox denies com.apple.quarantine setxattr (EPERM) in crates/totaldrop-macos-ffi/src/quarantine.rs" >&2
  exit 1
fi

APP_ENTITLEMENTS="${SCRIPT_DIR}/entitlements-direct.plist"
EXT_ENTITLEMENTS="${SCRIPT_DIR}/FinderShareExtension-entitlements.plist"

if [[ -d "${EXT_BUNDLE}" ]]; then
  codesign \
    --force \
    --options runtime \
    --timestamp \
    --entitlements "${EXT_ENTITLEMENTS}" \
    --sign "${APPLE_DEVELOPER_ID_APPLICATION}" \
    "${EXT_BUNDLE}"
  codesign --verify --strict --verbose=2 "${EXT_BUNDLE}"
fi
codesign \
  --force \
  --options runtime \
  --timestamp \
  --entitlements "${APP_ENTITLEMENTS}" \
  --sign "${APPLE_DEVELOPER_ID_APPLICATION}" \
  "${APP_BUNDLE}"

codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

if [[ -n "${ARTIFACT_PATH}" && -n "${APPLE_ASC_KEY_ID:-}" && -n "${APPLE_ASC_ISSUER_ID:-}" && -n "${APPLE_ASC_KEY_PATH:-}" ]]; then
  echo "==> [arm64] Submitting ${ARTIFACT_PATH} to Apple Notary Service"
  xcrun notarytool submit "${ARTIFACT_PATH}" \
    --key "${APPLE_ASC_KEY_PATH}" \
    --key-id "${APPLE_ASC_KEY_ID}" \
    --issuer "${APPLE_ASC_ISSUER_ID}" \
    --wait
  xcrun stapler staple "${ARTIFACT_PATH}"
  xcrun stapler validate "${ARTIFACT_PATH}"
  case "${ARTIFACT_PATH}" in
    *.pkg)
      spctl --assess --type install --verbose "${ARTIFACT_PATH}"
      ;;
    *)
      spctl --assess --type open --context context:primary-signature --verbose "${ARTIFACT_PATH}"
      ;;
  esac
fi
