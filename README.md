# Gloamy Desktop

Gloamy Desktop is a Tauri 2 application for macOS Apple Silicon and Linux. It
uses the browser UI in the pinned [`ui`](ui) submodule and manages a bundled
Gloamy daemon built and released by the
[backend repository](https://github.com/averyfreeman/gloamy-backend).

The desktop app and browser UI are separate projects. The desktop repository
pins an exact web UI commit, so updating the desktop frontend is an explicit
submodule change.

## Prerequisites

- Rust 1.96 or newer.
- Node.js 24 and pnpm 12.18.
- On Linux, the Tauri WebKitGTK 4.1 development libraries and desktop bundler
  dependencies listed in the [Tauri Linux prerequisites](https://v2.tauri.app/start/prerequisites/).
- A backend checkout at the version pinned in
  [`backend-version.txt`](backend-version.txt), which provides the daemon
  binary bundled into the desktop app.

## Checkout and build

```bash
git clone --recurse-submodules https://github.com/averyfreeman/gloamy-frontend-desktop.git
cd gloamy-frontend-desktop
pnpm install --frozen-lockfile
pnpm --dir ui install --frozen-lockfile
pnpm tauri:dev
```

The build stages the pinned UI submodule into an ignored working directory (leaving
the submodule checkout clean) and builds it directly with runtime-guarded desktop
IPC support. The sidecar script builds the backend checkout pinned in
`backend-version.txt` with `--no-default-features`, then stages it as a Tauri
resource. By default it expects the backend checkout at `../gloamy-backend`; set
`GLOAMY_BACKEND_PATH` if it is elsewhere. To use a prebuilt sidecar explicitly,
set `GLOAMY_SIDECAR_PATH=/absolute/path/to/gloamy`.

To produce a native bundle:

```bash
pnpm tauri:build
```

On Apple Silicon macOS, build both the app bundle and the DMG installer, then
install the app into your user Applications folder:

```bash
GLOAMY_BACKEND_PATH=../gloamy-backend \
  pnpm exec tauri build --bundles app --ci
python3 scripts/package_macos_dmg.py
python3 scripts/install_desktop.py
open "$HOME/Applications/Gloamy.app"
```

Pass `--force` to replace an existing app in `~/Applications`.

Desktop bridge and browser UI unit tests:

```bash
./scripts/prepare-ui.sh test
```

## Daemon and pairing

On launch, the desktop app attaches to a healthy local Gloamy daemon or starts
its bundled daemon when none is available. It uses a same-user Unix control
socket for status, one-time pairing-code recovery, and graceful shutdown. The
app never stops a daemon it does not own. The **Keep daemon running after
closing** preference is off by default.

The About menu identifies the desktop build as **v0.1.2** and displays the
gateway version reported by the running daemon. Older daemons without that
field display **Not reported**.

## Validation

The CI matrix builds the app natively for:

- `aarch64-apple-darwin`
- `x86_64-unknown-linux-gnu`
- `aarch64-unknown-linux-gnu`

See the [desktop guide](docs/desktop-app.md) for operational and recovery details.
