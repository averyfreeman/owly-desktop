#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$REPO_ROOT"
: "${UI_SOURCE_DIR:?Set UI_SOURCE_DIR to the current web Git checkout}"
: "${GLOAMY_SIDECAR_PATH:?Set GLOAMY_SIDECAR_PATH to the daemon binary to bundle}"
: "${GLOAMY_SKILLS_SOURCE:?Set GLOAMY_SKILLS_SOURCE to the backend contrib/skills-macos directory}"

profile=release
if [[ "${1:-}" == --debug ]]; then
  profile=debug
elif [[ $# != 0 ]]; then
  echo "usage: $0 [--debug]" >&2
  exit 2
fi

printf 'Web revision: %s\n' "$(git -C "$UI_SOURCE_DIR" rev-parse HEAD)"
pnpm install --frozen-lockfile
set -- --bundles app --config '{"identifier":"com.gloamy.desktop.validation"}'
if [[ "$profile" == debug ]]; then
  set -- --debug "$@"
fi
pnpm tauri:build "$@"
python3 scripts/validate-packaged-macos.py "src-tauri/target/$profile/bundle/macos/Gloamy.app" \
  --sidecar "$GLOAMY_SIDECAR_PATH" --skills "$GLOAMY_SKILLS_SOURCE"
