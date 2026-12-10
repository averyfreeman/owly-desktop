from __future__ import annotations

import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / "scripts" / "prepare-backend-sidecar.sh"


class PrepareBackendSidecarTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp_dir.name)
        self.desktop_root = self.root / "desktop"
        self.script_dir = self.desktop_root / "scripts"
        self.script_dir.mkdir(parents=True)
        shutil.copy2(SCRIPT_PATH, self.script_dir / SCRIPT_PATH.name)
        (self.desktop_root / "backend-version.txt").write_text("0.3.4\n")
        self.backend_root = self.root / "backend"
        self.backend_root.mkdir()
        (self.backend_root / "Cargo.toml").write_text("[package]\nname='gloamy'\n")
        self.bin_dir = self.root / "bin"
        self.bin_dir.mkdir()
        self.cargo_args_log = self.root / "cargo-args.txt"
        self.curl_log = self.root / "curl-called"
        self.write_command(
            "cargo",
            """#!/bin/sh
printf '%s\\n' "$@" > "$CARGO_ARGS_LOG"
manifest=''
target=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest-path) shift; manifest="$1" ;;
    --target) shift; target="$1" ;;
  esac
  shift
done
binary="${manifest%/Cargo.toml}/target/$target/release/gloamy"
mkdir -p "$(dirname "$binary")"
cat > "$binary" <<'EOF'
#!/bin/sh
printf 'gloamy 0.3.4\\n'
EOF
chmod +x "$binary"
""",
        )
        self.write_command(
            "curl",
            """#!/bin/sh
touch "$CURL_LOG"
echo 'release download should not happen' >&2
exit 23
""",
        )

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    def write_command(self, name: str, contents: str) -> None:
        path = self.bin_dir / name
        path.write_text(contents)
        path.chmod(0o755)

    def test_default_build_uses_pinned_local_backend_without_optional_features(self) -> None:
        env = os.environ.copy()
        env.update(
            {
                "PATH": f"{self.bin_dir}{os.pathsep}{env['PATH']}",
                "GLOAMY_BACKEND_PATH": str(self.backend_root),
                "CARGO_ARGS_LOG": str(self.cargo_args_log),
                "CURL_LOG": str(self.curl_log),
            }
        )

        result = subprocess.run(
            ["bash", str(self.script_dir / SCRIPT_PATH.name)],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        cargo_args = self.cargo_args_log.read_text().splitlines()
        self.assertIn("--no-default-features", cargo_args)
        self.assertNotIn("--features", cargo_args)
        self.assertEqual(
            (self.desktop_root / "src-tauri" / "resources" / "gloamy").read_text(),
            "#!/bin/sh\nprintf 'gloamy 0.3.4\\n'\n",
        )
        self.assertFalse(self.curl_log.exists(), "default sidecar setup downloaded a release asset")


if __name__ == "__main__":
    unittest.main()
