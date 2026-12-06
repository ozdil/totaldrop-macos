#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""CI verifier for isolated `subplatforms/<format>/<arch>/` units in `totaldrop-macos` (ADR 0020)."""

from __future__ import annotations

import gzip
import hashlib
import shutil
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
EXPECTED_REPO = "totaldrop-macos"
EXPECTED_PLATFORM = "macos"
EXPECTED_UNITS = 6


def main() -> int:
    sub_root = REPO_ROOT / "subplatforms"
    if not sub_root.is_dir():
        print(f"error: missing {sub_root}", file=sys.stderr)
        return 1

    recipes = sorted(sub_root.glob("*/*/RECIPE.toml"))
    if len(recipes) != EXPECTED_UNITS:
        print(
            f"error: expected {EXPECTED_UNITS} subplatform units in {EXPECTED_REPO}, found {len(recipes)}",
            file=sys.stderr,
        )
        return 1

    has_dash = shutil.which("dash") is not None
    portable_tested = 0

    for recipe_path in recipes:
        unit_dir = recipe_path.parent
        fmt = unit_dir.parent.name
        arch = unit_dir.name
        data = tomllib.loads(recipe_path.read_text(encoding="utf-8"))

        expected_unit_id = f"{EXPECTED_PLATFORM}-{fmt}-{arch}"
        assert data["unit_id"] == expected_unit_id, f"unit_id mismatch in {recipe_path}"
        assert data["repository"] == EXPECTED_REPO, f"repository mismatch in {recipe_path}"
        assert data["platform"] == EXPECTED_PLATFORM
        assert data["format"] == fmt
        assert data["arch"] == arch
        assert data["reproducible"] is True
        assert data["provenance"] == "sigstore-oidc"
        assert data["checksums_file"] == "SHA256SUMS"
        assert data["l10n_locales"] == 35

        workflow = REPO_ROOT / data["workflow"]
        if not workflow.is_file():
            print(f"error: missing workflow {workflow}", file=sys.stderr)
            return 1

        build_rel = (unit_dir / "build.sh").relative_to(REPO_ROOT).as_posix()
        verify_rel = (unit_dir / "verify.sh").relative_to(REPO_ROOT).as_posix()
        for rel_script in (build_rel, verify_rel):
            subprocess.run(["sh", "-n", rel_script], cwd=REPO_ROOT, check=True)
            if has_dash:
                subprocess.run(["dash", "-n", rel_script], cwd=REPO_ROOT, check=True)

        subprocess.run(["sh", build_rel, "--check-recipe"], cwd=REPO_ROOT, check=True, stdout=subprocess.DEVNULL)
        subprocess.run(["sh", verify_rel, "--check-recipe"], cwd=REPO_ROOT, check=True, stdout=subprocess.DEVNULL)

        # End-to-end staged archive build, determinism, SHA256SUMS, and empty-gzip rejection checks
        if fmt in ("dmg", "pkg", "homebrew", "tar-gz", "static-tar-gz", "wasm32-simd128", "wasm32-baseline"):
            with tempfile.TemporaryDirectory() as tmp:
                tmp_path = Path(tmp)
                stage_in = tmp_path / "stage"
                out_dir_a = tmp_path / "out_a"
                out_dir_b = tmp_path / "out_b"
                stage_in.mkdir()
                (stage_in / "SOURCE_COMMIT.txt").write_text("unit=smoke\nsha=0000000\n", encoding="utf-8")
                subprocess.run(
                    ["sh", build_rel, "--package-staged", stage_in.as_posix(), out_dir_a.as_posix()],
                    cwd=REPO_ROOT,
                    check=True,
                    stdout=subprocess.DEVNULL,
                )
                subprocess.run(
                    ["sh", build_rel, "--package-staged", stage_in.as_posix(), out_dir_b.as_posix()],
                    cwd=REPO_ROOT,
                    check=True,
                    stdout=subprocess.DEVNULL,
                )
                sums_a = (out_dir_a / "SHA256SUMS").read_text(encoding="utf-8")
                sums_b = (out_dir_b / "SHA256SUMS").read_text(encoding="utf-8")
                if sums_a != sums_b:
                    print(f"error: non-deterministic output in {build_rel}: {sums_a!r} != {sums_b!r}", file=sys.stderr)
                    return 1
                subprocess.run(
                    ["sh", verify_rel, out_dir_a.as_posix()],
                    cwd=REPO_ROOT,
                    check=True,
                    stdout=subprocess.DEVNULL,
                )
                # Regression check: verify.sh MUST reject a 20-byte empty gzip stream (macOS BSD tar bug)
                empty_dir = tmp_path / "empty_gz"
                empty_dir.mkdir()
                empty_art = empty_dir / data["artifact_name"]
                with gzip.GzipFile(filename="", mode="wb", fileobj=empty_art.open("wb"), mtime=0) as gz_fh:
                    gz_fh.write(b"")
                empty_sha = hashlib.sha256(empty_art.read_bytes()).hexdigest()
                (empty_dir / "SHA256SUMS").write_text(f"{empty_sha}  {empty_art.name}\n", encoding="utf-8")
                bad = subprocess.run(
                    ["sh", verify_rel, empty_dir.as_posix()],
                    cwd=REPO_ROOT,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                if bad.returncode == 0:
                    print(f"error: {verify_rel} accepted an empty gzip archive!", file=sys.stderr)
                    return 1
                portable_tested += 1

    print(
        f"subplatforms OK ({EXPECTED_REPO}): {len(recipes)}/{EXPECTED_UNITS} isolated units verified "
        f"(portable archive smoke tests={portable_tested})."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
