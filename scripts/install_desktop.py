#!/usr/bin/env python3
"""Install gloamy-desktop binary, hicolor icons, and XDG .desktop launcher."""

from __future__ import annotations

import argparse
import os
import pathlib
import platform
import shutil
import subprocess
import sys
import tempfile
import uuid

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
RELEASE_BIN = REPO_ROOT / "src-tauri" / "target" / "release" / "gloamy-desktop"
APP_BUNDLE = REPO_ROOT / "src-tauri" / "target" / "release" / "bundle" / "macos" / "Gloamy.app"
DESKTOP_TEMPLATE = REPO_ROOT / "packaging" / "linux" / "org.averyfreeman.gloamy.desktop"
ICONS_DIR = REPO_ROOT / "src-tauri" / "icons"

ICON_MAP = {
    "32x32": ICONS_DIR / "32x32.png",
    "128x128": ICONS_DIR / "128x128.png",
    "256x256": ICONS_DIR / "128x128@2x.png",
}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--force",
        action="store_true",
        help="Replace an existing installed app or desktop entry",
    )
    args = parser.parse_args()

    home = pathlib.Path.home()
    if sys.platform == "darwin":
        machine = platform.machine().lower()
        if machine not in {"arm64", "aarch64"}:
            print(
                f"[ERROR] macOS installation supports Apple Silicon only; found {machine}.",
                file=sys.stderr,
            )
            return 1
        return install_macos_app(APP_BUNDLE, home, args.force)

    if sys.platform != "linux":
        print(
            f"[ERROR] Unsupported platform: {sys.platform}. Supported platforms are Linux and Apple Silicon macOS.",
            file=sys.stderr,
        )
        return 1

    return install_linux(home, args.force)


def install_macos_app(app_bundle: pathlib.Path, home: pathlib.Path, force: bool) -> int:
    if not app_bundle.is_dir():
        print(
            f"[ERROR] Built macOS app bundle not found at {app_bundle}. Run `pnpm exec tauri build --bundles app --ci` first, then package the DMG with `python3 scripts/package_macos_dmg.py`.",
            file=sys.stderr,
        )
        return 1

    applications_dir = home / "Applications"
    target_app = applications_dir / app_bundle.name
    applications_dir.mkdir(parents=True, exist_ok=True)
    if target_app.exists() and not force:
        print(f"Keeping existing app: {target_app}")
        return 0

    backup_app: pathlib.Path | None = None
    try:
        with tempfile.TemporaryDirectory(prefix=".gloamy-install-", dir=applications_dir) as staging_dir:
            staged_app = pathlib.Path(staging_dir) / app_bundle.name
            shutil.copytree(app_bundle, staged_app, symlinks=True)
            if target_app.exists():
                backup_app = applications_dir / f".{app_bundle.name}.backup-{uuid.uuid4().hex}"
                target_app.rename(backup_app)
            try:
                staged_app.rename(target_app)
            except OSError:
                if backup_app is not None and backup_app.exists() and not target_app.exists():
                    backup_app.rename(target_app)
                    backup_app = None
                raise
    except OSError as error:
        print(f"[ERROR] Could not install macOS app bundle: {error}", file=sys.stderr)
        return 1

    if backup_app is not None:
        if backup_app.is_dir() and not backup_app.is_symlink():
            shutil.rmtree(backup_app)
        else:
            backup_app.unlink()
    print(f"Installed app: {target_app}")
    return 0


def install_linux(home: pathlib.Path, force: bool) -> int:
    local_bin = home / ".local" / "bin"
    apps_dir = pathlib.Path(os.environ.get("XDG_DATA_HOME", home / ".local" / "share")) / "applications"
    icons_base = pathlib.Path(os.environ.get("XDG_DATA_HOME", home / ".local" / "share")) / "icons" / "hicolor"

    if not RELEASE_BIN.is_file():
        print(
            f"[ERROR] Built binary not found at {RELEASE_BIN}. Run `pnpm tauri:build --no-bundle` first.",
            file=sys.stderr,
        )
        return 1

    local_bin.mkdir(parents=True, exist_ok=True)
    target_bin = local_bin / "gloamy-desktop"
    shutil.copy2(RELEASE_BIN, target_bin)
    target_bin.chmod(0o755)
    print(f"Installed binary: {target_bin}")

    for size, src_icon in ICON_MAP.items():
        if src_icon.is_file():
            dest_dir = icons_base / size / "apps"
            dest_dir.mkdir(parents=True, exist_ok=True)
            dest_icon = dest_dir / "org.averyfreeman.gloamy.png"
            shutil.copy2(src_icon, dest_icon)
            print(f"Installed icon ({size}): {dest_icon}")

    apps_dir.mkdir(parents=True, exist_ok=True)
    target_desktop = apps_dir / "org.averyfreeman.gloamy.desktop"
    if target_desktop.exists() and not force:
        print(f"Keeping existing desktop entry: {target_desktop}")
    else:
        content = DESKTOP_TEMPLATE.read_text().replace(
            "Exec=gloamy-desktop", f"Exec={target_bin}"
        )
        target_desktop.write_text(content)
        target_desktop.chmod(0o644)
        print(f"Installed desktop entry: {target_desktop}")

    for tool, tool_args in (
        ("update-desktop-database", [str(apps_dir)]),
        ("gtk-update-icon-cache", ["-f", "-t", str(icons_base)]),
    ):
        exe = shutil.which(tool)
        if exe:
            subprocess.run([exe, *tool_args], check=False)

    return 0


if __name__ == "__main__":
    sys.exit(main())
