#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
RESOURCE_DIR="$REPO_ROOT/src-tauri/resources"
DESTINATION="$RESOURCE_DIR/owly"
BACKEND_REPOSITORY="averyfreeman/owly-backend"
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

if [[ -n "${OWLY_SIDECAR_PATH:-}" ]]; then
  if [[ ! -x "$OWLY_SIDECAR_PATH" ]]; then
    echo "OWLY_SIDECAR_PATH is not an executable file" >&2
    exit 1
  fi
  candidate="$OWLY_SIDECAR_PATH"
else
  WORK_DIR="$(mktemp -d)"
  trap 'rm -rf "$WORK_DIR"' EXIT
  ASSET="owly-$TARGET.tar.gz"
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
  candidate="$WORK_DIR/unpacked/owlyd"
  if [[ ! -x "$candidate" ]]; then
    candidate="$WORK_DIR/unpacked/owly"
  fi
  if [[ ! -x "$candidate" ]]; then
    echo "release asset does not contain an executable daemon" >&2
    exit 1
  fi
fi

VERSION_OUTPUT="$("$candidate" --version)"
SIDECAR_VERSION="$(printf '%s\n' "$VERSION_OUTPUT" | sed -nE 's/^[^[:space:]]+[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' || true)"

if [[ -z "${OWLY_SIDECAR_PATH:-}" || "${OWLY_STRICT_SIDECAR_VERSION:-0}" == "1" ]]; then
  if [[ "$SIDECAR_VERSION" != "$BACKEND_VERSION" ]]; then
    echo "sidecar version ($VERSION_OUTPUT) does not match pinned backend version $BACKEND_VERSION" >&2
    exit 1
  fi
else
  PINNED_MINOR="${BACKEND_VERSION%.*}"
  SIDECAR_MINOR="${SIDECAR_VERSION%.*}"
  if [[ -z "$SIDECAR_VERSION" ]]; then
    if [[ "${OWLY_ALLOW_SIDECAR_MISMATCH:-0}" == "1" ]]; then
      echo "[WARN] could not parse sidecar version from '$VERSION_OUTPUT' (pinned $BACKEND_VERSION); continuing due to OWLY_ALLOW_SIDECAR_MISMATCH=1" >&2
    else
      echo "could not parse sidecar version from '$VERSION_OUTPUT' (pinned $BACKEND_VERSION); set OWLY_ALLOW_SIDECAR_MISMATCH=1 to override" >&2
      exit 1
    fi
  elif [[ "$SIDECAR_MINOR" != "$PINNED_MINOR" ]]; then
    if [[ "${OWLY_ALLOW_SIDECAR_MISMATCH:-0}" == "1" ]]; then
      echo "[WARN] local sidecar version $SIDECAR_VERSION differs in major.minor from pinned $BACKEND_VERSION; continuing due to OWLY_ALLOW_SIDECAR_MISMATCH=1" >&2
    else
      echo "local sidecar version $SIDECAR_VERSION is incompatible with pinned backend version $BACKEND_VERSION (expected $PINNED_MINOR.x; set OWLY_ALLOW_SIDECAR_MISMATCH=1 to override)" >&2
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
