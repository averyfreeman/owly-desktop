#!/usr/bin/env python3
"""Verify that the archived UI and bundled daemon use compatible API contracts."""
import json
import re
import subprocess
import sys
from pathlib import Path


def api_band(version):
    match = re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", version)
    if not match:
        raise ValueError(f"Invalid API version: {version}")
    return match.group(1, 2)


def main(ui_path, desktop_path, daemon_path):
    ui = json.loads(Path(ui_path).read_text())
    desktop = json.loads(Path(desktop_path).read_text())
    daemon = json.loads(subprocess.check_output([daemon_path, "openapi"], timeout=15))
    ui_version = ui["info"]["version"]
    daemon_version = daemon["info"]["version"]
    desktop_version = desktop["info"]["version"]
    if api_band(ui_version) != api_band(daemon_version):
        raise ValueError(f"UI expects gateway API {'.'.join(api_band(ui_version))}.x, but the sidecar reports {daemon_version}")
    if api_band(desktop_version) != api_band(daemon_version):
        raise ValueError(f"Desktop contract declares API {desktop_version}, but the sidecar reports {daemon_version}")
    # A locally supplied patch build may report a different patch version.
    # Compare the contract itself so incompatible shape changes never ship silently.
    daemon["info"]["version"] = desktop_version
    if daemon != desktop:
        raise ValueError("Sidecar OpenAPI differs from the desktop contract snapshot")
    print(f"UI API {ui_version}, bundled daemon API {daemon_version}")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
