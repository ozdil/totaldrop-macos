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
elif out_ent.get("com.apple.developer.associated-domains"):
    req_domains = [str(d) for d in out_ent["com.apple.developer.associated-domains"]]
    prof_domains = [str(d) for d in (ent.get("com.apple.developer.associated-domains") or [])]
    if "*" not in prof_domains:
        missing = [d for d in req_domains if d not in prof_domains]
        if missing:
            raise SystemExit(
                f"error: provisioning profile {profile_path} does not authorize associated-domains {missing!r} (got {prof_domains!r})"
            )

with Path(out_ent_path).open("wb") as fh:
    plistlib.dump(out_ent, fh, fmt=plistlib.FMT_XML)
PY

  cp "${profile_path}" "${target_bundle}/Contents/embedded.provisionprofile"
}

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
