#!/bin/sh
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Isolated sub-platform artifact & provenance verifier for `macos-homebrew-x86_64` (ADR 0020).

set -eu

UNIT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$UNIT_DIR/../../.." && pwd)
RECIPE="$UNIT_DIR/RECIPE.toml"
WORKFLOW="$REPO_ROOT/.github/workflows/pkg-homebrew-x86_64.yml"

if [ "${1:-}" = "--check-recipe" ]; then
  [ -f "$RECIPE" ] || { echo "missing $RECIPE" >&2; exit 1; }
  [ -f "$WORKFLOW" ] || { echo "missing workflow $WORKFLOW" >&2; exit 1; }
  sh -n "$UNIT_DIR/build.sh"
  sh -n "$UNIT_DIR/verify.sh"
  grep -q 'macos-homebrew-x86_64-v\*' "$WORKFLOW"
  echo "verify check ok: macos-homebrew-x86_64"
  exit 0
fi

ART_DIR="${1:?usage: verify.sh [--check-recipe | <artifact-dir>]}"
ARTIFACT="$ART_DIR/TotalDrop-0.3.0-beta.6-homebrew-x86_64.tar.gz"
[ -f "$ARTIFACT" ] || { echo "missing artifact $ARTIFACT" >&2; exit 1; }
[ -s "$ARTIFACT" ] || { echo "empty artifact $ARTIFACT" >&2; exit 1; }
[ -f "$ART_DIR/SHA256SUMS" ] || { echo "missing $ART_DIR/SHA256SUMS" >&2; exit 1; }
if command -v shasum >/dev/null 2>&1; then
  (cd "$ART_DIR" && shasum -a 256 -c SHA256SUMS)
else
  (cd "$ART_DIR" && sha256sum -c SHA256SUMS)
fi
python3 - "$ARTIFACT" <<'PY'
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

artifact = Path(sys.argv[1])
with tarfile.open(artifact, "r:gz") as tf:
    names = tf.getnames()
    if "Casks/totaldrop.rb" not in names:
        raise SystemExit(f"error: {artifact} missing Casks/totaldrop.rb (found {names})")
    cask_data = tf.extractfile("Casks/totaldrop.rb").read()
    ruby = shutil.which("ruby")
    if ruby:
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "totaldrop.rb"
            p.write_bytes(cask_data)
            subprocess.run([ruby, "-c", str(p)], check=True, stdout=subprocess.DEVNULL)
PY
echo "artifact verified: $ARTIFACT"
