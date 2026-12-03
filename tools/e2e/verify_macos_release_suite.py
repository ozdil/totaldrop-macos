#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""Unified Tier-5 opaque-box E2E verification runner for TotalDrop on macOS.

Modes:
  - `--mode static`: Linux & macOS repository-wide contract, Mach-O self-test,
    asset, 35-locale xcstrings, Homebrew Cask, and 6-subplatform verification.
  - `--mode native --dist dist`: macOS 15 post-build opaque-box audit across
    `arm64`, `x86_64`, and `universal` bundles (`TotalDropMac` + `FinderShareExtension`
    Mach-O hardening, `.app` bundle integrity, `.dmg` + `.pkg` verification,
    and release Homebrew Cask rendering).
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def run_step(label: str, cmd: list[str], report: list[dict[str, object]]) -> None:
    print(f"==> [e2e] {label}")
    subprocess.run(cmd, cwd=REPO_ROOT, check=True)
    report.append({"step": label, "status": "passed"})


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=("static", "native"), required=True)
    parser.add_argument("--dist", type=Path, default=Path("dist"))
    parser.add_argument("--version", default="0.3.0-beta.6")
    parser.add_argument("--build-number", default="6")
    parser.add_argument("--report-out", type=Path, default=None)
    args = parser.parse_args()

    py = sys.executable
    report: list[dict[str, object]] = []

    run_step("Static contracts & Tier-5 security invariants", [py, "tools/e2e/verify_static_contracts.py"], report)
    run_step("Mach-O hardening verifier self-test", [py, "tools/e2e/verify_macho_hardening.py", "--self-test"], report)
    run_step("Version, header & Developer ID entitlements parity", [py, "tools/check-versions.py"], report)
    run_step("Deterministic Beam Drop AppIcon.icns check", [py, "tools/render-macos-assets.py", "--check"], report)
    run_step("35-locale Localizable.xcstrings parity & ARB gates", [py, "tools/check-xcstrings-parity.py", "--check"], report)
    run_step("Bundle & XAR .pkg verifier self-test", [py, "tools/verify-macos-bundle.py", "--self-test"], report)
    run_step("Homebrew Cask template parity", [py, "tools/render-homebrew-cask.py", "--check"], report)
    run_step("Homebrew Cask renderer self-test", [py, "tools/render-homebrew-cask.py", "--self-test"], report)
    run_step("6 isolated sub-platform units check", [py, "tools/verify-subplatforms.py"], report)

    if args.mode == "native":
        dist_root = args.dist if args.dist.is_absolute() else (REPO_ROOT / args.dist)
        for arch in ("arm64", "x86_64", "universal"):
            arch_dir = dist_root / arch
            app = arch_dir / "TotalDrop.app"
            dmg = arch_dir / f"TotalDrop-{args.version}-{arch}.dmg"
            pkg = arch_dir / f"TotalDrop-{args.version}-{arch}.pkg"
            sums = arch_dir / "SHA256SUMS"

            run_step(
                f"Mach-O hardening audit [{arch}] TotalDropMac",
                [
                    py,
                    "tools/e2e/verify_macho_hardening.py",
                    "--binary",
                    str(app / "Contents/MacOS/TotalDropMac"),
                    "--arch",
                    arch,
                ],
                report,
            )
            run_step(
                f"Mach-O hardening audit [{arch}] FinderShareExtension",
                [
                    py,
                    "tools/e2e/verify_macho_hardening.py",
                    "--binary",
                    str(app / "Contents/PlugIns/FinderShareExtension.appex/Contents/MacOS/FinderShareExtension"),
                    "--arch",
                    arch,
                ],
                report,
            )
            run_step(
                f"Opaque-box bundle + DMG + PKG audit [{arch}]",
                [
                    py,
                    "tools/verify-macos-bundle.py",
                    "--app",
                    str(app),
                    "--version",
                    args.version,
                    "--build-number",
                    args.build_number,
                    "--arch",
                    arch,
                    "--check-native",
                    "--dmg",
                    str(dmg),
                    "--pkg",
                    str(pkg),
                    "--sha256sums",
                    str(sums),
                ],
                report,
            )

    if args.report_out is not None:
        args.report_out.parent.mkdir(parents=True, exist_ok=True)
        args.report_out.write_text(
            json.dumps({"mode": args.mode, "version": args.version, "steps": report}, indent=2) + "\n",
            encoding="utf-8",
        )

    print(f"Tier-5 macOS E2E suite OK ({args.mode}, {len(report)} checks passed).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
