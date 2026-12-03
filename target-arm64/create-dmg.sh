#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Packages TotalDrop.app (Apple Silicon arm64) into a compressed UDZO .dmg
# with an Applications drop-link, optionally signs with Developer ID Application,
# and emits SHA256SUMS.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
VERSION="${TOTALDROP_VERSION:-0.3.0-beta.6}"
OUT_DIR="${1:-${ROOT_DIR}/dist/arm64}"
APP_BUNDLE="${2:-${OUT_DIR}/TotalDrop.app}"
STAGING_DIR="${OUT_DIR}/dmg-staging"
DMG_NAME="TotalDrop-${VERSION}-arm64.dmg"
DMG_PATH="${OUT_DIR}/${DMG_NAME}"

if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "error: missing app bundle at ${APP_BUNDLE}" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"
rm -rf "${STAGING_DIR}" "${DMG_PATH}"
mkdir -p "${STAGING_DIR}"
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/TotalDrop.app"
ln -s /Applications "${STAGING_DIR}/Applications"

hdiutil create \
  -volname "TotalDrop" \
  -srcfolder "${STAGING_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

rm -rf "${STAGING_DIR}"

if [[ -n "${APPLE_DEVELOPER_ID_APPLICATION:-}" ]]; then
  echo "==> [arm64] Signing ${DMG_NAME} with Developer ID Application"
  codesign --force --timestamp --sign "${APPLE_DEVELOPER_ID_APPLICATION}" "${DMG_PATH}"
  codesign --verify --verbose=2 "${DMG_PATH}"
fi

(
  cd "${OUT_DIR}"
  shasum -a 256 "${DMG_NAME}" > SHA256SUMS
)
echo "==> [arm64] Created ${DMG_PATH}"
