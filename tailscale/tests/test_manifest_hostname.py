"""Regression test for the Tailscale hostname setting in tailscale/manifest.json.

The app makes the hostname from the printer's name only when the field asks for it: type
"hostname", defaultFrom "printer-name" and defaultSuffix "-printer" turn a printer called unU1 into
unu1-printer. The fixed default stays for an app too old to know those keys. This fails if an edit
drops one of them and the setting goes back to the same fixed name on every printer.

Run: python3 tests/test_manifest_hostname.py
"""
import json
from pathlib import Path

MANIFEST = Path(__file__).resolve().parent.parent / "manifest.json"


def hostname_field() -> dict:
    config = json.loads(MANIFEST.read_text(encoding="utf-8"))["config"]
    return next(field for field in config if field["key"] == "TS_HOSTNAME")


def main() -> None:
    field = hostname_field()

    assert field["type"] == "hostname", f"TS_HOSTNAME type is {field['type']!r}, not 'hostname'"
    assert field.get("defaultFrom") == "printer-name", "TS_HOSTNAME does not start from the printer's name"
    assert field.get("defaultSuffix") == "-printer", "TS_HOSTNAME does not add '-printer' to the name"
    assert field.get("default") == "bespok3d-printer", "TS_HOSTNAME lost the default older apps show"

    print("tailscale hostname manifest test passed.")


if __name__ == "__main__":
    main()
