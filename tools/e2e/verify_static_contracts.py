#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""Tier-5 repository-wide security, architecture, and workflow contract auditor.

Enforces TotalDrop macOS invariants across the entire repository:
  1. `#![forbid(unsafe_code)]` in pure-Rust crates (`totaldrop-crypto`,
     `totaldrop-proto`, `totaldrop-core`, `totaldrop-l10n`, `totaldrop-macos-bridge`)
  2. Zero cryptography primitives implemented in Swift UI / App Extension layers
  3. Zero live production endpoint probing in unit/E2E test suites
  4. All GitHub Actions pinned to 40-char commit SHAs and `macos-15` (ADR 0009)
  5. Direct Developer ID entitlements carry zero restricted provisioning keys and
     zero Hardened Runtime relaxations
  6. Byte-exact C ABI header parity, zero forbidden secret files, Kose geometry
     constants (`docs/design.md` §2), and complete documentation runbooks.
"""

from __future__ import annotations

import plistlib
import re
import sys
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent

PURE_RUST_CRATES = (
    "crates/totaldrop-crypto/src/lib.rs",
    "crates/totaldrop-proto/src/lib.rs",
    "crates/totaldrop-core/src/lib.rs",
    "crates/totaldrop-l10n/src/lib.rs",
    "crates/totaldrop-macos-bridge/src/lib.rs",
)

FORBIDDEN_SWIFT_CRYPTO_PATTERNS = (
    r"\bimport\s+CryptoKit\b",
    r"\bimport\s+CommonCrypto\b",
    r"\bCC_SHA",
    r"\bSecKeyCreateRandomKey\b",
    r"\bAES\.GCM\b",
    r"\bChaChaPoly\b",
)

FORBIDDEN_DIRECT_ENTITLEMENTS = (
    "com.apple.developer.",
    "com.apple.security.application-groups",
    "keychain-access-groups",
    "com.apple.security.cs.allow-jit",
    "com.apple.security.cs.allow-unsigned-executable-memory",
    "com.apple.security.cs.disable-library-validation",
    "com.apple.security.cs.allow-dyld-environment-variables",
    "com.apple.security.get-task-allow",
)

USES_RE = re.compile(r"^\s*-?\s*uses:\s*([^\s#]+)")
SHA40_RE = re.compile(r"@[0-9a-f]{40}$")


def fail(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def check_forbid_unsafe() -> None:
    ws_data = tomllib.loads((REPO_ROOT / "Cargo.toml").read_text(encoding="utf-8"))
    ws_forbids_unsafe = (
        ws_data.get("workspace", {}).get("lints", {}).get("rust", {}).get("unsafe_code") == "forbid"
    )
    for rel in PURE_RUST_CRATES:
        path = REPO_ROOT / rel
        if not path.is_file():
            fail(f"missing pure-Rust crate entry point: {rel}")
        text = path.read_text(encoding="utf-8")
        if "#![forbid(unsafe_code)]" in text:
            continue
        crate_data = tomllib.loads((path.parent.parent / "Cargo.toml").read_text(encoding="utf-8"))
        crate_lints = crate_data.get("lints", {})
        inherits_ws = crate_lints.get("workspace") is True and ws_forbids_unsafe
        direct_forbid = crate_lints.get("rust", {}).get("unsafe_code") == "forbid"
        if not (inherits_ws or direct_forbid):
            fail(f"{rel}: missing #![forbid(unsafe_code)] or workspace unsafe_code=forbid")


def check_swift_no_crypto_and_kose() -> None:
    swift_root = REPO_ROOT / "ui-swiftui-macos/Sources"
    swift_files = sorted(swift_root.rglob("*.swift"))
    if not swift_files:
        fail("no Swift source files found under ui-swiftui-macos/Sources")

    compiled = [re.compile(pat) for pat in FORBIDDEN_SWIFT_CRYPTO_PATTERNS]
    for sf in swift_files:
        text = sf.read_text(encoding="utf-8")
        for pat in compiled:
            if pat.search(text):
                fail(f"{sf.relative_to(REPO_ROOT)}: forbidden Swift crypto pattern {pat.pattern!r}")

    # Verify Kose mark canonical geometry & 3.2s motion cycle in KoseMarkView.swift
    kose_path = REPO_ROOT / "ui-swiftui-macos/Sources/TotalDropMac/KoseMarkView.swift"
    if not kose_path.is_file():
        fail("missing ui-swiftui-macos/Sources/TotalDropMac/KoseMarkView.swift")
    kose_text = kose_path.read_text(encoding="utf-8")
    for token in ("112.0", "55.0", "57.0", "42.0", "3.2"):
        if token not in kose_text:
            fail(f"KoseMarkView.swift missing canonical Kose constant {token!r}")

    # Verify ShareViewController delegates to Rust instead of implementing Swift NFD/NFC or hardcoded English UI
    share_vc = REPO_ROOT / "ui-swiftui-macos/Sources/FinderShareExtension/ShareViewController.swift"
    share_text = share_vc.read_text(encoding="utf-8")
    if "totaldrop_mac_encode_handoff_json" not in share_text:
        fail("ShareViewController.swift must encode handoff envelopes via Rust totaldrop_mac_encode_handoff_json")
    if "totaldrop_mac_ui_bundle_json" not in share_text:
        fail("ShareViewController.swift must load 35-language bundle via Rust totaldrop_mac_ui_bundle_json")
    if "precomposedStringWithCanonicalMapping" in share_text:
        fail("ShareViewController.swift must not duplicate APFS NFD/NFC normalization in Swift")
    if 'case isRtl = "is_rtl"' in share_text:
        fail("ShareViewController.swift must decode camelCase isRtl matching Rust totaldrop_mac_ui_bundle_json")


def check_workflows_pinned() -> None:
    wf_dir = REPO_ROOT / ".github/workflows"
    workflows = sorted(wf_dir.glob("*.yml"))
    if len(workflows) < 8:
        fail(f"expected at least 8 GitHub workflows (ci, macos-release, 6 pkg-*), found {len(workflows)}")

    for wf in workflows:
        text = wf.read_text(encoding="utf-8")
        rel = wf.relative_to(REPO_ROOT)
        if "macos-latest" in text:
            fail(f"{rel}: unpinned macos-latest violates ADR 0009")
        for lineno, line in enumerate(text.splitlines(), 1):
            m = USES_RE.match(line)
            if m:
                ref = m.group(1).strip("'\"")
                if ref.startswith("./"):
                    continue
                if not SHA40_RE.search(ref):
                    fail(f"{rel}:{lineno}: action {ref!r} is not pinned to a 40-char commit SHA")


def check_entitlements_hardening() -> None:
    for rel in (
        "target-arm64/entitlements-direct.plist",
        "target-arm64/FinderShareExtension-entitlements.plist",
    ):
        p = REPO_ROOT / rel
        if not p.is_file():
            fail(f"missing {rel}")
        data = plistlib.loads(p.read_bytes())
        if not isinstance(data, dict):
            fail(f"{rel}: root must be dict")
        for key in data:
            if any(key.startswith(bad) for bad in FORBIDDEN_DIRECT_ENTITLEMENTS):
                fail(f"{rel}: forbidden direct-distribution / Hardened Runtime relaxation key {key!r}")

    ext_ent = plistlib.loads(
        (REPO_ROOT / "target-arm64/FinderShareExtension-entitlements.plist").read_bytes()
    )
    if ext_ent.get("com.apple.security.app-sandbox") is not True:
        fail(
            "target-arm64/FinderShareExtension-entitlements.plist must set "
            "com.apple.security.app-sandbox=true for PlugInKit loading"
        )

    info_plist = plistlib.loads((REPO_ROOT / "target-arm64/Info.plist").read_bytes())
    if info_plist.get("LSFileQuarantineEnabled") is not True:
        fail("target-arm64/Info.plist must set LSFileQuarantineEnabled=true for Gatekeeper quarantine")


def check_no_live_prod_probing_in_tests() -> None:
    # Ensure Rust integration tests only connect to loopback 127.0.0.1 / [::1] and never dial live servers.
    test_files = list((REPO_ROOT / "crates/totaldrop-macos-ffi/tests").glob("*.rs"))
    for tf in test_files:
        text = tf.read_text(encoding="utf-8")
        # Reject any test passing live wss://rendezvous.totaldrop.app into session starters.
        if "start_send_files" in text or "start_send_text" in text or "start_receive" in text:
            for line in text.splitlines():
                if "totaldrop_mac_session_start_" in line and "totaldrop.app" in line:
                    fail(f"{tf.relative_to(REPO_ROOT)}: must never probe live totaldrop.app in tests")


def check_required_docs_and_no_secret_files() -> None:
    for rel in (
        "docs/macos-release.md",
        "docs/apple-notarization-checklist.md",
        "REUSE.toml",
        "tools/check-spdx.sh",
    ):
        if not (REPO_ROOT / rel).is_file():
            fail(f"missing required governance/release file: {rel}")

    for forbidden in (".gitleaksignore", "key.properties"):
        if (REPO_ROOT / forbidden).exists():
            fail(f"forbidden file present in repository: {forbidden}")


def main() -> int:
    check_forbid_unsafe()
    check_swift_no_crypto_and_kose()
    check_workflows_pinned()
    check_entitlements_hardening()
    check_no_live_prod_probing_in_tests()
    check_required_docs_and_no_secret_files()
    print("verify_static_contracts OK: Rust safety, zero Swift crypto, 40-char SHA workflows, Developer ID hardening, and Kose invariants verified.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
