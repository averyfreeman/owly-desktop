#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
RESOURCE_DIR="$REPO_ROOT/src-tauri/resources"
DESTINATION="$RESOURCE_DIR/gloamy"
BACKEND_VERSION="$(tr -d '[:space:]' < "$REPO_ROOT/backend-version.txt")"
TARGET="$(rustc --print host-tuple)"

case "$TARGET" in
  aarch64-apple-darwin|x86_64-unknown-linux-gnu|aarch64-unknown-linux-gnu) ;;
  *)
    echo "unsupported desktop host target: $TARGET" >&2
    exit 1
    ;;
esac

mkdir -p "$RESOURCE_DIR"

if [[ -n "${GLOAMY_SIDECAR_PATH:-}" ]]; then
  if [[ ! -x "$GLOAMY_SIDECAR_PATH" ]]; then
    echo "GLOAMY_SIDECAR_PATH is not an executable file" >&2
    exit 1
  fi
  install -m 0755 "$GLOAMY_SIDECAR_PATH" "$DESTINATION"
else
  BACKEND_SOURCE="${GLOAMY_BACKEND_PATH:-$REPO_ROOT/../gloamy-backend}"
  if [[ ! -f "$BACKEND_SOURCE/Cargo.toml" ]]; then
    echo "backend source not found at $BACKEND_SOURCE; set GLOAMY_BACKEND_PATH to the pinned gloamy-backend checkout" >&2
    exit 1
  fi

  cargo build \
    --release \
    --locked \
    --no-default-features \
    --manifest-path "$BACKEND_SOURCE/Cargo.toml" \
    --target "$TARGET"
  BUILT_BINARY="$BACKEND_SOURCE/target/$TARGET/release/gloamy"
  if [[ ! -x "$BUILT_BINARY" ]]; then
    echo "backend build did not produce an executable at $BUILT_BINARY" >&2
    exit 1
  fi
  install -m 0755 "$BUILT_BINARY" "$DESTINATION"
fi

VERSION_OUTPUT="$("$DESTINATION" --version)"
SIDECAR_VERSION="$(printf '%s\n' "$VERSION_OUTPUT" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"

if [[ -z "${GLOAMY_SIDECAR_PATH:-}" || "${GLOAMY_STRICT_SIDECAR_VERSION:-0}" == "1" ]]; then
  if [[ "$VERSION_OUTPUT" != *"$BACKEND_VERSION"* ]]; then
    echo "sidecar version ($VERSION_OUTPUT) does not match pinned backend version $BACKEND_VERSION" >&2
    exit 1
  fi
else
  PINNED_MINOR="${BACKEND_VERSION%.*}"
  SIDECAR_MINOR="${SIDECAR_VERSION%.*}"
  if [[ -z "$SIDECAR_VERSION" ]]; then
    if [[ "${GLOAMY_ALLOW_SIDECAR_MISMATCH:-0}" == "1" ]]; then
      echo "[WARN] could not parse sidecar version from '$VERSION_OUTPUT' (pinned $BACKEND_VERSION); continuing due to GLOAMY_ALLOW_SIDECAR_MISMATCH=1" >&2
    else
      echo "could not parse sidecar version from '$VERSION_OUTPUT' (pinned $BACKEND_VERSION); set GLOAMY_ALLOW_SIDECAR_MISMATCH=1 to override" >&2
      exit 1
    fi
  elif [[ "$SIDECAR_MINOR" != "$PINNED_MINOR" ]]; then
    if [[ "${GLOAMY_ALLOW_SIDECAR_MISMATCH:-0}" == "1" ]]; then
      echo "[WARN] local sidecar version $SIDECAR_VERSION differs in major.minor from pinned $BACKEND_VERSION; continuing due to GLOAMY_ALLOW_SIDECAR_MISMATCH=1" >&2
    else
      echo "local sidecar version $SIDECAR_VERSION is incompatible with pinned backend version $BACKEND_VERSION (expected $PINNED_MINOR.x; set GLOAMY_ALLOW_SIDECAR_MISMATCH=1 to override)" >&2
      exit 1
    fi
  elif [[ "$SIDECAR_VERSION" != "$BACKEND_VERSION" ]]; then
    echo "[WARN] local sidecar version $SIDECAR_VERSION differs on patch from pinned backend-version.txt ($BACKEND_VERSION); allowing compatible $PINNED_MINOR.x build" >&2
  fi
fi
