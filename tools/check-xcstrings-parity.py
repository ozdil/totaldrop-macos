#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""Standalone 35-language Apple String Catalog (`Localizable.xcstrings`) parity
verifier for totaldrop-macos (ADR 0008).

Self-contained in totaldrop-macos so GitHub Actions CI verifies:
  1. All 35 canonical ARB catalogs + `pt`/`zh` base fallbacks + `l10n/status.json`
     invariants (matching `totaldrop-core/tools/l10n_codegen.py`):
       - No duplicate JSON keys or malformed ARB values
       - No forbidden control/Bidi characters or injected HTML/XML markup
       - Exact ICU placeholder parity and literal critical placeholder retention
       - Zero overlap between `cliYes` and `noWords`
       - Critical security strings gated to English until a locale is reviewed
  2. Exact byte-for-byte parity between `l10n/` and
     `ui-swiftui-macos/Resources/Localizable.xcstrings` (all 176 keys x 35 locales).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import unicodedata
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
TEMPLATE_LOCALE = "en"

CANONICAL_LOCALES: tuple[tuple[str, str], ...] = (
    ("ar", "العربية"),
    ("bn", "বাংলা"),
    ("cs", "Čeština"),
    ("da", "Dansk"),
    ("de", "Deutsch"),
    ("el", "Ελληνικά"),
    ("en", "English"),
    ("es", "Español"),
    ("fa", "فارسی"),
    ("fi", "Suomi"),
    ("fr", "Français"),
    ("he", "עברית"),
    ("hi", "हिन्दी"),
    ("hu", "Magyar"),
    ("id", "Bahasa Indonesia"),
    ("it", "Italiano"),
    ("ja", "日本語"),
    ("ko", "한국어"),
    ("ms", "Bahasa Melayu"),
    ("nb", "Norsk bokmål"),
    ("nl", "Nederlands"),
    ("pl", "Polski"),
    ("pt-BR", "Português (Brasil)"),
    ("pt-PT", "Português (Portugal)"),
    ("ro", "Română"),
    ("ru", "Русский"),
    ("sv", "Svenska"),
    ("sw", "Kiswahili"),
    ("th", "ไทย"),
    ("tr", "Türkçe"),
    ("uk", "Українська"),
    ("ur", "اردو"),
    ("vi", "Tiếng Việt"),
    ("zh-Hans", "简体中文"),
    ("zh-Hant", "繁體中文"),
)

CANONICAL_TAGS: tuple[str, ...] = tuple(tag for tag, _ in CANONICAL_LOCALES)
RTL_LOCALES: frozenset[str] = frozenset({"ar", "fa", "he", "ur"})
BASE_FALLBACK_LOCALES: tuple[str, ...] = ("pt", "zh")
ENGLISH_NO_WORDS: frozenset[str] = frozenset({"n", "no", "not"})
CRITICAL_PLACEHOLDERS: frozenset[str] = frozenset({"code", "words", "folder", "name"})
MARKUP_RE = re.compile(r"<[A-Za-z/!]")


def is_forbidden_char(ch: str) -> bool:
    if ch in ("\n", "\u200C", "\u200D", "\u200E", "\u200F"):
        return False
    cp = ord(ch)
    if 0xFDD0 <= cp <= 0xFDEF or (cp & 0xFFFE) == 0xFFFE:
        return True
    return unicodedata.category(ch) in ("Cc", "Cf", "Zl", "Zp")


def _find_matching_brace(text: str, open_idx: int) -> int:
    depth = 0
    for i in range(open_idx, len(text)):
        ch = text[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def extract_placeholders(message: str) -> set[str]:
    found: set[str] = set()
    n = len(message)
    i = 0
    while i < n:
        if message[i] == "{":
            close_idx = _find_matching_brace(message, i)
            if close_idx == -1:
                break
            inner = message[i + 1 : close_idx]
            parts = inner.split(",", 2)
            ident = parts[0].strip()
            if ident and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", ident):
                found.add(ident)
            if len(parts) == 3 and parts[1].strip() in (
                "plural",
                "select",
                "selectordinal",
            ):
                body = parts[2]
                bi = 0
                bn = len(body)
                while bi < bn:
                    sub_open = body.find("{", bi)
                    if sub_open == -1:
                        break
                    sub_close = _find_matching_brace(body, sub_open)
                    if sub_close == -1:
                        break
                    found |= extract_placeholders(body[sub_open + 1 : sub_close])
                    bi = sub_close + 1
            i = close_idx + 1
            continue
        i += 1
    return found


def parse_json_no_duplicates(raw_text: str, label: str) -> dict[str, Any]:
    def hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        out: dict[str, Any] = {}
        for k, v in pairs:
            if k in out:
                raise ValueError(f"{label}: duplicate JSON key `{k}`")
            out[k] = v
        return out

    parsed = json.loads(raw_text, object_pairs_hook=hook)
    if not isinstance(parsed, dict):
        raise ValueError(f"{label}: top-level JSON value must be an object")
    return parsed


def arb_filename_for_locale(domain: str, tag: str) -> str:
    return f"{domain}_{tag.replace('-', '_')}.arb"


class CatalogBundle:
    def __init__(
        self,
        status: dict[str, Any],
        app_catalogs: dict[str, dict[str, str]],
        app_meta: dict[str, dict[str, Any]],
        cli_catalogs: dict[str, dict[str, str]],
    ) -> None:
        self.status = status
        self.app_catalogs = app_catalogs
        self.app_meta = app_meta
        self.cli_catalogs = cli_catalogs
        self.critical_keys: set[str] = set(status.get("critical", []))
        self.languages_meta: dict[str, dict[str, Any]] = status.get("languages", {})

    def is_reviewed(self, tag: str) -> bool:
        if tag == TEMPLATE_LOCALE:
            return True
        return bool(self.languages_meta.get(tag, {}).get("reviewed", False))

    def draft_keys(self, tag: str) -> set[str]:
        if tag == TEMPLATE_LOCALE:
            return set()
        return set(self.languages_meta.get(tag, {}).get("draft", []))

    def effective_app_strings(self, tag: str) -> dict[str, str]:
        en_map = self.app_catalogs[TEMPLATE_LOCALE]
        if tag == TEMPLATE_LOCALE:
            return dict(sorted(en_map.items()))
        loc_map = self.app_catalogs[tag]
        base_tag = tag.split("-", 1)[0] if "-" in tag else None
        base_map = self.app_catalogs.get(base_tag, {}) if base_tag else {}
        reviewed = self.is_reviewed(tag)
        drafts = self.draft_keys(tag)

        resolved: dict[str, str] = {}
        for key in sorted(en_map):
            if key in self.critical_keys and (not reviewed or key in drafts):
                resolved[key] = en_map[key]
            elif key in loc_map:
                resolved[key] = loc_map[key]
            elif key in base_map:
                resolved[key] = base_map[key]
            else:
                resolved[key] = en_map[key]
        return resolved


def load_and_validate(l10n_dir: Path) -> tuple[CatalogBundle | None, list[str]]:
    errors: list[str] = []
    status_path = l10n_dir / "status.json"
    if not status_path.is_file():
        return None, [f"missing status file: {status_path}"]

    try:
        status = parse_json_no_duplicates(
            status_path.read_text(encoding="utf-8"), "status.json"
        )
    except Exception as exc:  # noqa: BLE001
        return None, [f"invalid status.json: {exc}"]

    critical_list = status.get("critical")
    languages_meta = status.get("languages")
    if not isinstance(critical_list, list) or not all(
        isinstance(k, str) for k in critical_list
    ):
        errors.append("status.json: `critical` must be a list of strings")
        critical_list = []
    if not isinstance(languages_meta, dict):
        errors.append("status.json: `languages` must be a JSON object")
        languages_meta = {}

    expected_all_locales = list(CANONICAL_TAGS) + list(BASE_FALLBACK_LOCALES)
    domain_maps: dict[str, dict[str, dict[str, str]]] = {"app": {}, "cli": {}}
    app_template_meta: dict[str, dict[str, Any]] = {}

    for domain in ("app", "cli"):
        domain_dir = l10n_dir / domain
        if not domain_dir.is_dir():
            errors.append(f"missing domain directory: {domain_dir}")
            continue
        for tag in expected_all_locales:
            arb_path = domain_dir / arb_filename_for_locale(domain, tag)
            if not arb_path.is_file():
                errors.append(f"missing ARB catalog: {arb_path}")
                continue
            try:
                obj = parse_json_no_duplicates(
                    arb_path.read_text(encoding="utf-8"), f"{domain}/{arb_path.name}"
                )
            except Exception as exc:  # noqa: BLE001
                errors.append(str(exc))
                continue

            declared_locale = str(obj.get("@@locale", "")).replace("_", "-")
            if declared_locale != tag:
                errors.append(
                    f"{domain}/{arb_path.name}: @@locale `{declared_locale}` != `{tag}`"
                )

            messages: dict[str, str] = {}
            for key, val in obj.items():
                if key.startswith("@"):
                    if (
                        domain == "app"
                        and tag == TEMPLATE_LOCALE
                        and key != "@@locale"
                        and isinstance(val, dict)
                    ):
                        app_template_meta[key[1:]] = val
                    continue
                if not isinstance(val, str):
                    errors.append(
                        f"{domain}/{tag} `{key}`: value must be string, got {type(val).__name__}"
                    )
                    continue
                messages[key] = val
            domain_maps[domain][tag] = messages

    for tag in expected_all_locales:
        if tag == TEMPLATE_LOCALE:
            continue
        if tag not in languages_meta:
            errors.append(f"status.json: missing language entry `{tag}`")
            continue
        entry = languages_meta[tag]
        if not isinstance(entry.get("reviewed"), bool):
            errors.append(f"status.json `{tag}`: `reviewed` must be a boolean")
        if not isinstance(entry.get("draft"), list):
            errors.append(f"status.json `{tag}`: `draft` must be a list")
        no_words_raw = entry.get("noWords", "")
        if not isinstance(no_words_raw, str) or not no_words_raw.strip():
            errors.append(f"status.json `{tag}`: `noWords` must be a non-empty string")
        else:
            no_tokens = {
                w.strip().casefold() for w in no_words_raw.split("|") if w.strip()
            } | ENGLISH_NO_WORDS
            cli_yes_raw = domain_maps["cli"].get(tag, {}).get("cliYes", "")
            yes_tokens = {
                w.strip().casefold() for w in cli_yes_raw.split("|") if w.strip()
            }
            overlap = sorted(no_tokens & yes_tokens)
            if overlap:
                errors.append(
                    f"cli/{tag} `cliYes`: overlaps with `noWords`: {', '.join(overlap)}"
                )

    for domain in ("app", "cli"):
        template = domain_maps[domain].get(TEMPLATE_LOCALE)
        if not template:
            errors.append(f"{domain}: missing `{TEMPLATE_LOCALE}` template catalog")
            continue
        template_placeholders = {
            k: extract_placeholders(v) for k, v in template.items()
        }
        for tag, msg_map in sorted(domain_maps[domain].items()):
            for key, text in sorted(msg_map.items()):
                if key not in template:
                    errors.append(f"{domain}/{tag} `{key}`: unknown key not in template")
                    continue
                for ch in text:
                    if is_forbidden_char(ch):
                        errors.append(
                            f"{domain}/{tag} `{key}`: forbidden control/bidi char U+{ord(ch):04X}"
                        )
                        break
                if MARKUP_RE.search(text) and not MARKUP_RE.search(template[key]):
                    errors.append(
                        f"{domain}/{tag} `{key}`: unexpected HTML/XML markup tag"
                    )
                expected_ph = template_placeholders[key]
                actual_ph = extract_placeholders(text)
                if actual_ph != expected_ph:
                    errors.append(
                        f"{domain}/{tag} `{key}`: placeholder mismatch "
                        f"(expected {sorted(expected_ph)}, got {sorted(actual_ph)})"
                    )
                for crit_ph in CRITICAL_PLACEHOLDERS & expected_ph:
                    token = f"{{{crit_ph}}}"
                    expected_count = template[key].count(token)
                    actual_count = text.count(token)
                    if actual_count != expected_count:
                        errors.append(
                            f"{domain}/{tag} `{key}`: critical placeholder `{token}` count mismatch "
                            f"(expected {expected_count}, got {actual_count})"
                        )

    all_en_keys = set(domain_maps["app"].get(TEMPLATE_LOCALE, {})) | set(
        domain_maps["cli"].get(TEMPLATE_LOCALE, {})
    )
    for crit_key in critical_list:
        if crit_key not in all_en_keys:
            errors.append(
                f"status.json: critical key `{crit_key}` missing from English templates"
            )

    if errors:
        return None, errors

    return (
        CatalogBundle(
            status=status,
            app_catalogs=domain_maps["app"],
            app_meta=app_template_meta,
            cli_catalogs=domain_maps["cli"],
        ),
        [],
    )


def render_apple_xcstrings(bundle: CatalogBundle) -> str:
    en_strings = bundle.app_catalogs[TEMPLATE_LOCALE]
    effective_by_tag = {
        tag: bundle.effective_app_strings(tag) for tag in CANONICAL_TAGS
    }
    strings_obj: dict[str, Any] = {}
    for key in sorted(en_strings):
        entry: dict[str, Any] = {}
        desc = bundle.app_meta.get(key, {}).get("description")
        if isinstance(desc, str) and desc.strip():
            entry["comment"] = desc.strip()
        entry["extractionState"] = "manual"
        localizations: dict[str, Any] = {}
        for tag in CANONICAL_TAGS:
            reviewed = bundle.is_reviewed(tag)
            drafts = bundle.draft_keys(tag)
            is_gated_critical = key in bundle.critical_keys and (
                not reviewed or key in drafts
            )
            state = (
                "translated"
                if (reviewed or is_gated_critical)
                else "needs_review"
            )
            localizations[tag] = {
                "stringUnit": {
                    "state": state,
                    "value": effective_by_tag[tag][key],
                }
            }
        entry["localizations"] = localizations
        strings_obj[key] = entry

    payload = {
        "sourceLanguage": TEMPLATE_LOCALE,
        "strings": strings_obj,
        "version": "1.0",
    }
    return json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify or regenerate 35-language Localizable.xcstrings parity."
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Validate ARB catalogs, critical security gates, and exact xcstrings parity.",
    )
    parser.add_argument(
        "--write",
        action="store_true",
        help="Regenerate ui-swiftui-macos/Resources/Localizable.xcstrings deterministically.",
    )
    parser.add_argument(
        "--l10n-dir",
        type=Path,
        default=REPO_ROOT / "l10n",
        help="Path to the l10n directory.",
    )
    parser.add_argument(
        "--xcstrings",
        type=Path,
        default=REPO_ROOT / "ui-swiftui-macos" / "Resources" / "Localizable.xcstrings",
        help="Path to Localizable.xcstrings.",
    )
    args = parser.parse_args(argv)
    if not args.check and not args.write:
        args.check = True

    bundle, errors = load_and_validate(args.l10n_dir)
    if errors or bundle is None:
        for err in errors:
            print(f"error: {err}", file=sys.stderr)
        return 1

    expected_text = render_apple_xcstrings(bundle)
    if args.write:
        args.xcstrings.parent.mkdir(parents=True, exist_ok=True)
        args.xcstrings.write_text(expected_text, encoding="utf-8")
        try:
            display_path = args.xcstrings.relative_to(REPO_ROOT)
        except ValueError:
            display_path = args.xcstrings
        print(f"wrote {display_path}")

    if args.check:
        if not args.xcstrings.is_file():
            print(f"error: missing {args.xcstrings}", file=sys.stderr)
            return 1
        actual_text = args.xcstrings.read_text(encoding="utf-8")
        if actual_text != expected_text:
            print(
                f"error: {args.xcstrings} drifted from l10n/ ARB catalogs; "
                "run `python3 tools/check-xcstrings-parity.py --write`.",
                file=sys.stderr,
            )
            return 1
        en_keys = len(bundle.app_catalogs[TEMPLATE_LOCALE])
        print(
            f"xcstrings parity OK: {len(CANONICAL_TAGS)} canonical locales "
            f"({len(RTL_LOCALES)} RTL), {en_keys} keys, "
            f"{len(bundle.critical_keys)} critical security gates, byte-exact match."
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
