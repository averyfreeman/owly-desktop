#!/usr/bin/env python3
"""Exercise an actual validation .app and its bundled daemon in an isolated workspace."""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import subprocess
import tempfile
import time
from urllib.request import Request, urlopen

VALIDATION_ID = "com.gloamy.desktop.validation"


def control(path, operation):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(2)
        client.connect(str(path))
        client.sendall(json.dumps({"op": operation}).encode() + b"\n")
        client.shutdown(socket.SHUT_WR)
        with client.makefile() as result:
            return json.load(result)


def wait_ready(sock, process, url):
    deadline = time.monotonic() + 50
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("Application or daemon exited before readiness.")
        try:
            status = control(sock, "status")
            if status.get("ready"):
                if status.get("api_base_url") != url:
                    raise RuntimeError("Daemon advertised an unexpected address.")
                return status
        except (FileNotFoundError, ConnectionRefusedError, TimeoutError, json.JSONDecodeError):
            pass
        time.sleep(0.1)
    raise TimeoutError("The isolated daemon did not become ready.")


def call(url, path, *, method="GET", token=None, code=None, payload=None):
    headers = {}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if code:
        headers["X-Pairing-Code"] = code
    body = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(payload).encode()
    with urlopen(Request(url + path, data=body, headers=headers, method=method), timeout=10) as response:
        return json.load(response)


@contextmanager
def launch(command, env, logfile):
    with logfile.open("ab") as log, subprocess.Popen(command, env=env, stdout=log, stderr=log) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


def pair_daemon(sock, url):
    pair = control(sock, "request_pairing_code")
    assert pair["ok"] and pair["code"]
    return call(url, "/pair", method="POST", code=pair["code"])["token"]


def installed_app_ids(catalog):
    ids = sorted({app for package in catalog for app in package["apps"]})
    script = (
        'ObjC.import("AppKit"); const ids = ' + json.dumps(ids) + '; '
        'ids.filter(id => !$.NSWorkspace.sharedWorkspace.'
        'URLForApplicationWithBundleIdentifier(id).isNil()).join("\\n");'
    )
    result = subprocess.run(
        ["/usr/bin/osascript", "-l", "JavaScript", "-e", script],
        check=True, capture_output=True, text=True, timeout=15,
    )
    return set(result.stdout.splitlines())


def quit_app(process):
    script = (
        'ObjC.import("AppKit"); function run(argv) { '
        'return $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0])).terminate; }'
    )
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("The validation app exited before its quit check.")
        result = subprocess.run(
            ["/usr/bin/osascript", "-l", "JavaScript", "-e", script, "--", str(process.pid)],
            capture_output=True, text=True, timeout=5, check=True,
        )
        if result.stdout.strip() == "true":
            break
        # The daemon can report ready while Tauri is still registering with AppKit.
        time.sleep(0.2)
    else:
        raise RuntimeError("macOS refused to request termination of the validation app.")
    if process.wait(timeout=20) != 0:
        raise RuntimeError("The validation app did not quit cleanly.")


def seed(sidecar, env, state, skills, packages):
    subprocess.run([sidecar, "desktop-info"], env=env, check=True, capture_output=True, timeout=15)
    with socket.socket() as local:
        local.bind(("127.0.0.1", 0))
        port = local.getsockname()[1]
    path = state / "config.toml"
    original = path.read_text()
    result, changed = re.subn(r"(?m)^port = 42617$", f"port = {port}", original)
    if changed != 1 or "require_pairing = true" not in result:
        raise RuntimeError("Could not create the isolated paired test gateway.")
    path.write_text(result)
    if skills:
        target = state / "workspace/skills"
        target.mkdir(parents=True, exist_ok=True)
        for name in packages:
            shutil.copytree(skills / name, target / name)
    return f"http://127.0.0.1:{port}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--sidecar", type=Path, required=True, help="Binary used as the packaging input")
    parser.add_argument("--skills", type=Path, help="Reviewed contrib/skills-macos source")
    parser.add_argument(
        "--contract", type=Path,
        default=Path(__file__).resolve().parents[1] / "docs/openapi.json",
        help="Expected canonical OpenAPI snapshot",
    )
    args = parser.parse_args()
    contents = args.bundle.resolve() / "Contents"
    with (contents / "Info.plist").open("rb") as info_file:
        info = plistlib.load(info_file)
    if info.get("CFBundleIdentifier") != VALIDATION_ID:
        parser.error(f"Use a dedicated validation bundle with identifier {VALIDATION_ID}.")
    executable = contents / "MacOS" / info["CFBundleExecutable"]
    sidecar = contents / "Resources/gloamy"
    def digest_of(path):
        with path.open("rb") as item:
            return hashlib.file_digest(item, "sha256").hexdigest()

    digest = digest_of(sidecar)
    if digest != digest_of(args.sidecar):
        raise RuntimeError("The bundled daemon does not match the selected build input.")
    expected_contract = json.loads(args.contract.read_bytes())
    packages = []
    catalog_entries = []
    installed_apps = set()
    if args.skills:
        catalog_path = args.skills.resolve().parents[1] / "src/skills/macos_packages.json"
        catalog_entries = json.loads(catalog_path.read_bytes())
        packages = [package["id"] for package in catalog_entries]
        source_packages = {path.name for path in args.skills.iterdir() if path.is_dir()}
        if set(packages) != source_packages or len(packages) != 16:
            raise RuntimeError("The staged macOS skill packages do not match the 16-entry reviewed catalog.")
        installed_apps = installed_app_ids(catalog_entries)

    with tempfile.TemporaryDirectory(prefix="gloo-", dir="/tmp") as folder:
        root = Path(folder)
        config = root / "config"
        env = {k: v for k, v in os.environ.items() if not k.startswith(("GLOAMY_", "OPENAI_"))
               and k not in {"API_KEY", "RUST_LOG"}}
        env.update(GLOAMY_CONFIG_DIR=str(config), TMPDIR=str(root))
        generated = subprocess.check_output([sidecar, "openapi"], env=env, timeout=15)
        if json.loads(generated) != expected_contract:
            raise RuntimeError("The bundled daemon OpenAPI differs from the expected snapshot.")
        sock = root / f"gloamy-{os.geteuid()}" / "control.sock"
        url = seed(sidecar, env, config, args.skills, packages)
        profile_thread = None
        profile_packages = []
        try:
            with launch([executable], env, root / "desktop.log") as app:
                managed = wait_ready(sock, app, url)
                assert managed["desktop_managed"] is True
                assert call(url, "/health")["status"] == "ok"
                if call(url, "/api/openapi.json") != expected_contract:
                    raise RuntimeError("The running daemon OpenAPI differs from the expected snapshot.")
                token = pair_daemon(sock, url)
                memory = call(url, "/api/settings/memory", token=token)
                assert memory["running_backend"] == memory["configured_backend"]
                stored = call(
                    url, "/api/settings/memory", method="PATCH", token=token,
                    payload={"backend": "markdown", "revision": memory["revision"]},
                )
                assert stored["configured_backend"] == "markdown" and stored["restart_required"]
                if args.skills:
                    profiles = call(url, "/api/profiles", token=token)["profiles"]
                    assert len(profiles) == 9
                    assert "office-assistant" not in {profile["id"] for profile in profiles}
                    assert all(profile["id"].replace("-", "").isalnum() for profile in profiles)
                    assert all(profile["name"].replace(" ", "").isalnum() for profile in profiles)
                    preview = call(url, "/api/profiles/finance", token=token)
                    assert preview["ready"]
                    domain_ids = {"finance/financial-analyst", "finance/saas-metrics-coach"}
                    macos_expected = {
                        f"macos/{entry.get('skill_name', entry['id'])}": (
                            "ready" if not entry["apps"] or installed_apps.intersection(entry["apps"])
                            else "app_missing"
                        )
                        for entry in catalog_entries
                    }
                    actual_status = {skill["id"]: skill["status"] for skill in preview["skills"]}
                    expected_status = {skill_id: "ready" for skill_id in domain_ids} | macos_expected
                    assert actual_status == expected_status, (actual_status, expected_status)
                    assert len(preview["skills"]) == 18
                    assert {skill["id"] for skill in preview["skills"] if skill["id"].startswith("finance/")} == {
                        *domain_ids,
                    }
                    result = call(url, "/api/profiles/finance/conversations", method="POST", token=token)
                    profile_thread = result["thread_id"]
                    profile_packages = [skill["id"] for skill in preview["skills"] if skill["status"] == "ready"]
                    thread = call(url, f"/api/session/{profile_thread}", token=token)
                    assert thread["skill_profile"]["id"] == "finance"
                    assert thread["skill_profile"]["catalog_revision"] == preview["catalog_revision"]
                quit_app(app)
                if sock.exists():
                    raise RuntimeError("Quitting the packaged app left its managed daemon running.")
            with launch([executable], env, root / "desktop.log") as restart:
                assert wait_ready(sock, restart, url)["desktop_managed"] is True
                token = pair_daemon(sock, url)
                memory = call(url, "/api/settings/memory", token=token)
                assert memory["running_backend"] == "markdown" and not memory["restart_required"]
                if profile_thread:
                    saved = call(url, f"/api/session/{profile_thread}", token=token)
                    assert saved["skill_profile"]["catalog_revision"] == preview["catalog_revision"]
                quit_app(restart)
                if sock.exists():
                    raise RuntimeError("Quitting after restart left the managed daemon running.")
            with launch([sidecar, "daemon"], env, root / "standalone.log") as external:
                assert wait_ready(sock, external, url)["desktop_managed"] is False
                with launch([executable], env, root / "desktop.log") as app:
                    # The external daemon is already ready. Wait for the app to register
                    # before asking macOS to deliver a normal quit event to this PID.
                    time.sleep(1)
                    assert app.poll() is None
                    quit_app(app)
                    assert control(sock, "status")["ready"] and external.poll() is None
        finally:
            if sock.exists():
                try:
                    control(sock, "shutdown")
                except (OSError, ValueError):
                    pass
        print(json.dumps({
            "bundle": str(args.bundle), "identifier": VALIDATION_ID,
            "sidecar_sha256": digest, "gateway_version": managed["gateway_version"],
            "verified": ["managed startup and quit", "paired API", "packaged and running OpenAPI parity", "Memory change across restart", "external daemon survives quit"]
            + (["nine domain profiles, macOS package composition, and Finance thread pin across restart"] if args.skills else []),
            "profile_packages": profile_packages,
        }, indent=2))


if __name__ == "__main__":
    main()
