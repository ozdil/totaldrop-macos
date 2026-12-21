#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""Deterministic Homebrew Cask renderer and verifier for TotalDrop on macOS.

Supports:
  - `--check`: verify checked-in `target-arm64/Casks/totaldrop.rb` (dual-arch)
    and `target-x86_64/Casks/totaldrop.rb` (Intel) match deterministic templates
    and pass `ruby -c` syntax validation when Ruby is installed.
  - `--write`: regenerate the checked-in template Casks from Cargo.toml version.
  - `--render-release`: render production release Cask(s) with verified 64-hex
    SHA-256 digests injected directly from CLI flags or a `SHA256SUMS` file.
  - `--self-test`: validate release rendering, SHA-256 validation, and syntax.
"""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
ARM64_PLACEHOLDER = "REPLACE_WITH_CI_ARM64_DMG_SHA256"
X86_64_PLACEHOLDER = "REPLACE_WITH_CI_X86_64_DMG_SHA256"
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


def read_app_version() -> str:
    cargo_toml = REPO_ROOT / "crates/totaldrop-macos-ffi/Cargo.toml"
    data = tomllib.loads(cargo_toml.read_text(encoding="utf-8"))
    return str(data["package"]["version"])


def validate_sha256(value: str, label: str, allow_placeholder: bool) -> str:
    cleaned = value.strip()
    if allow_placeholder and cleaned in (ARM64_PLACEHOLDER, X86_64_PLACEHOLDER):
        return cleaned
    lowered = cleaned.lower()
    if not SHA256_RE.match(lowered):
        raise ValueError(f"{label} must be a 64-character lowercase hex SHA-256 digest, got {value!r}")
    return lowered


def render_dual_cask(
    version: str,
    arm64_sha256: str = ARM64_PLACEHOLDER,
    x86_64_sha256: str = X86_64_PLACEHOLDER,
    tag_prefix: str = "macos-v",
    allow_placeholder: bool = True,
) -> str:
    arm_sha = validate_sha256(arm64_sha256, "arm64_sha256", allow_placeholder)
    intel_sha = validate_sha256(x86_64_sha256, "x86_64_sha256", allow_placeholder)
    # REUSE-IgnoreStart (the literals below are templates for generated Casks, not this file's tags)
    header = (
        "# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors\n"
        "# SPDX-License-Identifier: GPL-3.0-or-later\n"
    )
    # REUSE-IgnoreEnd
    return (
        header
        + "#\n"
        "# Homebrew Cask for TotalDrop on macOS (ADR 0009 & ADR 0015).\n"
        "# Published to totaldrop-app/homebrew-tap with Developer ID + Apple Notary Service.\n"
        "\n"
        'cask "totaldrop" do\n'
        '  arch arm: "arm64", intel: "x86_64"\n'
        "\n"
        f'  version "{version}"\n'
        f'  sha256 arm:   "{arm_sha}",\n'
        f'         intel: "{intel_sha}"\n'
        "\n"
        f'  url "https://github.com/totaldrop-app/totaldrop-macos/releases/download/{tag_prefix}#{{version}}/TotalDrop-#{{version}}-#{{arch}}.dmg",\n'
        '      verified: "github.com/totaldrop-app/totaldrop-macos/"\n'
        '  name "TotalDrop"\n'
        '  desc "Send files straight to another device, end-to-end encrypted"\n'
        '  homepage "https://totaldrop.app"\n'
        "\n"
        "  livecheck do\n"
        "    url :url\n"
        r"    regex(/^macos-v?(\d+(?:\.\d+)+(?:-[a-z0-9.]+)?)$/i)"
        "\n"
        "    strategy :github_releases\n"
        "  end\n"
        "\n"
        '  depends_on macos: ">= :sequoia"\n'
        "\n"
        '  app "TotalDrop.app"\n'
        "\n"
        "  zap trash: [\n"
        '    "~/Library/Application Scripts/app.totaldrop.mac",\n'
        '    "~/Library/Application Support/TotalDrop",\n'
        '    "~/Library/Caches/app.totaldrop.mac",\n'
        '    "~/Library/Containers/app.totaldrop.mac",\n'
        '    "~/Library/Containers/app.totaldrop.mac.FinderShareExtension",\n'
        '    "~/Library/Group Containers/group.app.totaldrop.mac",\n'
        '    "~/Library/Preferences/app.totaldrop.mac.plist",\n'
        "  ]\n"
        "end\n"
    )


def render_single_arch_cask(
    version: str,
    arch: str,
    sha256: str,
    tag_prefix: str = "macos-v",
    allow_placeholder: bool = True,
) -> str:
    if arch not in ("arm64", "x86_64"):
        raise ValueError(f"unsupported arch: {arch!r}")
    digest = validate_sha256(sha256, f"{arch}_sha256", allow_placeholder)
    ruby_arch = ":arm64" if arch == "arm64" else ":x86_64"
    arch_label = "Apple Silicon" if arch == "arm64" else "Intel Mac"
    # REUSE-IgnoreStart (the literals below are templates for generated Casks, not this file's tags)
    header = (
        "# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors\n"
        "# SPDX-License-Identifier: GPL-3.0-or-later\n"
    )
    # REUSE-IgnoreEnd
    return (
        header
        + "#\n"
        f"# {arch_label} ({arch}-apple-darwin) Homebrew Cask recipe for TotalDrop on macOS.\n"
        "\n"
        'cask "totaldrop" do\n'
        f'  version "{version}"\n'
        f'  sha256 "{digest}"\n'
        "\n"
        f'  url "https://github.com/totaldrop-app/totaldrop-macos/releases/download/{tag_prefix}#{{version}}/TotalDrop-#{{version}}-{arch}.dmg",\n'
        '      verified: "github.com/totaldrop-app/totaldrop-macos/"\n'
        '  name "TotalDrop"\n'
        f'  desc "Send files straight to another device, end-to-end encrypted ({arch_label})"\n'
        '  homepage "https://totaldrop.app"\n'
        "\n"
        '  depends_on macos: ">= :sequoia"\n'
        f"  depends_on arch: {ruby_arch}\n"
        "\n"
        '  app "TotalDrop.app"\n'
        "\n"
        "  zap trash: [\n"
        '    "~/Library/Application Scripts/app.totaldrop.mac",\n'
        '    "~/Library/Application Support/TotalDrop",\n'
        '    "~/Library/Caches/app.totaldrop.mac",\n'
        '    "~/Library/Containers/app.totaldrop.mac",\n'
        '    "~/Library/Containers/app.totaldrop.mac.FinderShareExtension",\n'
        '    "~/Library/Group Containers/group.app.totaldrop.mac",\n'
        '    "~/Library/Preferences/app.totaldrop.mac.plist",\n'
        "  ]\n"
        "end\n"
    )


def parse_sha256sums(path: Path) -> dict[str, str]:
    mapping: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        parts = line.strip().split()
        if len(parts) >= 2:
            digest = parts[0].lower()
            filename = Path(parts[-1].lstrip("*")).name
            if SHA256_RE.match(digest):
                mapping[filename] = digest
    return mapping


def check_ruby_syntax(cask_path: Path) -> bool:
    ruby = shutil.which("ruby")
    if not ruby:
        return False
    subprocess.run([ruby, "-c", str(cask_path)], check=True, stdout=subprocess.DEVNULL)
    return True


def run_self_test() -> None:
    version = read_app_version()
    sample_arm = "a" * 64
    sample_x86 = "b" * 64
    rendered_dual = render_dual_cask(
        version,
        arm64_sha256=sample_arm,
        x86_64_sha256=sample_x86,
        allow_placeholder=False,
    )
    assert "REPLACE_WITH_" not in rendered_dual
    assert sample_arm in rendered_dual and sample_x86 in rendered_dual
    assert "~/Library/Application Support/TotalDrop" in rendered_dual
    assert 'depends_on macos: ">= :sequoia"' in rendered_dual

    # Negative test: placeholder must fail when allow_placeholder=False.
    try:
        render_dual_cask(version, allow_placeholder=False)
    except ValueError:
        pass
    else:
        raise AssertionError("expected placeholder SHA-256 to fail in release mode")

    with tempfile.TemporaryDirectory() as tmp:
        cask_file = Path(tmp) / "totaldrop.rb"
        cask_file.write_text(rendered_dual, encoding="utf-8")
        check_ruby_syntax(cask_file)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify checked-in Homebrew Casks match templates")
    parser.add_argument("--write", action="store_true", help="Regenerate checked-in Homebrew Cask templates")
    parser.add_argument("--self-test", action="store_true", help="Run renderer self-tests")
    parser.add_argument(
        "--render-release",
        choices=("dual", "arm64", "x86_64"),
        default=None,
        help="Render a production Cask with real SHA-256 digests",
    )
    parser.add_argument("--version", default=None, help="Override app version (defaults to Cargo.toml)")
    parser.add_argument("--tag-prefix", default="macos-v", help="GitHub release tag prefix (default: macos-v)")
    parser.add_argument("--sha256sums", type=Path, default=None, help="Optional SHA256SUMS file to extract DMG digests")
    parser.add_argument("--arm64-sha256", default=None, help="Explicit arm64 .dmg SHA-256 digest")
    parser.add_argument("--x86_64-sha256", default=None, help="Explicit x86_64 .dmg SHA-256 digest")
    parser.add_argument("--output", type=Path, default=None, help="Output file path for --render-release")
    args = parser.parse_args()

    version = args.version or read_app_version()
    dual_path = REPO_ROOT / "target-arm64/Casks/totaldrop.rb"
    intel_path = REPO_ROOT / "target-x86_64/Casks/totaldrop.rb"

    if args.self_test:
        run_self_test()
        print("render-homebrew-cask self-test OK")
        return 0

    if args.write:
        dual_path.write_text(render_dual_cask(version), encoding="utf-8")
        intel_path.write_text(
            render_single_arch_cask(version, "x86_64", X86_64_PLACEHOLDER),
            encoding="utf-8",
        )
        print(f"wrote Homebrew Casks for v{version}")
        return 0

    if args.check:
        expected_dual = render_dual_cask(version)
        expected_intel = render_single_arch_cask(version, "x86_64", X86_64_PLACEHOLDER)
        if dual_path.read_text(encoding="utf-8") != expected_dual:
            print(f"error: {dual_path} drifted from deterministic template", file=sys.stderr)
            return 1
        if intel_path.read_text(encoding="utf-8") != expected_intel:
            print(f"error: {intel_path} drifted from deterministic template", file=sys.stderr)
            return 1
        ruby_checked = check_ruby_syntax(dual_path) and check_ruby_syntax(intel_path)
        print(
            f"Homebrew Casks OK: v{version}, dual + x86_64 exact match "
            f"(ruby -c: {'verified' if ruby_checked else 'skipped on host without ruby'})"
        )
        return 0

    if args.render_release:
        sums = parse_sha256sums(args.sha256sums) if args.sha256sums else {}
        arm_sha = args.arm64_sha256 or sums.get(f"TotalDrop-{version}-arm64.dmg", "")
        intel_sha = args.x86_64_sha256 or sums.get(f"TotalDrop-{version}-x86_64.dmg", "")

        if args.render_release == "dual":
            content = render_dual_cask(
                version,
                arm64_sha256=arm_sha,
                x86_64_sha256=intel_sha,
                tag_prefix=args.tag_prefix,
                allow_placeholder=False,
            )
        elif args.render_release == "arm64":
            content = render_single_arch_cask(
                version,
                "arm64",
                arm_sha,
                tag_prefix=args.tag_prefix,
                allow_placeholder=False,
            )
        else:
            content = render_single_arch_cask(
                version,
                "x86_64",
                intel_sha,
                tag_prefix=args.tag_prefix,
                allow_placeholder=False,
            )

        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(content, encoding="utf-8")
            check_ruby_syntax(args.output)
            print(f"rendered release Cask ({args.render_release}) -> {args.output}")
        else:
            sys.stdout.write(content)
        return 0

    parser.print_help()
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
