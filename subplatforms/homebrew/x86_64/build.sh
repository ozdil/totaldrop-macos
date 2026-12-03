#!/bin/sh
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Isolated sub-platform build entry point for `macos-homebrew-x86_64` (ADR 0020).
# Derives Cask `sha256` strictly from finalized, notarized DMG `SHA256SUMS`
# (`--sha256sums <path>` or `DMG_SHA256SUMS`) rather than a throwaway `.dmg`.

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

pack_homebrew_bundle() {
  stage_root="$1"
  out_dir="$2"
  artifact="TotalDrop-0.3.0-beta.6-homebrew-x86_64.tar.gz"
  mkdir -p "$out_dir"
  python3 - "$stage_root" "$out_dir/$artifact" "$SOURCE_DATE_EPOCH" <<'PY'
import gzip
import hashlib
import sys
import tarfile
from pathlib import Path

stage_root = Path(sys.argv[1])
out_file = Path(sys.argv[2])
epoch = int(sys.argv[3])

entries = sorted(stage_root.rglob("*"), key=lambda p: p.relative_to(stage_root).as_posix())
if not entries:
    raise SystemExit("error: staging directory is empty; refusing to emit an empty archive")

with out_file.open("wb") as raw_fh:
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

digest = hashlib.sha256(out_file.read_bytes()).hexdigest()
(out_file.parent / "SHA256SUMS").write_text(f"{digest}  {out_file.name}\n", encoding="utf-8")
PY
  echo "packaged macos-homebrew-x86_64 -> $out_dir/$artifact"
}

render_and_pack() {
  sums_path="$1"
  out_dir="$2"
  if [ -z "$sums_path" ] || [ ! -f "$sums_path" ]; then
    echo "error: finalized DMG SHA256SUMS file is required (--sha256sums <path> or DMG_SHA256SUMS); refusing to hash a throwaway unsigned .dmg" >&2
    exit 1
  fi
  stage_root=$(mktemp -d)
  trap 'rm -rf "$stage_root"' EXIT
  mkdir -p "$stage_root/Casks"
  python3 "$REPO_ROOT/tools/render-homebrew-cask.py" \
    --render-release x86_64 \
    --sha256sums "$sums_path" \
    --output "$stage_root/Casks/totaldrop.rb"
  printf 'unit=%s\narch=%s\nformat=%s\ntarget=%s\n' "macos-homebrew-x86_64" "x86_64" "homebrew" "x86_64-apple-darwin" >"$stage_root/BUILD_METADATA.txt"
  pack_homebrew_bundle "$stage_root" "$out_dir"
}

if [ "${1:-}" = "--package-staged" ]; then
  STAGE_IN="${2:?missing staging input directory}"
  OUT_DIR="${3:?missing output directory}"
  render_and_pack "$STAGE_IN/SHA256SUMS" "$OUT_DIR"
  exit 0
fi

SHA256SUMS_PATH="${DMG_SHA256SUMS:-}"
OUT_DIR=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --sha256sums)
      SHA256SUMS_PATH="${2:?missing path after --sha256sums}"
      shift 2
      ;;
    --*)
      echo "error: unknown option $1 (usage: build.sh [--check-recipe | --package-staged <stage> <out> | --sha256sums <SHA256SUMS> [<out-dir>]])" >&2
      exit 1
      ;;
    *)
      OUT_DIR="$1"
      shift
      ;;
  esac
done

OUT_DIR="${OUT_DIR:-$REPO_ROOT/dist/homebrew/x86_64}"
render_and_pack "$SHA256SUMS_PATH" "$OUT_DIR"
