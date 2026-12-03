#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""Verifier for assembled TotalDrop.app bundles and .dmg outputs on macOS.

Validates:
  - TotalDrop.app bundle structure (`Contents/Info.plist`, `PkgInfo`, `MacOS/TotalDropMac`,
    `Resources/AppIcon.icns`, `Resources/Localizable.xcstrings`,
    `Resources/apple-app-site-association`, `PlugIns/FinderShareExtension.appex`)
  - Info.plist keys (`CFBundleIdentifier`, `CFBundleShortVersionString`, strictly numeric
    `CFBundleVersion`, `CFBundleIconFile`, `LSMinimumSystemVersion`, `CFBundleURLTypes`)
  - AppIcon.icns header magic and all 7 required PNG sizes (16..1024)
  - Localizable.xcstrings 35-locale parity
  - On macOS (`--check-native`): Mach-O architecture slices (`lipo -archs`),
    non-system dylib hygiene (`otool -L`), and strict ad-hoc/Developer ID `codesign --verify`
  - Optional `.dmg` + `SHA256SUMS` verification (`--dmg <path>`)
  - `--self-test` synthetic bundle validation for Linux static CI checks.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
REQUIRED_ICNS_SLOTS: tuple[tuple[bytes, int], ...] = (
    (b"icp4", 16),
    (b"icp5", 32),
    (b"icp6", 64),
    (b"ic07", 128),
    (b"ic08", 256),
    (b"ic09", 512),
    (b"ic10", 1024),
)


def verify_icns(icns_path: Path) -> None:
    data = icns_path.read_bytes()
    if len(data) < 8 or data[:4] != b"icns":
        raise ValueError(f"{icns_path}: invalid icns magic")
    total_len = struct.unpack(">I", data[4:8])[0]
    if total_len != len(data):
        raise ValueError(f"{icns_path}: length mismatch ({total_len} != {len(data)})")
    pos = 8
    found: dict[bytes, tuple[int, int]] = {}
    while pos < len(data):
        ostype = data[pos : pos + 4]
        clen = struct.unpack(">I", data[pos + 4 : pos + 8])[0]
        if clen < 8 or pos + clen > len(data):
            raise ValueError(f"{icns_path}: invalid chunk length {clen}")
        payload = data[pos + 8 : pos + clen]
        if payload.startswith(PNG_SIGNATURE) and len(payload) >= 24:
            found[ostype] = struct.unpack(">II", payload[16:24])
        pos += clen
    for ostype, expected in REQUIRED_ICNS_SLOTS:
        if found.get(ostype) != (expected, expected):
            raise ValueError(
                f"{icns_path}: slot {ostype.decode('ascii')}={found.get(ostype)} != {(expected, expected)}"
            )


MACHO_MAGICS: set[bytes] = {
    b"\xcf\xfa\xed\xfe",  # MH_MAGIC_64 (little-endian)
    b"\xfe\xed\xfa\xcf",  # MH_CIGAM_64 (big-endian)
    b"\xca\xfe\xba\xbe",  # FAT_MAGIC
    b"\xbe\xba\xfe\xca",  # FAT_CIGAM
    b"\xca\xfe\xba\xbf",  # FAT_MAGIC_64
    b"\xbf\xba\xfe\xca",  # FAT_CIGAM_64
}


def verify_macho_magic(bin_path: Path, label: str) -> None:
    head = bin_path.read_bytes()[:4]
    if head not in MACHO_MAGICS:
        raise ValueError(f"{label} ({bin_path}) is not a Mach-O binary (magic={head!r})")


def verify_native_binary(
    bin_path: Path,
    label: str,
    expected_arch: str | None,
    require_extension_main: bool = False,
) -> None:
    file_out = subprocess.check_output(["file", str(bin_path)], text=True).strip()
    if "Mach-O" not in file_out or "executable" not in file_out or "shared library" in file_out:
        raise ValueError(f"{label} must be a Mach-O executable, got: {file_out!r}")

    lipo_out = subprocess.check_output(["lipo", "-archs", str(bin_path)], text=True).strip()
    archs = set(lipo_out.split())
    if expected_arch == "universal":
        if archs != {"arm64", "x86_64"}:
            raise ValueError(f"{label}: expected universal Mach-O (arm64 x86_64), got {lipo_out!r}")
    elif expected_arch:
        if expected_arch not in archs:
            raise ValueError(f"{label}: expected Mach-O arch {expected_arch!r}, got {lipo_out!r}")

    otool_out = subprocess.check_output(["otool", "-L", str(bin_path)], text=True)
    for dep in parse_otool_dependencies(otool_out):
        allowed = (
            dep.startswith("/System/Library/")
            or dep.startswith("/usr/lib/")
            or dep.startswith("@rpath/")
            or dep.startswith("@executable_path/")
        )
        if not allowed:
            raise ValueError(f"non-system dylib dependency leaked into {label}: {dep}")

    if require_extension_main:
        nm_out = subprocess.check_output(["nm", "-u", str(bin_path)], text=True)
        if "_NSExtensionMain" not in nm_out:
            raise ValueError(f"{label} does not reference _NSExtensionMain entry point")


DIRECT_APP_ALLOWED_ENTITLEMENTS: frozenset[str] = frozenset(
    {
        "com.apple.security.network.client",
        "com.apple.security.network.server",
    }
)

PROFILED_APP_ALLOWED_ENTITLEMENTS: frozenset[str] = DIRECT_APP_ALLOWED_ENTITLEMENTS | frozenset(
    {
        "com.apple.security.app-sandbox",
        "com.apple.security.files.user-selected.read-write",
        "com.apple.security.files.downloads.read-write",
        "com.apple.developer.associated-domains",
        "com.apple.security.application-groups",
    }
)

DIRECT_EXT_ALLOWED_ENTITLEMENTS: frozenset[str] = frozenset(
    {
        "com.apple.security.app-sandbox",
    }
)

PROFILED_EXT_ALLOWED_ENTITLEMENTS: frozenset[str] = DIRECT_EXT_ALLOWED_ENTITLEMENTS | frozenset(
    {
        "com.apple.security.application-groups",
    }
)

RESTRICTED_PROFILE_ENTITLEMENT_PREFIXES: tuple[str, ...] = (
    "com.apple.security.application-groups",
    "com.apple.developer.",
    "keychain-access-groups",
)


def verify_entitlements_profile_pairing(
    bundle_path: Path,
    entitlements: dict[str, object],
    label: str,
    allowed_unprofiled: frozenset[str] | None = None,
    allowed_profiled: frozenset[str] | None = None,
    required_true_entitlements: frozenset[str] = frozenset(),
) -> None:
    """Validate signed entitlements against an exact allowlist, required flags, and embedded provisioning profile."""
    for req_key in sorted(required_true_entitlements):
        if entitlements.get(req_key) is not True:
            raise ValueError(f"{label} missing required entitlement {req_key}=true")

    profile_path = bundle_path / "Contents" / "embedded.provisionprofile"
    has_profile = profile_path.is_file() and profile_path.stat().st_size > 0

    claimed_restricted = sorted(
        key
        for key in entitlements
        if any(key.startswith(prefix) for prefix in RESTRICTED_PROFILE_ENTITLEMENT_PREFIXES)
    )
    if claimed_restricted and not has_profile:
        raise ValueError(
            f"{label} claims profile-restricted entitlement(s) {claimed_restricted!r} "
            f"without non-empty {profile_path} (causes amfid SIGKILL on macOS)"
        )

    allowlist = allowed_profiled if has_profile else allowed_unprofiled
    if allowlist is not None:
        unexpected = sorted(key for key in entitlements if key not in allowlist)
        if unexpected:
            raise ValueError(
                f"{label} contains unexpected entitlement(s) {unexpected!r} "
                f"(allowed: {sorted(allowlist)!r}, has_profile={has_profile})"
            )


def read_codesign_entitlements(bundle_path: Path) -> dict[str, object]:
    proc = subprocess.run(
        ["codesign", "-d", "--entitlements", ":-", "--xml", str(bundle_path)],
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        out = proc.stdout.decode("utf-8", errors="replace").strip()
        detail = err or out or f"exit {proc.returncode}"
        raise ValueError(f"codesign failed to read entitlements for {bundle_path}: {detail}")
    raw = proc.stdout.strip()
    if not raw or b"<plist" not in raw:
        return {}
    xml_start = raw.index(b"<?xml") if b"<?xml" in raw else raw.index(b"<plist")
    parsed = plistlib.loads(raw[xml_start:])
    return parsed if isinstance(parsed, dict) else {}


def verify_bundle(
    app_bundle: Path,
    expected_version: str,
    expected_build: str,
    expected_arch: str | None = None,
    check_native: bool = False,
) -> None:
    contents = app_bundle / "Contents"
    info_plist_path = contents / "Info.plist"
    exe_path = contents / "MacOS" / "TotalDropMac"
    pkg_info_path = contents / "PkgInfo"
    icns_path = contents / "Resources" / "AppIcon.icns"
    xcstrings_path = contents / "Resources" / "Localizable.xcstrings"
    aasa_path = contents / "Resources" / "apple-app-site-association"
    ext_root = contents / "PlugIns" / "FinderShareExtension.appex"
    ext_contents = ext_root / "Contents"
    ext_plist_path = ext_contents / "Info.plist"
    ext_exe_path = ext_contents / "MacOS" / "FinderShareExtension"

    for req in (
        info_plist_path,
        exe_path,
        pkg_info_path,
        icns_path,
        xcstrings_path,
        aasa_path,
        ext_plist_path,
        ext_exe_path,
    ):
        if not req.is_file() or req.stat().st_size == 0:
            raise ValueError(f"missing or empty bundle component: {req}")

    if pkg_info_path.read_text(encoding="utf-8").strip() != "APPL????":
        raise ValueError("PkgInfo must contain APPL????")

    plist = plistlib.loads(info_plist_path.read_bytes())
    if plist.get("CFBundleIdentifier") != "app.totaldrop.mac":
        raise ValueError(f"unexpected CFBundleIdentifier: {plist.get('CFBundleIdentifier')!r}")
    if plist.get("CFBundleExecutable") != "TotalDropMac":
        raise ValueError(f"unexpected CFBundleExecutable: {plist.get('CFBundleExecutable')!r}")
    if plist.get("CFBundleShortVersionString") != expected_version:
        raise ValueError(
            f"CFBundleShortVersionString {plist.get('CFBundleShortVersionString')!r} != {expected_version!r}"
        )
    bundle_ver = str(plist.get("CFBundleVersion", ""))
    if bundle_ver != expected_build or not bundle_ver.isdigit():
        raise ValueError(f"CFBundleVersion must be numeric {expected_build!r}, got {bundle_ver!r}")
    if plist.get("CFBundleIconFile") != "AppIcon":
        raise ValueError(f"CFBundleIconFile must be 'AppIcon', got {plist.get('CFBundleIconFile')!r}")
    if plist.get("LSMinimumSystemVersion") != "15.0":
        raise ValueError(f"LSMinimumSystemVersion must be '15.0', got {plist.get('LSMinimumSystemVersion')!r}")
    if plist.get("LSFileQuarantineEnabled") is not True:
        raise ValueError("Info.plist must set LSFileQuarantineEnabled=true for macOS Gatekeeper quarantine")
    if not str(plist.get("NSLocalNetworkUsageDescription", "")).strip():
        raise ValueError("Info.plist missing NSLocalNetworkUsageDescription for macOS 15 LAN P2P")

    doc_types = plist.get("CFBundleDocumentTypes") or []
    doc_utis = {u for dt in doc_types for u in dt.get("LSItemContentTypes", [])}
    if "public.item" not in doc_utis:
        raise ValueError("Info.plist missing CFBundleDocumentTypes public.item for Dock drops")

    services = plist.get("NSServices") or []
    service_msgs = {s.get("NSMessage") for s in services if isinstance(s, dict)}
    if not {"sendFilesFromService", "sendTextFromService"}.issubset(service_msgs):
        raise ValueError(f"Info.plist missing required NSServices handlers, found {service_msgs!r}")

    url_types = plist.get("CFBundleURLTypes") or []
    schemes = [s for ut in url_types for s in ut.get("CFBundleURLSchemes", [])]
    if "totaldrop" not in schemes:
        raise ValueError("Info.plist missing totaldrop:// URL scheme")

    ext_plist = plistlib.loads(ext_plist_path.read_bytes())
    if ext_plist.get("CFBundleIdentifier") != "app.totaldrop.mac.FinderShareExtension":
        raise ValueError(f"unexpected extension bundle ID: {ext_plist.get('CFBundleIdentifier')!r}")
    ext_exe_name = ext_plist.get("CFBundleExecutable")
    if ext_exe_name != "FinderShareExtension" or str(ext_exe_name).endswith(".dylib"):
        raise ValueError(
            f"extension CFBundleExecutable must be 'FinderShareExtension' (not a dylib), got {ext_exe_name!r}"
        )
    if ext_plist.get("CFBundlePackageType") != "XPC!":
        raise ValueError(f"unexpected extension CFBundlePackageType: {ext_plist.get('CFBundlePackageType')!r}")
    ext_exe_path = ext_contents / "MacOS" / str(ext_exe_name)
    if not ext_exe_path.is_file() or ext_exe_path.stat().st_size == 0:
        raise ValueError(f"missing or empty extension executable: {ext_exe_path}")
    if ext_plist.get("CFBundleShortVersionString") != expected_version:
        raise ValueError("extension CFBundleShortVersionString mismatch")
    if str(ext_plist.get("CFBundleVersion", "")) != expected_build:
        raise ValueError("extension CFBundleVersion mismatch")
    ns_ext = ext_plist.get("NSExtension") or {}
    if ns_ext.get("NSExtensionPointIdentifier") != "com.apple.share-services":
        raise ValueError("extension missing com.apple.share-services point identifier")
    if ns_ext.get("NSExtensionPrincipalClass") != "TotalDropShareViewController":
        raise ValueError(
            f"unexpected NSExtensionPrincipalClass: {ns_ext.get('NSExtensionPrincipalClass')!r}"
        )
    act_rule = (ns_ext.get("NSExtensionAttributes") or {}).get("NSExtensionActivationRule") or {}
    if act_rule.get("NSExtensionActivationSupportsText") is not True:
        raise ValueError("FinderShareExtension missing NSExtensionActivationSupportsText=true")

    verify_macho_magic(exe_path, "TotalDropMac")
    verify_macho_magic(ext_exe_path, "FinderShareExtension")
    verify_icns(icns_path)

    parity_script = Path(__file__).resolve().parent / "check-xcstrings-parity.py"
    parity_proc = subprocess.run(
        [sys.executable, str(parity_script), "--check", "--xcstrings", str(xcstrings_path)],
        capture_output=True,
        text=True,
    )
    if parity_proc.returncode != 0:
        detail = (parity_proc.stderr or parity_proc.stdout).strip()
        raise ValueError(f"Localizable.xcstrings failed full 35-locale parity check: {detail}")

    aasa = json.loads(aasa_path.read_text(encoding="utf-8"))
    app_ids = aasa.get("applinks", {}).get("details", [{}])[0].get("appIDs", [])
    if not any(aid.endswith(".app.totaldrop.mac") for aid in app_ids):
        raise ValueError("apple-app-site-association missing app.totaldrop.mac")

    if check_native:
        verify_native_binary(exe_path, "TotalDropMac", expected_arch, require_extension_main=False)
        verify_native_binary(
            ext_exe_path,
            "FinderShareExtension",
            expected_arch,
            require_extension_main=True,
        )

        subprocess.run(
            ["codesign", "--verify", "--strict", "--verbose=2", str(ext_root)],
            check=True,
        )
        subprocess.run(
            ["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app_bundle)],
            check=True,
        )

        verify_entitlements_profile_pairing(
            app_bundle,
            read_codesign_entitlements(app_bundle),
            "TotalDrop.app",
            allowed_unprofiled=DIRECT_APP_ALLOWED_ENTITLEMENTS,
            allowed_profiled=PROFILED_APP_ALLOWED_ENTITLEMENTS,
        )
        verify_entitlements_profile_pairing(
            ext_root,
            read_codesign_entitlements(ext_root),
            "FinderShareExtension.appex",
            allowed_unprofiled=DIRECT_EXT_ALLOWED_ENTITLEMENTS,
            allowed_profiled=PROFILED_EXT_ALLOWED_ENTITLEMENTS,
            required_true_entitlements=frozenset({"com.apple.security.app-sandbox"}),
        )


def parse_otool_dependencies(otool_output: str) -> list[str]:
    """Extract dylib paths from single-arch or universal (fat) `otool -L` output."""
    deps: list[str] = []
    for raw_line in otool_output.splitlines():
        if not raw_line or not raw_line[0].isspace():
            # Header lines like `<path>:` or `<path> (architecture x86_64):` are unindented.
            continue
        dep = raw_line.strip().split(" ", 1)[0]
        if dep:
            deps.append(dep)
    return deps


def verify_sha256_entry(file_path: Path, sums_path: Path | None) -> None:
    if sums_path is None:
        return
    actual_sha = hashlib.sha256(file_path.read_bytes()).hexdigest()
    lines = sums_path.read_text(encoding="utf-8").splitlines()
    matched = False
    for line in lines:
        parts = line.strip().split()
        if len(parts) >= 2 and Path(parts[-1].lstrip("*")).name == file_path.name:
            if parts[0].lower() != actual_sha:
                raise ValueError(f"SHA256SUMS mismatch for {file_path.name}")
            matched = True
    if not matched:
        raise ValueError(f"SHA256SUMS missing entry for {file_path.name}")


def verify_dmg(dmg_path: Path, sums_path: Path | None, check_native: bool = False) -> None:
    if not dmg_path.is_file() or dmg_path.stat().st_size == 0:
        raise ValueError(f"missing or empty DMG: {dmg_path}")
    verify_sha256_entry(dmg_path, sums_path)
    if check_native and shutil.which("hdiutil"):
        subprocess.run(["hdiutil", "verify", str(dmg_path)], check=True, stdout=subprocess.DEVNULL)


def verify_pkg(pkg_path: Path, sums_path: Path | None, check_native: bool = False) -> None:
    if not pkg_path.is_file() or pkg_path.stat().st_size < 4:
        raise ValueError(f"missing or empty PKG: {pkg_path}")
    header = pkg_path.read_bytes()[:4]
    if header != b"xar!":
        raise ValueError(f"{pkg_path}: invalid macOS flat .pkg magic {header!r} (expected b'xar!')")
    verify_sha256_entry(pkg_path, sums_path)
    if check_native and shutil.which("xar"):
        toc = subprocess.check_output(["xar", "-tf", str(pkg_path)], text=True).splitlines()
        if "Distribution" not in toc:
            raise ValueError(f"{pkg_path}: XAR archive missing Distribution manifest (entries={toc!r})")
        if not any(entry.endswith(".pkg") or ".pkg/" in entry for entry in toc):
            raise ValueError(f"{pkg_path}: XAR archive missing component package payload")


def run_self_test() -> None:
    repo = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        app = tmp_path / "TotalDrop.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "Resources").mkdir(parents=True)
        ext_root = app / "Contents" / "PlugIns" / "FinderShareExtension.appex"
        ext_macos_dir = ext_root / "Contents" / "MacOS"
        ext_macos_dir.mkdir(parents=True)
        (app / "Contents" / "MacOS" / "TotalDropMac").write_bytes(b"\xcf\xfa\xed\xfe\x00" * 16)
        ext_bin = ext_macos_dir / "FinderShareExtension"
        ext_bin.write_bytes(b"\xcf\xfa\xed\xfe\x00" * 16)
        (app / "Contents" / "PkgInfo").write_text("APPL????\n", encoding="utf-8")

        for src, dst in (
            ("target-arm64/Info.plist", app / "Contents" / "Info.plist"),
            (
                "target-arm64/FinderShareExtension-Info.plist",
                ext_root / "Contents" / "Info.plist",
            ),
        ):
            raw = (repo / src).read_text(encoding="utf-8")
            dst.write_text(
                raw.replace("@VERSION@", "0.3.0-beta.6").replace("@BUILD_NUMBER@", "6"),
                encoding="utf-8",
            )

        shutil.copyfile(
            repo / "ui-swiftui-macos/Resources/AppIcon.icns",
            app / "Contents" / "Resources" / "AppIcon.icns",
        )
        shutil.copyfile(
            repo / "ui-swiftui-macos/Resources/Localizable.xcstrings",
            app / "Contents" / "Resources" / "Localizable.xcstrings",
        )
        shutil.copyfile(
            repo / "ui-swiftui-macos/apple-app-site-association",
            app / "Contents" / "Resources" / "apple-app-site-association",
        )
        verify_bundle(app, "0.3.0-beta.6", "6", check_native=False)

        # Entitlement / provisioning-profile pairing self-tests:
        # 1. Direct Developer ID entitlements need no embedded.provisionprofile.
        direct_app_ent = plistlib.loads((repo / "target-arm64/entitlements-direct.plist").read_bytes())
        direct_ext_ent = plistlib.loads(
            (repo / "target-arm64/FinderShareExtension-entitlements.plist").read_bytes()
        )
        verify_entitlements_profile_pairing(
            app,
            direct_app_ent,
            "TotalDrop.app",
            allowed_unprofiled=DIRECT_APP_ALLOWED_ENTITLEMENTS,
            allowed_profiled=PROFILED_APP_ALLOWED_ENTITLEMENTS,
        )
        verify_entitlements_profile_pairing(
            ext_root,
            direct_ext_ent,
            "FinderShareExtension.appex",
            allowed_unprofiled=DIRECT_EXT_ALLOWED_ENTITLEMENTS,
            allowed_profiled=PROFILED_EXT_ALLOWED_ENTITLEMENTS,
            required_true_entitlements=frozenset({"com.apple.security.app-sandbox"}),
        )

        # 1b. Extension without app-sandbox=true MUST fail.
        try:
            verify_entitlements_profile_pairing(
                ext_root,
                {},
                "FinderShareExtension.appex",
                allowed_unprofiled=DIRECT_EXT_ALLOWED_ENTITLEMENTS,
                allowed_profiled=PROFILED_EXT_ALLOWED_ENTITLEMENTS,
                required_true_entitlements=frozenset({"com.apple.security.app-sandbox"}),
            )
        except ValueError:
            pass
        else:
            raise AssertionError("expected FinderShareExtension without app-sandbox=true to fail")

        # 1c. Unexpected com.apple.developer.* entitlement MUST fail even without matching legacy prefixes.
        try:
            verify_entitlements_profile_pairing(
                app,
                {"com.apple.developer.icloud-services": ["CloudKit"]},
                "TotalDrop.app",
                allowed_unprofiled=DIRECT_APP_ALLOWED_ENTITLEMENTS,
                allowed_profiled=PROFILED_APP_ALLOWED_ENTITLEMENTS,
            )
        except ValueError:
            pass
        else:
            raise AssertionError("expected unprofiled com.apple.developer.icloud-services to fail")

        # 1d. Non-zero codesign exit MUST raise instead of silently returning {}.
        import os

        fake_bin = Path(tmp) / "fake-bin"
        fake_bin.mkdir()
        fake_codesign = fake_bin / "codesign"
        fake_codesign.write_text("#!/bin/sh\necho 'synthetic codesign error' >&2\nexit 1\n", encoding="utf-8")
        fake_codesign.chmod(0o755)
        old_path = os.environ.get("PATH", "")
        os.environ["PATH"] = f"{fake_bin}:{old_path}"
        try:
            try:
                read_codesign_entitlements(app)
            except ValueError as exc:
                if "synthetic codesign error" not in str(exc):
                    raise AssertionError(f"unexpected codesign error message: {exc}") from exc
            else:
                raise AssertionError("expected non-zero codesign exit to raise ValueError")
        finally:
            os.environ["PATH"] = old_path

        # 2. Opt-in App Group entitlements WITHOUT Contents/embedded.provisionprofile MUST fail.
        sandbox_app_ent = plistlib.loads((repo / "target-arm64/entitlements.plist").read_bytes())
        sandbox_ext_ent = plistlib.loads(
            (repo / "target-arm64/FinderShareExtension.entitlements.plist").read_bytes()
        )
        for target_bundle, ent_dict, label, allow_u, allow_p, req in (
            (
                app,
                sandbox_app_ent,
                "TotalDrop.app",
                DIRECT_APP_ALLOWED_ENTITLEMENTS,
                PROFILED_APP_ALLOWED_ENTITLEMENTS,
                frozenset(),
            ),
            (
                ext_root,
                sandbox_ext_ent,
                "FinderShareExtension.appex",
                DIRECT_EXT_ALLOWED_ENTITLEMENTS,
                PROFILED_EXT_ALLOWED_ENTITLEMENTS,
                frozenset({"com.apple.security.app-sandbox"}),
            ),
        ):
            try:
                verify_entitlements_profile_pairing(
                    target_bundle,
                    ent_dict,
                    label,
                    allowed_unprofiled=allow_u,
                    allowed_profiled=allow_p,
                    required_true_entitlements=req,
                )
            except ValueError:
                pass
            else:
                raise AssertionError(
                    f"expected {label} with application-groups and no embedded.provisionprofile to fail"
                )
            profile_file = target_bundle / "Contents" / "embedded.provisionprofile"
            profile_file.write_bytes(b"synthetic-profile-bytes")
            verify_entitlements_profile_pairing(
                target_bundle,
                ent_dict,
                label,
                allowed_unprofiled=allow_u,
                allowed_profiled=allow_p,
                required_true_entitlements=req,
            )
            profile_file.unlink()

        # Negative test: empty extension MacOS directory must be rejected.
        ext_bin.unlink()
        try:
            verify_bundle(app, "0.3.0-beta.6", "6", check_native=False)
        except ValueError:
            pass
        else:
            raise AssertionError("expected missing FinderShareExtension executable to fail")
        ext_bin.write_bytes(b"\xcf\xfa\xed\xfe\x00" * 16)

        # Negative test: dylib declared as extension CFBundleExecutable must be rejected.
        ext_plist_file = ext_root / "Contents" / "Info.plist"
        orig_ext_plist = ext_plist_file.read_text(encoding="utf-8")
        ext_plist_file.write_text(
            orig_ext_plist.replace(
                "<string>FinderShareExtension</string>",
                "<string>libFinderShareExtension.dylib</string>",
                1,
            ),
            encoding="utf-8",
        )
        try:
            verify_bundle(app, "0.3.0-beta.6", "6", check_native=False)
        except ValueError:
            pass
        else:
            raise AssertionError("expected dylib extension CFBundleExecutable to fail")
        ext_plist_file.write_text(orig_ext_plist, encoding="utf-8")

        # Positive & negative tests for flat XAR .pkg header and SHA256SUMS.
        valid_pkg = tmp_path / "TotalDrop-0.3.0-beta.6-arm64.pkg"
        valid_pkg.write_bytes(b"xar!\x00\x1c\x00\x01" + b"\x00" * 32)
        sums = tmp_path / "SHA256SUMS"
        sums.write_text(
            f"{hashlib.sha256(valid_pkg.read_bytes()).hexdigest()}  {valid_pkg.name}\n",
            encoding="utf-8",
        )
        verify_pkg(valid_pkg, sums, check_native=False)

        fake_gzip_pkg = tmp_path / "fake.pkg"
        fake_gzip_pkg.write_bytes(b"\x1f\x8b\x08\x00" + b"\x00" * 16)
        try:
            verify_pkg(fake_gzip_pkg, None, check_native=False)
        except ValueError:
            pass
        else:
            raise AssertionError("expected gzip archive masquerading as .pkg to fail")

        # Negative test: non-numeric CFBundleVersion must be rejected.
        bad_plist = app / "Contents" / "Info.plist"
        bad_plist.write_text(
            bad_plist.read_text(encoding="utf-8").replace("<string>6</string>", "<string>0.3.0-beta.6</string>"),
            encoding="utf-8",
        )
        try:
            verify_bundle(app, "0.3.0-beta.6", "6", check_native=False)
        except ValueError:
            pass
        else:
            raise AssertionError("expected non-numeric CFBundleVersion to fail")

        # Regression test: multi-architecture (fat) `otool -L` output contains unindented slice headers.
        fat_otool = (
            "dist/universal/TotalDrop.app/Contents/MacOS/TotalDropMac (architecture arm64):\n"
            "\t/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit (compatibility version 45.0.0)\n"
            "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n"
            "dist/universal/TotalDrop.app/Contents/MacOS/TotalDropMac (architecture x86_64):\n"
            "\t/System/Library/Frameworks/Security.framework/Versions/A/Security (compatibility version 1.0.0)\n"
        )
        parsed = parse_otool_dependencies(fat_otool)
        assert parsed == [
            "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit",
            "/usr/lib/libSystem.B.dylib",
            "/System/Library/Frameworks/Security.framework/Versions/A/Security",
        ], f"unexpected parsed otool deps: {parsed!r}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="Run synthetic bundle verification self-test")
    parser.add_argument("--app", type=Path, help="Path to assembled TotalDrop.app")
    parser.add_argument("--version", default="0.3.0-beta.6")
    parser.add_argument("--build-number", default="6")
    parser.add_argument("--arch", choices=("arm64", "x86_64", "universal"), default=None)
    parser.add_argument("--check-native", action="store_true", help="Run macOS lipo, otool, hdiutil, xar, and codesign checks")
    parser.add_argument("--dmg", type=Path, default=None, help="Optional .dmg path to verify")
    parser.add_argument("--pkg", type=Path, default=None, help="Optional .pkg path to verify")
    parser.add_argument("--sha256sums", type=Path, default=None, help="Optional SHA256SUMS file")
    args = parser.parse_args()

    if args.self_test:
        run_self_test()
        print("verify-macos-bundle self-test OK")
        return 0

    if not args.app and not args.dmg and not args.pkg:
        parser.error("at least one of --app, --dmg, --pkg, or --self-test is required")

    if args.app is not None:
        verify_bundle(
            args.app,
            expected_version=args.version,
            expected_build=args.build_number,
            expected_arch=args.arch,
            check_native=args.check_native,
        )
    if args.dmg is not None:
        verify_dmg(args.dmg, args.sha256sums, check_native=args.check_native)
    if args.pkg is not None:
        verify_pkg(args.pkg, args.sha256sums, check_native=args.check_native)

    target = args.app or args.pkg or args.dmg
    print(f"macOS artifact verified OK: {target} (v{args.version} build {args.build_number})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
