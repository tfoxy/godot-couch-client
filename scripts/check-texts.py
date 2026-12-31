#!/usr/bin/env python3
"""Validate a flat, 14-language text catalogue against its English source."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import sys

# CLDR cardinal forms, including 'other' even where integer counts never use it.
ONE_OTHER = {"one", "other"}
FORMS = {
    "en": ONE_OTHER, "de": ONE_OTHER, "tr": ONE_OTHER,
    "es-419": ONE_OTHER | {"many"}, "es-ES": ONE_OTHER | {"many"},
    "fr": ONE_OTHER | {"many"}, "it": ONE_OTHER | {"many"},
    "pt-BR": ONE_OTHER | {"many"},
    "pl": ONE_OTHER | {"few", "many"}, "ru": ONE_OTHER | {"few", "many"},
    "zh-Hans": {"other"}, "ja": {"other"}, "ko": {"other"}, "th": {"other"},
}
CATEGORIES = {"zero", "one", "two", "few", "many", "other"}
PLACEHOLDER = re.compile(r"\{([^{}]+)\}")


def read(path):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(f"duplicate key {key}")
            result[key] = value
        return result

    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)
    if not isinstance(data, dict) or not data:
        raise ValueError("expected a nonempty flat object")
    for key, value in data.items():
        if not re.fullmatch(r"[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)*", key) or not isinstance(value, str) or not value.strip():
            raise ValueError(f"{key}: expected nonblank text")
        if any(not re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_]*", token) for token in PLACEHOLDER.findall(value)):
            raise ValueError(f"{key}: invalid placeholder name")
        if any(char in PLACEHOLDER.sub("", value) for char in "{}"):
            raise ValueError(f"{key}: unmatched placeholder brace")
    return data


def split_key(key):
    root, _, suffix = key.rpartition(".")
    return (root, suffix) if suffix in CATEGORIES else (key, "")


def validate(folder, english_only=False):
    errors = []
    paths = {path.stem: path for path in folder.glob("*.json")}
    required = {"en"} if english_only else FORMS.keys()
    for tag in sorted(required - paths.keys()):
        errors.append(f"missing catalogue {tag}")
    for tag in sorted(paths.keys() - FORMS.keys()):
        errors.append(f"unexpected catalogue {tag}")
    catalogs = {}
    for tag in sorted(FORMS.keys() & paths.keys()):
        try:
            catalogs[tag] = read(paths[tag])
        except (OSError, ValueError) as exc:
            errors.append(f"{tag}: {exc}")
    if "en" not in catalogs:
        return errors
    english = catalogs["en"]
    groups = {}
    for key in english:
        root, suffix = split_key(key)
        groups.setdefault(root, set()).add(suffix)
    for root, suffixes in groups.items():
        if suffixes not in ({""}, FORMS["en"]):
            errors.append(f"en: invalid number forms for {root}: {sorted(suffixes)}")
    for tag, catalog in catalogs.items():
        expected = {}
        for root, suffixes in groups.items():
            if suffixes == {""}:
                expected[root] = english[root]
            elif root + ".other" in english:
                for form in FORMS[tag]:
                    key = root + "." + form
                    expected[key] = english.get(key, english[root + ".other"])
        for key in sorted(expected.keys() - catalog.keys()):
            errors.append(f"{tag}: missing key {key}")
        for key in sorted(catalog.keys() - expected.keys()):
            errors.append(f"{tag}: unused key {key}")
        for key in sorted(expected.keys() & catalog.keys()):
            if Counter(PLACEHOLDER.findall(expected[key])) != Counter(PLACEHOLDER.findall(catalog[key])):
                errors.append(f"{tag}: different placeholders in {key}")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--english-only", action="store_true", help="Allow the catalogue before its translations are written")
    args = parser.parse_args()
    errors = validate(args.folder, args.english_only)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"{args.folder}: {len(list(args.folder.glob('*.json')))} catalogues, keys, placeholders and number forms match")
    return 0


if __name__ == "__main__":
    sys.exit(main())
