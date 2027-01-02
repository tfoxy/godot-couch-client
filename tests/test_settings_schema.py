"""Run the shared settings vectors against the Python validator."""
import json
from pathlib import Path
import sys


REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "tools"))
from settings_schema import valid_presets, valid_settings


def cases():
    vectors = REPO / "docs/vectors"
    for name, schema in json.loads((vectors / "settings.json").read_text()).items():
        yield f"format-2/{name}", valid_settings(schema, 2) == (name == "valid")
    for name, vector in json.loads((vectors / "settings-3.json").read_text()).items():
        settings_ok = valid_settings(vector["settings"], 3) == vector["validSettings"]
        presets_ok = valid_presets(vector["presets"], vector["settings"]) == vector["validPresets"]
        yield f"format-3/{name}", settings_ok and presets_ok


def main():
    passed = failed = 0
    for name, ok in cases():
        print(f"{'PASS' if ok else 'FAIL'}  Python {name}")
        passed += int(ok)
        failed += int(not ok)
    print(f"Python settings vectors: {passed} passed, {failed} failed, 0 skipped")
    return int(failed != 0)


if __name__ == "__main__":
    sys.exit(main())
