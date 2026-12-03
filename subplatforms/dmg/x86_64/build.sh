#!/bin/sh
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Isolated sub-platform build entry point for `macos-dmg-x86_64` (ADR 0020).

set -eu

UNIT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$UNIT_DIR/../../.." && pwd)
RECIPE="$UNIT_DIR/RECIPE.toml"
DELEGATE="$REPO_ROOT/target-x86_64/create-dmg.sh"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1760000000}"

if [ "${1:-}" = "--check-recipe" ]; then
  [ -f "$RECIPE" ] || { echo "missing $RECIPE" >&2; exit 1; }
  [ -e "$DELEGATE" ] || { echo "missing upstream delegate $DELEGATE" >&2; exit 1; }
  grep -q 'unit_id = "macos-dmg-x86_64"' "$RECIPE"
  grep -q 'artifact_name = "TotalDrop-0.3.0-beta.6-x86_64.dmg"' "$RECIPE"
  echo "recipe check ok: macos-dmg-x86_64 -> TotalDrop-0.3.0-beta.6-x86_64.dmg"
  exit 0
fi

if [ "${1:-}" = "--package-staged" ]; then
  STAGE_IN="${2:?missing staging input directory containing TotalDrop.app}"
  OUT_DIR="${3:?missing output directory}"
  APP_IN="$STAGE_IN/TotalDrop.app"
  [ -d "$APP_IN" ] || { echo "error: expected staged bundle at $APP_IN" >&2; exit 1; }
  mkdir -p "$OUT_DIR"
  bash "$DELEGATE" "$OUT_DIR" "$APP_IN"
  echo "packaged macos-dmg-x86_64 -> $OUT_DIR/TotalDrop-0.3.0-beta.6-x86_64.dmg"
  exit 0
fi

OUT_DIR="${1:-$REPO_ROOT/dist/dmg/x86_64}"
mkdir -p "$OUT_DIR"
bash "$REPO_ROOT/target-x86_64/build.sh"
bash "$REPO_ROOT/target-x86_64/codesign-and-notarize.sh" "$REPO_ROOT/dist/x86_64/TotalDrop.app"
bash "$DELEGATE" "$OUT_DIR" "$REPO_ROOT/dist/x86_64/TotalDrop.app"
if [ -n "${APPLE_DEVELOPER_ID_APPLICATION:-}" ] && [ -n "${APPLE_ASC_KEY_PATH:-}" ]; then
  bash "$REPO_ROOT/target-x86_64/codesign-and-notarize.sh" \
    --notarize-only "$OUT_DIR/TotalDrop-0.3.0-beta.6-x86_64.dmg"
  (cd "$OUT_DIR" && shasum -a 256 "TotalDrop-0.3.0-beta.6-x86_64.dmg" > SHA256SUMS)
fi
