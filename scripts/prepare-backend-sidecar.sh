#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
RESOURCE_DIR="$REPO_ROOT/src-tauri/resources"
DESTINATION="$RESOURCE_DIR/gloamy"
BACKEND_REPOSITORY="averyfreeman/gloamy-backend"
BACKEND_VERSION="$(tr -d '[:space:]' < "$REPO_ROOT/backend-version.txt")"
TARGET="$(rustc --print host-tuple)"

case "$TARGET" in
  aarch64-apple-darwin|x86_64-unknown-linux-gnu|aarch64-unknown-linux-gnu) ;;
  *)
    echo "unsupported desktop host target: $TARGET" >&2
    exit 1
    ;;
esac

if [[ ! "$BACKEND_VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "invalid backend version pin: $BACKEND_VERSION" >&2
  exit 1
fi

if [[ -n "${GLOAMY_SIDECAR_PATH:-}" ]]; then
  if [[ ! -x "$GLOAMY_SIDECAR_PATH" ]]; then
    echo "GLOAMY_SIDECAR_PATH is not an executable file" >&2
    exit 1
  fi
  candidate="$GLOAMY_SIDECAR_PATH"
else
  WORK_DIR="$(mktemp -d)"
  trap 'rm -rf "$WORK_DIR"' EXIT
  ASSET="gloamy-$TARGET.tar.gz"
  RELEASE_URL="https://github.com/$BACKEND_REPOSITORY/releases/download/v$BACKEND_VERSION"

  curl --fail --location --silent --show-error "$RELEASE_URL/$ASSET" -o "$WORK_DIR/$ASSET" || {
    echo "backend $BACKEND_VERSION has no downloadable $ASSET at $RELEASE_URL" >&2
    exit 1
  }
  curl --fail --location --silent --show-error "$RELEASE_URL/SHA256SUMS" -o "$WORK_DIR/SHA256SUMS"

  CHECKSUM_LINE="$(awk -v asset="$ASSET" '$2 == asset { print; exit }' "$WORK_DIR/SHA256SUMS")"
  if [[ -z "$CHECKSUM_LINE" ]]; then
    echo "release checksums do not contain $ASSET" >&2
    exit 1
  fi
  printf '%s\n' "$CHECKSUM_LINE" > "$WORK_DIR/asset.sha256"
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$WORK_DIR" && sha256sum -c asset.sha256)
  else
    (cd "$WORK_DIR" && shasum -a 256 -c asset.sha256)
  fi

  mkdir "$WORK_DIR/unpacked"
  tar -xzf "$WORK_DIR/$ASSET" -C "$WORK_DIR/unpacked"
  candidate="$WORK_DIR/unpacked/gloamyd"
  if [[ ! -x "$candidate" ]]; then
    candidate="$WORK_DIR/unpacked/gloamy"
  fi
  if [[ ! -x "$candidate" ]]; then
    echo "release asset does not contain an executable daemon" >&2
    exit 1
  fi
fi

VERSION_OUTPUT="$("$candidate" --version)"
SIDECAR_VERSION="$(printf '%s\n' "$VERSION_OUTPUT" | sed -nE 's/^[^[:space:]]+[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' || true)"

if [[ -z "${GLOAMY_SIDECAR_PATH:-}" || "${GLOAMY_STRICT_SIDECAR_VERSION:-0}" == "1" ]]; then
  if [[ "$SIDECAR_VERSION" != "$BACKEND_VERSION" ]]; then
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

mkdir -p "$RESOURCE_DIR"
if [[ ! "$candidate" -ef "$DESTINATION" ]]; then
  install -m 0755 "$candidate" "$DESTINATION"
fi
