#!/usr/bin/env bash
# Automated real-world verification gate for the installed macOS /Applications/Owly.app:
#   1. Verifies bundle metadata, sidecar SHA-256 parity, and mascot icon.icns parity
#   2. Exercises the exact installed bundle through scripts/validate-packaged-macos.py
#      (isolated temp workspace via temporary com.owly.desktop.validation copy)
#   3. Launches the real /Applications/Owly.app and verifies:
#      - Running daemon process comes from /Applications/Owly.app/Contents/Resources/owly
#      - Live control socket reports ready=true and gateway_version matches
#      - Live /health and /api/openapi.json match docs/openapi.json
#   4. Uses osascript to verify the native macOS Edit menu & Cmd+A/C/V shortcuts
#   5. Captures a live window screenshot via screencapture for visual inspection
#
# Usage:
#   ./scripts/verify-live-macos-app.sh
#   ./scripts/verify-live-macos-app.sh --screenshot /tmp/owly-verify.png
#   ./scripts/verify-live-macos-app.sh --skip-isolated-validation

set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
DESKTOP_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
WORKSPACE_ROOT="$(CDPATH='' cd -- "$DESKTOP_ROOT/.." && pwd)"
APP_PATH="/Applications/Owly.app"
SCREENSHOT_PATH="/tmp/owly-live-macos-verify.png"
SKIP_ISOLATED=0
LEAVE_RUNNING=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      APP_PATH="$2"
      shift 2
      ;;
    --screenshot)
      SCREENSHOT_PATH="$2"
      shift 2
      ;;
    --skip-isolated-validation)
      SKIP_ISOLATED=1
      shift
      ;;
    --quit-after)
      LEAVE_RUNNING=0
      shift
      ;;
    -h|--help)
      sed -n '2,20p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (use --help)" >&2
      exit 2
      ;;
  esac
done

sha256_of() {
  shasum -a 256 "$1" | awk '{print $1}'
}

echo "==> [1/5] Checking installed bundle integrity: $APP_PATH"
if [[ ! -d "$APP_PATH" ]]; then
  echo "FAIL: $APP_PATH does not exist. Run ./rebuild-desktop-macos.sh first." >&2
  exit 1
fi

INFO_PLIST="$APP_PATH/Contents/Info.plist"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$INFO_PLIST")"
APP_VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
APP_EXEC="$APP_PATH/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$INFO_PLIST")"
BUNDLED_SIDECAR="$APP_PATH/Contents/Resources/owly"
BUNDLED_ICON="$APP_PATH/Contents/Resources/icon.icns"

if [[ "$BUNDLE_ID" != "com.owly.desktop" ]]; then
  echo "FAIL: expected CFBundleIdentifier=com.owly.desktop, got $BUNDLE_ID" >&2
  exit 1
fi
if [[ ! -x "$APP_EXEC" ]]; then
  echo "FAIL: app executable missing or not executable: $APP_EXEC" >&2
  exit 1
fi
if [[ ! -x "$BUNDLED_SIDECAR" ]]; then
  echo "FAIL: bundled sidecar missing or not executable: $BUNDLED_SIDECAR" >&2
  exit 1
fi

BUNDLED_SIDECAR_VERSION="$("$BUNDLED_SIDECAR" --version)"
BUNDLED_SIDECAR_SHA="$(sha256_of "$BUNDLED_SIDECAR")"
echo "    Bundle: $BUNDLE_ID v$APP_VERSION"
echo "    Sidecar: $BUNDLED_SIDECAR_VERSION (sha256=${BUNDLED_SIDECAR_SHA:0:12}...)"

EXPECTED_SIDECAR="$DESKTOP_ROOT/src-tauri/resources/owly"
if [[ -x "$EXPECTED_SIDECAR" ]]; then
  EXPECTED_SHA="$(sha256_of "$EXPECTED_SIDECAR")"
  if [[ "$BUNDLED_SIDECAR_SHA" != "$EXPECTED_SHA" ]]; then
    echo "FAIL: bundled sidecar SHA ($BUNDLED_SIDECAR_SHA) != staged sidecar SHA ($EXPECTED_SHA)" >&2
    exit 1
  fi
  echo "    Sidecar SHA-256 matches staged build input."
fi

EXPECTED_ICON="$DESKTOP_ROOT/src-tauri/icons/icon.icns"
if [[ -f "$EXPECTED_ICON" && -f "$BUNDLED_ICON" ]]; then
  if [[ "$(sha256_of "$BUNDLED_ICON")" != "$(sha256_of "$EXPECTED_ICON")" ]]; then
    echo "FAIL: bundled icon.icns does not match owly-desktop/src-tauri/icons/icon.icns" >&2
    exit 1
  fi
  echo "    Bundled icon.icns matches latest mascot icon."
fi

if [[ "$SKIP_ISOLATED" -eq 0 ]]; then
  echo "==> [2/5] Running isolated lifecycle validation (validate-packaged-macos.py)..."
  VAL_TMP="$(mktemp -d /tmp/owly-validate-XXXXXX)"
  cleanup_val() {
    rm -rf "$VAL_TMP"
  }
  trap cleanup_val EXIT

  VAL_APP="$VAL_TMP/Owly.app"
  VAL_HOME="$VAL_TMP/home"
  mkdir -p "$VAL_HOME/Library/Application Support"
  ditto "$APP_PATH" "$VAL_APP"
  plutil -replace CFBundleIdentifier -string "com.owly.desktop.validation" "$VAL_APP/Contents/Info.plist"
  codesign --force --deep --sign - "$VAL_APP" >/dev/null 2>&1

  VAL_ARGS=("$VAL_APP" --sidecar "$BUNDLED_SIDECAR" --contract "$DESKTOP_ROOT/docs/openapi.json")
  SKILLS_DIR="$WORKSPACE_ROOT/owly-backend/contrib/skills-macos"
  if [[ -d "$SKILLS_DIR" ]]; then
    VAL_ARGS+=(--skills "$SKILLS_DIR")
  fi
  HOME="$VAL_HOME" python3 "$DESKTOP_ROOT/scripts/validate-packaged-macos.py" "${VAL_ARGS[@]}"
else
  echo "==> [2/5] Skipping isolated lifecycle validation (--skip-isolated-validation)."
fi

echo "==> [3/5] Launching live $APP_PATH and verifying daemon..."
# Stop any pre-existing live Owly instance so we verify a clean startup of the newly installed app.
osascript -e 'tell application "Owly" to quit' >/dev/null 2>&1 || true
for _ in $(seq 1 25); do
  if ! pgrep -x "owly-desktop" >/dev/null 2>&1; then
    break
  fi
  sleep 0.2
done
sleep 0.5

OPEN_OK=0
for _ in $(seq 1 5); do
  if open -a "$APP_PATH" 2>/dev/null; then
    OPEN_OK=1
    break
  fi
  sleep 0.6
done
if [[ "$OPEN_OK" -ne 1 ]]; then
  open -a "$APP_PATH"
fi

python3 - "$APP_PATH" "$BUNDLED_SIDECAR_VERSION" "$DESKTOP_ROOT/docs/openapi.json" <<'PY'
import json, os, re, socket, subprocess, sys, time
from pathlib import Path
from urllib.request import urlopen

app_path = Path(sys.argv[1]).resolve()
expected_sidecar_ver_line = sys.argv[2].strip()
expected_contract = json.loads(Path(sys.argv[3]).read_bytes())

m = re.search(r"([0-9]+\.[0-9]+\.[0-9]+)", expected_sidecar_ver_line)
expected_ver = m.group(1) if m else expected_sidecar_ver_line

uid = os.geteuid()
sock_candidates = []
for base in [os.environ.get("TMPDIR"), "/tmp"]:
    if base:
        p = Path(base) / f"owly-{uid}" / "control.sock"
        if p not in sock_candidates:
            sock_candidates.append(p)

def query_status(sock_path: Path):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(2)
        s.connect(str(sock_path))
        s.sendall(b'{"op":"status"}\n')
        s.shutdown(socket.SHUT_WR)
        with s.makefile() as f:
            return json.load(f)

deadline = time.monotonic() + 30
status = None
active_sock = None
while time.monotonic() < deadline:
    for sock in sock_candidates:
        if not sock.exists():
            continue
        try:
            st = query_status(sock)
            if st.get("ready"):
                status = st
                active_sock = sock
                break
        except (OSError, ValueError):
            pass
    if status:
        break
    time.sleep(0.25)

if not status:
    raise SystemExit("FAIL: Live Owly daemon did not become ready within 30s.")

api_url = status["api_base_url"]
gateway_ver = status.get("gateway_version")
print(f"    Control socket: {active_sock}")
print(f"    API base URL:   {api_url} (desktop_managed={status.get('desktop_managed')}, version={gateway_ver})")

if gateway_ver != expected_ver:
    raise SystemExit(f"FAIL: Running daemon version {gateway_ver!r} != installed sidecar version {expected_ver!r}")

ps_out = subprocess.check_output(["ps", "-Ao", "pid=,command="], text=True)
expected_sidecar_prefix = str(app_path / "Contents/Resources/owly")
daemon_lines = [line.strip() for line in ps_out.splitlines() if expected_sidecar_prefix in line and "daemon" in line]
if not daemon_lines:
    all_daemons = [line.strip() for line in ps_out.splitlines() if "daemon" in line and "owly" in line]
    raise SystemExit(
        f"FAIL: No running daemon from {expected_sidecar_prefix}.\n"
        f"      Found owly daemons: {all_daemons}"
    )
print(f"    Daemon process: {daemon_lines[0]}")

with urlopen(api_url + "/health", timeout=5) as resp:
    health = json.load(resp)
assert health.get("status") == "ok", f"Unexpected /health payload: {health}"

with urlopen(api_url + "/api/openapi.json", timeout=5) as resp:
    live_openapi = json.load(resp)
if live_openapi != expected_contract:
    raise SystemExit("FAIL: Live /api/openapi.json differs from owly-desktop/docs/openapi.json")
print("    Live /health=ok and /api/openapi.json matches contract.")
PY

echo "==> [4/5] Verifying native macOS Edit menu & shortcuts via osascript..."
osascript -e 'tell application "Owly" to activate' >/dev/null 2>&1 || true
sleep 1.5

set +e
MENU_CHECK_OUT="$(osascript <<'APPLESCRIPT' 2>&1
tell application "System Events"
  tell process "Owly"
    set frontmost to true
    set menuNames to name of every menu bar item of menu bar 1
    if menuNames does not contain "Edit" then
      error "Missing native Edit menu. Found: " & (menuNames as text)
    end if
    set editItems to name of every menu item of menu 1 of menu bar item "Edit" of menu bar 1
    set requiredItems to {"Undo", "Redo", "Cut", "Copy", "Paste", "Select All"}
    repeat with req in requiredItems
      if editItems does not contain (contents of req) then
        error "Missing Edit menu item: " & (contents of req)
      end if
    end repeat
    return "OK menus=" & (menuNames as text) & " | edit_items=" & (editItems as text)
  end tell
end tell
APPLESCRIPT
)"
MENU_CHECK_RC=$?
set -e

if [[ "$MENU_CHECK_RC" -eq 0 ]]; then
  echo "    $MENU_CHECK_OUT"

  # Exercise a real Cmd+A / Cmd+C / Cmd+V round-trip in the Planner textarea via AX,
  # preserving and restoring the user's clipboard and leaving the textarea clean.
  ORIG_CLIP="$(pbpaste 2>/dev/null || true)"
  SENTINEL="OWLY_LIVE_CMD_ACV_$$"
  printf '%s' "__OWLY_BEFORE_$$__" | pbcopy
  set +e
  ROUNDTRIP_OUT="$(osascript - "$SENTINEL" <<'APPLESCRIPT' 2>&1
on run argv
  set expectedText to item 1 of argv
  tell application "Owly" to activate
  delay 0.3
  tell application "System Events"
    tell process "Owly"
      set frontmost to true
      set plannerLink to missing value
      repeat 12 times
        try
          set elems to entire contents of window 1
          repeat with e in elems
            try
              if (role of e) is "AXLink" and (title of e) is "Planner" then
                set plannerLink to e
                exit repeat
              end if
            end try
          end repeat
        end try
        if plannerLink is not missing value then exit repeat
        delay 0.5
      end repeat
      if plannerLink is missing value then
        return "NO_TEXTAREA"
      end if
      perform action "AXPress" of plannerLink
      set targetArea to missing value
      repeat 10 times
        delay 0.4
        try
          set elems2 to entire contents of window 1
          repeat with e in elems2
            try
              if (role of e) is "AXTextArea" then
                set targetArea to e
                exit repeat
              end if
            end try
          end repeat
        end try
        if targetArea is not missing value then exit repeat
      end repeat
      if targetArea is missing value then
        return "NO_TEXTAREA"
      end if
      set focused of targetArea to true
      delay 0.2
      keystroke "a" using {command down}
      delay 0.1
      key code 51
      delay 0.1
      keystroke expectedText
      delay 0.2
      keystroke "a" using {command down}
      delay 0.2
      keystroke "c" using {command down}
      delay 0.2
      key code 51
      delay 0.2
      keystroke "v" using {command down}
      delay 0.2
      set pastedVal to value of targetArea
      keystroke "a" using {command down}
      delay 0.1
      key code 51
      return pastedVal
    end tell
  end tell
end run
APPLESCRIPT
  )"
  KEY_RC=$?
  set -e
  AFTER_CLIP="$(pbpaste 2>/dev/null || true)"
  printf '%s' "$ORIG_CLIP" | pbcopy
  if [[ "$KEY_RC" -eq 0 && "$AFTER_CLIP" == "$SENTINEL" && "$ROUNDTRIP_OUT" == "$SENTINEL" ]]; then
    echo "    Cmd+A / Cmd+C / Cmd+V round-trip verified in live Planner textarea."
  elif [[ "$ROUNDTRIP_OUT" == "NO_TEXTAREA" ]]; then
    echo "    Edit menu verified (Planner textarea unavailable — app may be on pairing screen)."
  else
    echo "FAIL: Cmd+A/Cmd+C/Cmd+V round-trip failed (rc=$KEY_RC, clip=$AFTER_CLIP, pasted=$ROUNDTRIP_OUT)" >&2
    exit 1
  fi
else
  if [[ "$MENU_CHECK_OUT" == *"not allowed assistive access"* || "$MENU_CHECK_OUT" == *"1002"* ]]; then
    echo "    [WARN] macOS Accessibility permission is not granted to this terminal; skipped System Events menu inspection."
    echo "           Grant Accessibility in System Settings -> Privacy & Security -> Accessibility to enable automated Edit-menu/shortcut verification."
  else
    echo "FAIL: Native menu check failed: $MENU_CHECK_OUT" >&2
    exit 1
  fi
fi

echo "==> [5/5] Capturing live Owly.app screenshot -> $SCREENSHOT_PATH"
mkdir -p "$(dirname "$SCREENSHOT_PATH")"
rm -f "$SCREENSHOT_PATH"

WINDOW_ID="$(swift -e '
import CoreGraphics
let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
if let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] {
    for w in list {
        let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
        let layer = (w[kCGWindowLayer as String] as? Int) ?? -1
        if (owner == "Owly" || owner == "owly-desktop") && layer == 0,
           let num = w[kCGWindowNumber as String] as? Int {
            print(num)
            break
        }
    }
}
' 2>/dev/null | head -n 1 || true)"

CAPTURE_OK=0
if [[ -n "$WINDOW_ID" ]]; then
  if screencapture -x -l "$WINDOW_ID" "$SCREENSHOT_PATH" 2>/dev/null && [[ -s "$SCREENSHOT_PATH" ]]; then
    echo "    Captured Owly window (CGWindowID=$WINDOW_ID) -> $SCREENSHOT_PATH"
    CAPTURE_OK=1
  fi
fi

if [[ "$CAPTURE_OK" -eq 0 ]]; then
  if screencapture -x "$SCREENSHOT_PATH" 2>/dev/null && [[ -s "$SCREENSHOT_PATH" ]]; then
    echo "    Captured desktop screen -> $SCREENSHOT_PATH"
    CAPTURE_OK=1
  else
    echo "    [WARN] screencapture could not write screenshot (Screen Recording permission may be required for this terminal)."
  fi
fi

if [[ "$LEAVE_RUNNING" -eq 0 ]]; then
  osascript -e 'tell application "Owly" to quit' >/dev/null 2>&1 || true
fi

echo ""
echo "PASS: Live macOS Owly.app verification completed."
