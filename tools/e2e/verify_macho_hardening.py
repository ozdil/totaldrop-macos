#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""Tier-5 Mach-O 64-bit and Universal Fat binary hardening verifier for macOS.

Parses Mach-O binary headers directly in pure Python (zero external dependencies)
so both Linux static self-tests and macOS 15 native CI verify:
  - Genuine `MH_EXECUTE` filetype on `TotalDropMac` and `FinderShareExtension`
  - Expected CPU slices (`arm64`, `x86_64`, or Universal `arm64 + x86_64`)
  - `MH_PIE` (ASLR) enabled and `MH_ALLOW_STACK_EXECUTION` disabled
  - `LC_BUILD_VERSION` targets `PLATFORM_MACOS` with minimum OS >= 15.0.0
  - `LC_LOAD_DYLIB` dependencies restricted strictly to Apple system libraries,
    `@rpath/`, or `@executable_path/`
"""

from __future__ import annotations

import argparse
import struct
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF

CPU_TYPE_X86_64 = 0x01000007
CPU_TYPE_ARM64 = 0x0100000C
CPU_NAMES = {
    CPU_TYPE_X86_64: "x86_64",
    CPU_TYPE_ARM64: "arm64",
}

MH_EXECUTE = 0x2
MH_ALLOW_STACK_EXECUTION = 0x00020000
MH_PIE = 0x00200000

LC_LOAD_DYLIB = 0x0C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001F
LC_BUILD_VERSION = 0x32
PLATFORM_MACOS = 1

ALLOWED_DYLIB_PREFIXES = (
    "/System/Library/",
    "/usr/lib/",
    "@rpath/",
    "@executable_path/",
)


@dataclass(frozen=True)
class SliceAudit:
    arch: str
    filetype: int
    flags: int
    min_macos: tuple[int, int, int] | None
    dylibs: tuple[str, ...]


def decode_version(packed: int) -> tuple[int, int, int]:
    return ((packed >> 16) & 0xFFFF, (packed >> 8) & 0xFF, packed & 0xFF)


def parse_macho_slice(buf: bytes, offset: int, size: int) -> SliceAudit:
    if size < 32 or offset + size > len(buf):
        raise ValueError(f"truncated Mach-O slice at offset={offset} size={size}")
    magic, cputype, _cpusub, filetype, ncmds, sizeofcmds, flags, _res = struct.unpack_from(
        "<IIIIIIII", buf, offset
    )
    if magic != MH_MAGIC_64:
        raise ValueError(f"expected MH_MAGIC_64 (0x{MH_MAGIC_64:x}), got 0x{magic:x}")

    arch = CPU_NAMES.get(cputype)
    if arch is None:
        raise ValueError(f"unsupported Mach-O CPU type: 0x{cputype:x}")

    cmd_pos = offset + 32
    cmd_end = cmd_pos + sizeofcmds
    if cmd_end > offset + size:
        raise ValueError("Mach-O load commands extend past slice bounds")

    min_macos: tuple[int, int, int] | None = None
    dylibs: list[str] = []

    for _ in range(ncmds):
        if cmd_pos + 8 > cmd_end:
            raise ValueError("truncated Mach-O load command header")
        cmd, cmdsize = struct.unpack_from("<II", buf, cmd_pos)
        if cmdsize < 8 or cmd_pos + cmdsize > cmd_end:
            raise ValueError(f"invalid Mach-O load command size {cmdsize}")

        if cmd == LC_BUILD_VERSION and cmdsize >= 24:
            platform, minos, _sdk, _ntools = struct.unpack_from("<IIII", buf, cmd_pos + 8)
            if platform == PLATFORM_MACOS:
                min_macos = decode_version(minos)
        elif cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB) and cmdsize >= 24:
            (name_off,) = struct.unpack_from("<I", buf, cmd_pos + 8)
            if name_off < cmdsize:
                raw_slice = buf[cmd_pos + name_off : cmd_pos + cmdsize]
                nul = raw_slice.find(b"\x00")
                name_bytes = raw_slice if nul < 0 else raw_slice[:nul]
                dylibs.append(name_bytes.decode("utf-8", errors="replace"))

        cmd_pos += cmdsize

    return SliceAudit(
        arch=arch,
        filetype=filetype,
        flags=flags,
        min_macos=min_macos,
        dylibs=tuple(dylibs),
    )


def inspect_macho_binary(path: Path) -> list[SliceAudit]:
    data = path.read_bytes()
    if len(data) < 32:
        raise ValueError(f"{path}: file too small to be a Mach-O binary ({len(data)} bytes)")

    be_magic = struct.unpack_from(">I", data, 0)[0]
    le_magic = struct.unpack_from("<I", data, 0)[0]

    if be_magic == FAT_MAGIC:
        (nfat,) = struct.unpack_from(">I", data, 4)
        slices: list[SliceAudit] = []
        pos = 8
        for _ in range(nfat):
            _cpu, _sub, off, size, _align = struct.unpack_from(">IIIII", data, pos)
            pos += 20
            slices.append(parse_macho_slice(data, off, size))
        return slices

    if be_magic == FAT_MAGIC_64:
        (nfat,) = struct.unpack_from(">I", data, 4)
        slices = []
        pos = 8
        for _ in range(nfat):
            _cpu, _sub, off, size, _align, _res = struct.unpack_from(">IIQQII", data, pos)
            pos += 32
            slices.append(parse_macho_slice(data, off, size))
        return slices

    if le_magic == MH_MAGIC_64:
        return [parse_macho_slice(data, 0, len(data))]

    raise ValueError(f"{path}: unrecognized Mach-O magic (be=0x{be_magic:08x}, le=0x{le_magic:08x})")


def verify_binary(
    path: Path,
    expected_arch: str | None = None,
    min_major: int = 15,
) -> list[SliceAudit]:
    slices = inspect_macho_binary(path)
    if not slices:
        raise ValueError(f"{path}: zero Mach-O slices found")

    found_archs = {s.arch for s in slices}
    if expected_arch == "universal":
        if found_archs != {"arm64", "x86_64"}:
            raise ValueError(f"{path}: expected universal (arm64+x86_64), got {sorted(found_archs)}")
    elif expected_arch:
        if found_archs != {expected_arch}:
            raise ValueError(f"{path}: expected single arch {expected_arch!r}, got {sorted(found_archs)}")

    for s in slices:
        if s.filetype != MH_EXECUTE:
            raise ValueError(f"{path} [{s.arch}]: filetype={s.filetype} != MH_EXECUTE ({MH_EXECUTE})")
        if (s.flags & MH_PIE) == 0:
            raise ValueError(f"{path} [{s.arch}]: MH_PIE (ASLR) flag is missing (flags=0x{s.flags:x})")
        if (s.flags & MH_ALLOW_STACK_EXECUTION) != 0:
            raise ValueError(f"{path} [{s.arch}]: forbidden MH_ALLOW_STACK_EXECUTION flag is set")
        if s.min_macos is None or s.min_macos[0] < min_major:
            raise ValueError(
                f"{path} [{s.arch}]: LC_BUILD_VERSION min macOS={s.min_macos!r} < {min_major}.0.0"
            )
        for dep in s.dylibs:
            if not any(dep.startswith(prefix) for prefix in ALLOWED_DYLIB_PREFIXES):
                raise ValueError(f"{path} [{s.arch}]: non-system dylib dependency leaked: {dep}")

    return slices


def build_synthetic_macho(
    cputype: int,
    filetype: int = MH_EXECUTE,
    flags: int = MH_PIE,
    min_major: int = 15,
    dylib: str = "/usr/lib/libSystem.B.dylib",
) -> bytes:
    lc_build = struct.pack("<IIIIII", LC_BUILD_VERSION, 24, PLATFORM_MACOS, min_major << 16, min_major << 16, 0)
    raw_name = dylib.encode("utf-8") + b"\x00"
    pad = (8 - (len(raw_name) % 8)) % 8
    dylib_cmdsize = 24 + len(raw_name) + pad
    lc_dylib = struct.pack("<IIIIII", LC_LOAD_DYLIB, dylib_cmdsize, 24, 0, 0x10000, 0x10000) + raw_name + (b"\x00" * pad)
    cmds = lc_build + lc_dylib
    hdr = struct.pack("<IIIIIIII", MH_MAGIC_64, cputype, 0, filetype, 2, len(cmds), flags, 0)
    return hdr + cmds


def run_self_test() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)

        # 1. Valid arm64 MH_EXECUTE + MH_PIE + macOS 15.0 + /usr/lib/libSystem.B.dylib
        arm_bin = tmp_path / "arm64_ok"
        arm_bytes = build_synthetic_macho(CPU_TYPE_ARM64)
        arm_bin.write_bytes(arm_bytes)
        verify_binary(arm_bin, expected_arch="arm64")

        # 2. Valid Universal Fat binary combining arm64 + x86_64
        x86_bytes = build_synthetic_macho(CPU_TYPE_X86_64)
        off_arm = 48
        off_x86 = off_arm + len(arm_bytes)
        fat = (
            struct.pack(">II", FAT_MAGIC, 2)
            + struct.pack(">IIIII", CPU_TYPE_ARM64, 0, off_arm, len(arm_bytes), 3)
            + struct.pack(">IIIII", CPU_TYPE_X86_64, 0, off_x86, len(x86_bytes), 3)
            + arm_bytes
            + x86_bytes
        )
        fat_bin = tmp_path / "universal_ok"
        fat_bin.write_bytes(fat)
        verify_binary(fat_bin, expected_arch="universal")

        # 3. Negative: non-PIE must fail
        no_pie = tmp_path / "no_pie"
        no_pie.write_bytes(build_synthetic_macho(CPU_TYPE_ARM64, flags=0))
        try:
            verify_binary(no_pie, expected_arch="arm64")
        except ValueError:
            pass
        else:
            raise AssertionError("expected non-PIE binary to fail")

        # 4. Negative: executable stack must fail
        exec_stack = tmp_path / "exec_stack"
        exec_stack.write_bytes(build_synthetic_macho(CPU_TYPE_ARM64, flags=MH_PIE | MH_ALLOW_STACK_EXECUTION))
        try:
            verify_binary(exec_stack, expected_arch="arm64")
        except ValueError:
            pass
        else:
            raise AssertionError("expected MH_ALLOW_STACK_EXECUTION binary to fail")

        # 5. Negative: leaked Homebrew/non-system dylib must fail
        bad_dylib = tmp_path / "bad_dylib"
        bad_dylib.write_bytes(build_synthetic_macho(CPU_TYPE_ARM64, dylib="/opt/homebrew/lib/libssl.3.dylib"))
        try:
            verify_binary(bad_dylib, expected_arch="arm64")
        except ValueError:
            pass
        else:
            raise AssertionError("expected non-system dylib binary to fail")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="Run synthetic Mach-O hardening self-tests")
    parser.add_argument("--binary", type=Path, help="Path to Mach-O binary to audit")
    parser.add_argument("--arch", choices=("arm64", "x86_64", "universal"), default=None)
    parser.add_argument("--min-macos", type=int, default=15)
    args = parser.parse_args()

    if args.self_test:
        run_self_test()
        print("verify_macho_hardening self-test OK")
        return 0

    if not args.binary:
        parser.error("--binary or --self-test is required")

    slices = verify_binary(args.binary, expected_arch=args.arch, min_major=args.min_macos)
    summary = ", ".join(
        f"{s.arch}(PIE,min={s.min_macos[0]}.{s.min_macos[1]},dylibs={len(s.dylibs)})"
        for s in slices
    )
    print(f"Mach-O hardening OK: {args.binary} -> {summary}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
