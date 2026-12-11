#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
BUILD_UI="$REPO_ROOT/.desktop-build/ui"
USE_LOCAL_UI="${OWLY_USE_LOCAL_UI:-0}"

if [[ -n "${UI_SOURCE_DIR:-}" ]]; then
  SOURCE="$UI_SOURCE_DIR"
elif [[ "$USE_LOCAL_UI" == "1" ]]; then
  SOURCE="$REPO_ROOT/../owly-web"
else
  SOURCE="$REPO_ROOT/ui"
fi

if [[ ! -d "$SOURCE" || (! -f "$SOURCE/.git" && ! -d "$SOURCE/.git") ]]; then
  if [[ "$USE_LOCAL_UI" == "1" ]]; then
    echo "local sibling UI repository not found at $SOURCE (set UI_SOURCE_DIR or clone owly-web next to owly-desktop)" >&2
  else
    echo "the UI submodule is missing; clone with --recurse-submodules or run git submodule update --init" >&2
  fi
  exit 1
fi

SOURCE="$(CDPATH='' cd -- "$SOURCE" && pwd -P)"

if [[ ! -d "$SOURCE/node_modules" ]]; then
  pnpm --dir "$SOURCE" install --frozen-lockfile
fi

if [[ "$USE_LOCAL_UI" == "1" ]]; then
  echo "[prepare-ui] Using live local UI working tree: $SOURCE"
  case "${1:-build}" in
    dev|build)
      python3 "$SCRIPT_DIR/check-ui-sidecar-contract.py" \
        "$SOURCE/docs/openapi.json" "$REPO_ROOT/docs/openapi.json" \
        "$REPO_ROOT/src-tauri/resources/owly"
      ;;
  esac

  case "${1:-build}" in
    dev)
      exec pnpm --dir "$SOURCE" dev --host 127.0.0.1
      ;;
    build)
      rm -rf "$BUILD_UI"
      mkdir -p "$BUILD_UI"
      pnpm --dir "$SOURCE" build
      cp -R "$SOURCE/dist" "$BUILD_UI/dist"
      ;;
    test)
      exec pnpm --dir "$SOURCE" test:unit
      ;;
    *)
      echo "usage: $0 [dev|build|test]" >&2
      exit 2
      ;;
  esac
  exit 0
fi

rm -rf "$BUILD_UI"
mkdir -p "$BUILD_UI"
git -C "$SOURCE" archive HEAD | tar -x -C "$BUILD_UI"
ln -s "$SOURCE/node_modules" "$BUILD_UI/node_modules"

case "${1:-build}" in
  dev|build)
    python3 "$SCRIPT_DIR/check-ui-sidecar-contract.py" \
      "$BUILD_UI/docs/openapi.json" "$REPO_ROOT/docs/openapi.json" \
      "$REPO_ROOT/src-tauri/resources/owly"
    ;;
esac

case "${1:-build}" in
  dev)
    exec pnpm --dir "$BUILD_UI" dev --host 127.0.0.1
    ;;
  build)
    pnpm --dir "$BUILD_UI" build
    ;;
  test)
    exec pnpm --dir "$BUILD_UI" test:unit
    ;;
  *)
    echo "usage: $0 [dev|build|test]" >&2
    exit 2
    ;;
esac
