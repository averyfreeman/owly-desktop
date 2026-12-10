#!/usr/bin/env python3
"""Create a drag-and-drop DMG for the locally built macOS app bundle."""

from __future__ import annotations

import json
import pathlib
import platform
import shutil
import subprocess
import sys
import tempfile


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
MACOS_BUNDLE_DIR = REPO_ROOT / "src-tauri" / "target" / "release" / "bundle" / "macos"
DMG_DIR = REPO_ROOT / "src-tauri" / "target" / "release" / "bundle" / "dmg"
TAURI_CONFIG = REPO_ROOT / "src-tauri" / "tauri.conf.json"


def package_dmg(app_bundle: pathlib.Path, dmg_path: pathlib.Path, product_name: str) -> None:
    if not app_bundle.is_dir():
        raise FileNotFoundError(f"Built macOS app bundle not found at {app_bundle}")

    dmg_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".gloamy-dmg-", dir=dmg_path.parent) as temp_dir:
        source_dir = pathlib.Path(temp_dir) / "image"
        source_dir.mkdir()
        shutil.copytree(app_bundle, source_dir / app_bundle.name, symlinks=True)
        (source_dir / "Applications").symlink_to("/Applications", target_is_directory=True)

        subprocess.run(
            [
                "hdiutil",
                "create",
                "-ov",
                "-volname",
                product_name,
                "-srcfolder",
                str(source_dir),
                "-fs",
                "HFS+",
                "-format",
                "UDZO",
                str(dmg_path),
            ],
            check=True,
        )


def main() -> int:
    if sys.platform != "darwin":
        print("[ERROR] DMG packaging is available on macOS only.", file=sys.stderr)
        return 1

    machine = platform.machine().lower()
    if machine not in {"arm64", "aarch64"}:
        print(
            f"[ERROR] DMG packaging supports Apple Silicon only; found {machine}.",
            file=sys.stderr,
        )
        return 1

    try:
        config = json.loads(TAURI_CONFIG.read_text())
        product_name = config["productName"]
        version = config["version"]
        app_bundle = MACOS_BUNDLE_DIR / f"{product_name}.app"
        dmg_path = DMG_DIR / f"{product_name}_{version}_aarch64.dmg"
        package_dmg(app_bundle, dmg_path, product_name)
    except (KeyError, OSError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        print(f"[ERROR] Could not create macOS DMG: {error}", file=sys.stderr)
        return 1

    print(f"Created DMG: {dmg_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
