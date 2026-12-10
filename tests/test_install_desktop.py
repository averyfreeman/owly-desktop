from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock


REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / "scripts" / "install_desktop.py"
SPEC = importlib.util.spec_from_file_location("install_desktop", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
install_desktop = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(install_desktop)


class InstallDesktopTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp_dir.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.xdg_data = self.root / "xdg"
        self.app_bundle = self.root / "build" / "Gloamy.app"
        self.release_bin = self.root / "build" / "gloamy-desktop"
        self.desktop_template = self.root / "org.averyfreeman.gloamy.desktop"
        self.release_bin.parent.mkdir(parents=True)
        self.release_bin.write_text("linux desktop executable\n")
        self.desktop_template.write_text("[Desktop Entry]\nExec=gloamy-desktop\n")

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    def make_app(self, marker: str) -> None:
        contents = self.app_bundle / "Contents"
        contents.mkdir(parents=True, exist_ok=True)
        (contents / "Info.plist").write_text(marker)

    def run_installer(self, platform_name: str, *arguments: str, machine: str = "arm64") -> tuple[int, str, str]:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with (
            mock.patch.object(install_desktop.sys, "platform", platform_name),
            mock.patch("platform.machine", return_value=machine),
            mock.patch("pathlib.Path.home", return_value=self.home),
            mock.patch.object(install_desktop, "RELEASE_BIN", self.release_bin),
            mock.patch.object(install_desktop, "DESKTOP_TEMPLATE", self.desktop_template),
            mock.patch.object(install_desktop, "ICON_MAP", {}),
            mock.patch.object(install_desktop, "APP_BUNDLE", self.app_bundle, create=True),
            mock.patch.object(install_desktop.sys, "argv", [str(SCRIPT_PATH), *arguments]),
            mock.patch.dict(os.environ, {"XDG_DATA_HOME": str(self.xdg_data)}),
            mock.patch("shutil.which", return_value=None),
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
        ):
            result = install_desktop.main()
        return result, stdout.getvalue(), stderr.getvalue()

    def test_macos_installs_app_bundle_under_user_applications(self) -> None:
        self.make_app("version 1")

        result, _, _ = self.run_installer("darwin")

        installed = self.home / "Applications" / "Gloamy.app" / "Contents" / "Info.plist"
        self.assertEqual(result, 0)
        self.assertTrue(installed.is_file(), "the macOS installer did not copy the app bundle")
        self.assertEqual(installed.read_text(), "version 1")

    def test_macos_preserves_existing_app_without_force(self) -> None:
        self.make_app("new version")
        installed = self.home / "Applications" / "Gloamy.app" / "Contents"
        installed.mkdir(parents=True)
        (installed / "Info.plist").write_text("existing version")

        result, output, _ = self.run_installer("darwin")

        self.assertEqual(result, 0)
        self.assertEqual((installed / "Info.plist").read_text(), "existing version")
        self.assertIn("Keeping existing app", output)

    def test_macos_force_replaces_existing_app_bundle(self) -> None:
        self.make_app("new version")
        installed = self.home / "Applications" / "Gloamy.app" / "Contents"
        installed.mkdir(parents=True)
        (installed / "Info.plist").write_text("existing version")

        result, _, _ = self.run_installer("darwin", "--force")

        self.assertEqual(result, 0)
        self.assertEqual((installed / "Info.plist").read_text(), "new version")

    def test_macos_reports_missing_app_bundle(self) -> None:
        result, _, error = self.run_installer("darwin")

        self.assertEqual(result, 1)
        self.assertIn("Built macOS app bundle not found", error)

    def test_macos_rejects_unsupported_intel_host(self) -> None:
        self.make_app("version 1")

        result, _, error = self.run_installer("darwin", machine="x86_64")

        self.assertEqual(result, 1)
        self.assertIn("Apple Silicon", error)

    def test_linux_still_installs_binary_and_desktop_entry(self) -> None:
        result, output, _ = self.run_installer("linux")

        installed_bin = self.home / ".local" / "bin" / "gloamy-desktop"
        desktop_entry = self.xdg_data / "applications" / "org.averyfreeman.gloamy.desktop"
        self.assertEqual(result, 0)
        self.assertEqual(installed_bin.read_text(), "linux desktop executable\n")
        self.assertIn(f"Exec={installed_bin}", desktop_entry.read_text())
        self.assertIn("Installed binary", output)


if __name__ == "__main__":
    unittest.main()
