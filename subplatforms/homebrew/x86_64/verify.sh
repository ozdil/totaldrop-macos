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
elif command -v sha256sum >/dev/null 2>&1; then
  (cd "$ART_DIR" && sha256sum -c SHA256SUMS)
fi
python3 - "$ARTIFACT" "$ART_DIR/SHA256SUMS" <<'PY'
import hashlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

artifact = Path(sys.argv[1])
checksums = Path(sys.argv[2])

expected = None
for line in checksums.read_text(encoding="utf-8").splitlines():
    parts = line.strip().split()
    if len(parts) >= 2 and parts[-1].lstrip("*") == artifact.name:
        expected = parts[0].lower()
        break
if not expected:
    raise SystemExit(f"error: {checksums} has no entry for {artifact.name}")

actual = hashlib.sha256(artifact.read_bytes()).hexdigest()
if actual != expected:
    raise SystemExit(f"error: SHA-256 mismatch for {artifact.name}: expected {expected}, got {actual}")

with tarfile.open(artifact, "r:gz") as tf:
    members = tf.getmembers()
    for m in members:
        parts = Path(m.name).parts
        if m.name.startswith("/") or ".." in parts or m.issym() or m.islnk():
            raise SystemExit(f"error: unsafe tar member {m.name!r} in {artifact}")
    non_empty_files = {m.name for m in members if m.isfile() and m.size > 0}
    for required in ("Casks/totaldrop.rb", "BUILD_METADATA.txt"):
        if required not in non_empty_files:
            raise SystemExit(f"error: {artifact} missing non-empty {required} (found {sorted(non_empty_files)})")
    cask_fh = tf.extractfile("Casks/totaldrop.rb")
    assert cask_fh is not None
    cask_data = cask_fh.read()
    cask_text = cask_data.decode("utf-8")
    if "REPLACE_WITH_CI_" in cask_text:
        raise SystemExit(f"error: {artifact} Casks/totaldrop.rb still contains placeholder SHA-256")
    if not re.search(r'sha256\s+"[0-9a-f]{64}"', cask_text):
        raise SystemExit(f"error: {artifact} Casks/totaldrop.rb missing verified 64-hex sha256")
    ruby = shutil.which("ruby")
    if ruby:
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "totaldrop.rb"
            p.write_bytes(cask_data)
            subprocess.run([ruby, "-c", str(p)], check=True, stdout=subprocess.DEVNULL)
PY
echo "artifact verified: $ARTIFACT"
