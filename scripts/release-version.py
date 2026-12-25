#!/usr/bin/env python3
"""Prints the version to release. Fails when the files that state it disagree, or do not match the tag given."""
import json
import plistlib
import sys
import tomllib
from pathlib import Path

root = Path(__file__).resolve().parent.parent
tauri = root / "desktop/src-tauri"
lock = json.loads((root / "desktop/package-lock.json").read_text())
crates = tomllib.loads((tauri / "Cargo.lock").read_text())["package"]
versions = {
    "Resources/Info.plist": plistlib.loads((root / "Resources/Info.plist").read_bytes())["CFBundleShortVersionString"],
    "desktop/package.json": json.loads((root / "desktop/package.json").read_text())["version"],
    "desktop/package-lock.json": lock["version"],
    "desktop/package-lock.json (packages)": lock["packages"][""]["version"],
    "desktop/src-tauri/tauri.conf.json": json.loads((tauri / "tauri.conf.json").read_text())["version"],
    "desktop/src-tauri/Cargo.toml": tomllib.loads((tauri / "Cargo.toml").read_text())["package"]["version"],
    "desktop/src-tauri/Cargo.lock": next(crate["version"] for crate in crates if crate["name"] == "docdazi"),
}
if len(sys.argv) > 1:
    versions["tag"] = sys.argv[1].removeprefix("v")
if len(set(versions.values())) != 1:
    sys.exit("Versions differ:\n" + "\n".join(f"  {version}  {file}" for file, version in versions.items()))
print(versions["Resources/Info.plist"])
