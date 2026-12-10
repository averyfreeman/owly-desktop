from __future__ import annotations

import importlib.util
import pathlib
import tempfile
import unittest
from unittest import mock


REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / "scripts" / "package_macos_dmg.py"
SPEC = importlib.util.spec_from_file_location("package_macos_dmg", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
package_macos_dmg = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(package_macos_dmg)


class PackageMacosDmgTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp_dir.name)
        self.app_bundle = self.root / "Gloamy.app"
        contents = self.app_bundle / "Contents"
        contents.mkdir(parents=True)
        (contents / "Info.plist").write_text("test app bundle")
        self.dmg_path = self.root / "bundle" / "Gloamy_0.1.2_aarch64.dmg"

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    def test_packages_app_and_applications_link_without_finder_automation(self) -> None:
        def create_disk_image(command: list[str], check: bool) -> None:
            self.assertTrue(check)
            self.assertEqual(command[0], "hdiutil")
            self.assertEqual(command[1], "create")
            self.assertIn("-ov", command)
            self.assertIn("-format", command)
            self.assertEqual(command[command.index("-format") + 1], "UDZO")
            source_dir = pathlib.Path(command[command.index("-srcfolder") + 1])
            self.assertTrue((source_dir / "Gloamy.app" / "Contents" / "Info.plist").is_file())
            self.assertEqual((source_dir / "Applications").resolve(), pathlib.Path("/Applications"))
            self.assertNotEqual(source_dir, self.app_bundle.parent)
            self.dmg_path.write_bytes(b"test disk image")

        with mock.patch.object(package_macos_dmg.subprocess, "run", side_effect=create_disk_image) as run:
            package_macos_dmg.package_dmg(self.app_bundle, self.dmg_path, "Gloamy")

        run.assert_called_once()
        self.assertEqual(self.dmg_path.read_bytes(), b"test disk image")

    def test_rejects_missing_app_bundle_before_running_hdiutil(self) -> None:
        missing_bundle = self.root / "Missing.app"

        with mock.patch.object(package_macos_dmg.subprocess, "run") as run:
            with self.assertRaises(FileNotFoundError):
                package_macos_dmg.package_dmg(missing_bundle, self.dmg_path, "Gloamy")

        run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
