#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Packages the universal (arm64 + x86_64) TotalDrop.app bundle into both a
# compressed UDZO .dmg and a non-relocatable distribution .pkg, optionally signs
# both with Developer ID Application / Installer, and emits SHA256SUMS.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
VERSION="${TOTALDROP_VERSION:-0.3.0-beta.6}"
OUT_DIR="${1:-${ROOT_DIR}/dist/universal}"
APP_BUNDLE="${2:-${OUT_DIR}/TotalDrop.app}"
DMG_NAME="TotalDrop-${VERSION}-universal.dmg"
PKG_NAME="TotalDrop-${VERSION}-universal.pkg"
DMG_PATH="${OUT_DIR}/${DMG_NAME}"
PKG_PATH="${OUT_DIR}/${PKG_NAME}"

if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "error: missing universal app bundle at ${APP_BUNDLE}" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

DMG_STAGING="${WORK_DIR}/dmg-staging"
PAYLOAD_ROOT="${WORK_DIR}/payload"
COMPONENT_PLIST="${WORK_DIR}/component.plist"
COMPONENT_PKG="${WORK_DIR}/TotalDrop-component.pkg"
DIST_XML="${WORK_DIR}/distribution.xml"

mkdir -p "${OUT_DIR}" "${DMG_STAGING}" "${PAYLOAD_ROOT}"
cp -R "${APP_BUNDLE}" "${DMG_STAGING}/TotalDrop.app"
ln -s /Applications "${DMG_STAGING}/Applications"

rm -f "${DMG_PATH}" "${PKG_PATH}"
hdiutil create \
  -volname "TotalDrop" \
  -srcfolder "${DMG_STAGING}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

if [[ -n "${APPLE_DEVELOPER_ID_APPLICATION:-}" ]]; then
  echo "==> [universal] Signing ${DMG_NAME} with Developer ID Application"
  codesign --force --timestamp --sign "${APPLE_DEVELOPER_ID_APPLICATION}" "${DMG_PATH}"
  codesign --verify --verbose=2 "${DMG_PATH}"
fi

cp -R "${APP_BUNDLE}" "${PAYLOAD_ROOT}/TotalDrop.app"
pkgbuild --analyze --root "${PAYLOAD_ROOT}" "${COMPONENT_PLIST}"
python3 - "${COMPONENT_PLIST}" <<'PY'
import plistlib
import sys
from pathlib import Path

p = Path(sys.argv[1])
data = plistlib.loads(p.read_bytes())
for entry in data:
    if isinstance(entry, dict):
        entry["BundleIsRelocatable"] = False
p.write_bytes(plistlib.dumps(data))
PY

pkgbuild \
  --root "${PAYLOAD_ROOT}" \
  --component-plist "${COMPONENT_PLIST}" \
  --identifier "app.totaldrop.mac.pkg" \
  --version "${VERSION}" \
  --install-location "/Applications" \
  "${COMPONENT_PKG}"

cat >"${DIST_XML}" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>TotalDrop ${VERSION}</title>
  <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
  <domains enable_localSystem="true"/>
  <volume-check>
    <allowed-os-versions>
      <os-version min="15.0"/>
    </allowed-os-versions>
  </volume-check>
  <choices-outline>
    <line choice="app.totaldrop.mac.choice"/>
  </choices-outline>
  <choice id="app.totaldrop.mac.choice" title="TotalDrop">
    <pkg-ref id="app.totaldrop.mac.pkg"/>
  </choice>
  <pkg-ref id="app.totaldrop.mac.pkg" version="${VERSION}" onConclusion="none">TotalDrop-component.pkg</pkg-ref>
</installer-gui-script>
EOF

if [[ -n "${APPLE_DEVELOPER_ID_INSTALLER:-}" ]]; then
  echo "==> [universal] Building signed distribution installer ${PKG_NAME}"
  productbuild \
    --distribution "${DIST_XML}" \
    --package-path "${WORK_DIR}" \
    --sign "${APPLE_DEVELOPER_ID_INSTALLER}" \
    --timestamp \
    "${PKG_PATH}"
  pkgutil --check-signature "${PKG_PATH}"
else
  echo "==> [universal] Building unsigned distribution installer ${PKG_NAME} (ADR 0009 account-free CI mode)"
  productbuild \
    --distribution "${DIST_XML}" \
    --package-path "${WORK_DIR}" \
    "${PKG_PATH}"
fi

(
  cd "${OUT_DIR}"
  shasum -a 256 "${DMG_NAME}" "${PKG_NAME}" > SHA256SUMS
)
echo "==> [universal] Created ${DMG_PATH} and ${PKG_PATH}"
