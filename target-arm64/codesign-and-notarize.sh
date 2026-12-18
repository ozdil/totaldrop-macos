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
#   set `MACOS_SANDBOX_PROFILE=1` to use `entitlements.plist` with an embedded profile),
#   submits `.dmg` or `.pkg` to Apple Notary Service, staples, and verifies with `spctl`.
# - Pass `--notarize-only <dmg-or-pkg>` to notarize, staple, and assess a packaged
#   installer without re-signing `TotalDrop.app`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

notarize_and_staple() {
  local artifact_path="$1"
  local require_creds="${2:-0}"
  if [[ -z "${artifact_path}" ]]; then
    if [[ "${require_creds}" == "1" ]]; then
      echo "error: --notarize-only requires an artifact path" >&2
      exit 1
    fi
    return 0
  fi
  if [[ -z "${APPLE_ASC_KEY_ID:-}" || -z "${APPLE_ASC_ISSUER_ID:-}" || -z "${APPLE_ASC_KEY_PATH:-}" ]]; then
    if [[ "${require_creds}" == "1" ]]; then
      echo "error: --notarize-only requires APPLE_ASC_KEY_ID, APPLE_ASC_ISSUER_ID, and APPLE_ASC_KEY_PATH" >&2
      exit 1
    fi
    return 0
  fi
  echo "==> [arm64] Submitting ${artifact_path} to Apple Notary Service"
  xcrun notarytool submit "${artifact_path}" \
    --key "${APPLE_ASC_KEY_PATH}" \
    --key-id "${APPLE_ASC_KEY_ID}" \
    --issuer "${APPLE_ASC_ISSUER_ID}" \
    --wait
  xcrun stapler staple "${artifact_path}"
  xcrun stapler validate "${artifact_path}"
  case "${artifact_path}" in
    *.pkg)
      spctl --assess --type install --verbose "${artifact_path}"
      ;;
    *)
      spctl --assess --type open --context context:primary-signature --verbose "${artifact_path}"
      ;;
  esac
}

if [[ "${1:-}" == "--notarize-only" ]]; then
  ARTIFACT_ONLY="${2:?usage: codesign-and-notarize.sh --notarize-only <dmg-or-pkg>}"
  notarize_and_staple "${ARTIFACT_ONLY}" 1
  exit 0
fi

APP_BUNDLE="${1:-${ROOT_DIR}/dist/arm64/TotalDrop.app}"
ARTIFACT_PATH="${2:-}"
EXT_BUNDLE="${APP_BUNDLE}/Contents/PlugIns/FinderShareExtension.appex"

if [[ -z "${APPLE_DEVELOPER_ID_APPLICATION:-}" ]]; then
  echo "==> [arm64] Applying inside-out ad-hoc signature (ADR 0009 account-free CI mode)"
  if [[ -d "${EXT_BUNDLE}" ]]; then
    codesign --force --sign - "${EXT_BUNDLE}"
    codesign --verify --strict --verbose=2 "${EXT_BUNDLE}"
  fi
  codesign --force --sign - "${APP_BUNDLE}"
  codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
  exit 0
fi

echo "==> [arm64] Signing inside-out with Developer ID Application + Hardened Runtime"

TMP_ENT_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_ENT_DIR}"' EXIT

embed_and_verify_profile() {
  local profile_path="$1"
  local target_bundle="$2"
  local expected_bundle_id="$3"
  local label="$4"
  local base_entitlements="$5"
  local out_entitlements="$6"

  if [[ -z "${profile_path}" || ! -f "${profile_path}" ]]; then
    echo "error: missing Developer ID provisioning profile for ${label} (set APPLE_APP_PROVISIONING_PROFILE / APPLE_EXT_PROVISIONING_PROFILE)" >&2
    exit 1
  fi

  python3 - "${profile_path}" "${expected_bundle_id}" "${base_entitlements}" "${out_entitlements}" <<'PY'
import plistlib, subprocess, sys
from pathlib import Path

profile_path, expected_bundle_id, base_ent_path, out_ent_path = sys.argv[1:5]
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

with Path(base_ent_path).open("rb") as fh:
    out_ent = plistlib.load(fh)

out_ent["com.apple.application-identifier"] = app_id
team_id = str(ent.get("com.apple.developer.team-identifier") or "")
if not team_id:
    team_ids = doc.get("TeamIdentifier") or []
    if team_ids:
        team_id = str(team_ids[0])
if team_id:
    out_ent["com.apple.developer.team-identifier"] = team_id

if expected_bundle_id == "app.totaldrop.mac.FinderShareExtension":
    allowed_ext_keys = {
        "com.apple.security.app-sandbox",
        "com.apple.security.application-groups",
        "com.apple.application-identifier",
        "com.apple.developer.team-identifier",
    }
    out_ent = {k: v for k, v in out_ent.items() if k in allowed_ext_keys}

with Path(out_ent_path).open("wb") as fh:
    plistlib.dump(out_ent, fh, fmt=plistlib.FMT_XML)
PY

  cp "${profile_path}" "${target_bundle}/Contents/embedded.provisionprofile"
}

if [[ "${MACOS_SANDBOX_PROFILE:-0}" == "1" ]]; then
  APP_ENTITLEMENTS="${TMP_ENT_DIR}/app.entitlements.plist"
  embed_and_verify_profile \
    "${APPLE_APP_PROVISIONING_PROFILE:-}" \
    "${APP_BUNDLE}" \
    "app.totaldrop.mac" \
    "TotalDrop.app" \
    "${SCRIPT_DIR}/entitlements.plist" \
    "${APP_ENTITLEMENTS}"
  if [[ -d "${EXT_BUNDLE}" ]]; then
    EXT_ENTITLEMENTS="${TMP_ENT_DIR}/ext.entitlements.plist"
    embed_and_verify_profile \
      "${APPLE_EXT_PROVISIONING_PROFILE:-}" \
      "${EXT_BUNDLE}" \
      "app.totaldrop.mac.FinderShareExtension" \
      "FinderShareExtension.appex" \
      "${SCRIPT_DIR}/FinderShareExtension.entitlements.plist" \
      "${EXT_ENTITLEMENTS}"
  fi
else
  APP_ENTITLEMENTS="${SCRIPT_DIR}/entitlements-direct.plist"
  EXT_ENTITLEMENTS="${SCRIPT_DIR}/FinderShareExtension-entitlements.plist"
fi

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
notarize_and_staple "${ARTIFACT_PATH}"
