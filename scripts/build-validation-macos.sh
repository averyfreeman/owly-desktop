#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$REPO_ROOT"
UI_SOURCE="$REPO_ROOT/ui"
if [[ "$(git -C "$UI_SOURCE" rev-parse HEAD)" != "$(git rev-parse HEAD:ui)" ]]; then
  echo "initialize the pinned web UI submodule before validating the package" >&2
  exit 1
fi
unset UI_SOURCE_DIR

profile=release
if [[ "${1:-}" == --debug ]]; then
  profile=debug
elif [[ $# != 0 ]]; then
  echo "usage: $0 [--debug]" >&2
  exit 2
fi

printf 'Web revision: %s\n' "$(git -C "$UI_SOURCE" rev-parse HEAD)"
pnpm install --frozen-lockfile
set -- --bundles app --config '{"identifier":"com.gloamy.desktop.validation"}'
if [[ "$profile" == debug ]]; then
  set -- --debug "$@"
fi
./scripts/prepare-backend-sidecar.sh
sidecar="${GLOAMY_SIDECAR_PATH:-$REPO_ROOT/src-tauri/resources/gloamy}"
pnpm tauri:build "$@"
set -- "src-tauri/target/$profile/bundle/macos/Gloamy.app" --sidecar "$sidecar"
if [[ -n "${GLOAMY_SKILLS_SOURCE:-}" ]]; then
  set -- "$@" --skills "$GLOAMY_SKILLS_SOURCE"
fi
python3 scripts/validate-packaged-macos.py "$@"
