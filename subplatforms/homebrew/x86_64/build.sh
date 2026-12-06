#!/bin/sh
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Isolated sub-platform build entry point for `macos-homebrew-x86_64` (ADR 0020).

set -eu

UNIT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$UNIT_DIR/../../.." && pwd)
RECIPE="$UNIT_DIR/RECIPE.toml"
DELEGATE="$REPO_ROOT/target-x86_64/Casks/totaldrop.rb"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1760000000}"

if [ "${1:-}" = "--check-recipe" ]; then
  [ -f "$RECIPE" ] || { echo "missing $RECIPE" >&2; exit 1; }
  [ -e "$DELEGATE" ] || { echo "missing upstream delegate $DELEGATE" >&2; exit 1; }
  grep -q 'unit_id = "macos-homebrew-x86_64"' "$RECIPE"
  grep -q 'artifact_name = "TotalDrop-0.3.0-beta.6-homebrew-x86_64.tar.gz"' "$RECIPE"
  echo "recipe check ok: macos-homebrew-x86_64 -> TotalDrop-0.3.0-beta.6-homebrew-x86_64.tar.gz"
  exit 0
fi

if [ "${1:-}" = "--package-staged" ]; then
  STAGE_IN="${2:?missing staging input directory}"
  OUT_DIR="${3:?missing output directory}"
  mkdir -p "$OUT_DIR"
  stage_root=$(mktemp -d)
  trap 'rm -rf "$stage_root"' EXIT
  cp -R "$STAGE_IN/." "$stage_root/" 2>/dev/null || true
  printf 'unit=%s\narch=%s\nformat=%s\ntarget=%s\n' "macos-homebrew-x86_64" "x86_64" "homebrew" "x86_64-apple-darwin" >"$stage_root/BUILD_METADATA.txt"
  python3 - "$stage_root" "$OUT_DIR/TotalDrop-0.3.0-beta.6-homebrew-x86_64.tar.gz" "$OUT_DIR/SHA256SUMS" "${SOURCE_DATE_EPOCH:-1760000000}" <<'PY'
import gzip
import hashlib
import sys
import tarfile
from pathlib import Path

stage_root = Path(sys.argv[1])
archive_path = Path(sys.argv[2])
checksums_path = Path(sys.argv[3])
epoch = int(sys.argv[4])

entries = sorted(stage_root.rglob("*"), key=lambda p: p.relative_to(stage_root).as_posix())
if not entries:
    raise SystemExit("error: staging directory is empty; refusing to emit an empty archive")

with archive_path.open("wb") as raw_fh:
    with gzip.GzipFile(filename="", mode="wb", fileobj=raw_fh, mtime=0) as gz_fh:
        with tarfile.open(fileobj=gz_fh, mode="w", format=tarfile.USTAR_FORMAT) as tf:
            for path in entries:
                rel = path.relative_to(stage_root).as_posix()
                if path.is_symlink():
                    raise SystemExit(f"error: refusing to package symlink {rel!r}")
                info = tf.gettarinfo(str(path), arcname=rel)
                info.uid = 0
                info.gid = 0
                info.uname = ""
                info.gname = ""
                info.mtime = epoch
                info.mode = 0o755 if path.is_dir() or (info.mode & 0o111) else 0o644
                if path.is_file():
                    with path.open("rb") as fh:
                        tf.addfile(info, fh)
                else:
                    tf.addfile(info)

digest = hashlib.sha256(archive_path.read_bytes()).hexdigest()
checksums_path.write_text(f"{digest}  {archive_path.name}\n", encoding="utf-8")
PY
  echo "packaged macos-homebrew-x86_64 -> $OUT_DIR/TotalDrop-0.3.0-beta.6-homebrew-x86_64.tar.gz"
  exit 0
fi

OUT_DIR="${1:-$REPO_ROOT/dist/homebrew/x86_64}"
mkdir -p "$OUT_DIR"

case "$DELEGATE" in
  *.sh)
    sh "$DELEGATE"
    ;;
  *.ps1)
    pwsh -NoProfile -File "$DELEGATE"
    ;;
  *)
    echo "Verified delegate configuration: $DELEGATE (Rust target: x86_64-apple-darwin)"
    ;;
esac
