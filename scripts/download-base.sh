#!/bin/bash
# Download the distro-selected base image (idempotent).
#
# Behavior:
#   - If $BASE_IMAGE is already present and matches $BASE_SHA512, this is a no-op.
#   - Otherwise, (re-)download from $BASE_URL to a temp file and verify the
#     checksum before moving it into place. A failed verification re-downloads
#     once more; a persistent mismatch fails loudly (the pinned checksum may
#     simply be stale for the "latest" moving-target URL).
#
# Usage: bash scripts/download-base.sh
#   (DISTRO=ubuntu|debian selects the image — the Makefile exports it.)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
# sha512_of / stat_bytes come from common.sh (portable across Linux/macOS).

mkdir -p "$(dirname "$BASE_IMAGE")"

if [ -f "$BASE_IMAGE" ] && [ "$(sha512_of "$BASE_IMAGE")" = "$BASE_SHA512" ]; then
  echo "base image already present and verified: $BASE_IMAGE"
  echo "  ($(du -h "$BASE_IMAGE" | cut -f1), sha512 ${BASE_SHA512:0:16}...)"
  exit 0
fi

download_once() {
  local tmp="${BASE_IMAGE}.download.$$"
  echo "downloading $BASE_URL"
  echo "  (this is large: Ubuntu ~592 MB, Debian ~417 MB)"
  if ! curl -fSL --retry 3 -o "$tmp" "$BASE_URL"; then
    echo "ERROR: download failed — $BASE_URL" >&2
    return 1
  fi
  # Expected size sanity check: base images are tens to hundreds of MB.
  if [ "$(stat_bytes "$tmp")" -lt 100000000 ]; then
    echo "ERROR: downloaded file is suspiciously small ($(stat_bytes "$tmp") bytes)" >&2
    return 1
  fi
  if [ "$(sha512_of "$tmp")" != "$BASE_SHA512" ]; then
    echo "ERROR: checksum mismatch for $tmp" >&2
    return 1
  fi
  mv "$tmp" "$BASE_IMAGE"
}

if ! download_once; then
  echo "retrying download once more..."
  if ! download_once; then
    echo "ERROR: base image download/verification failed after retry" >&2
    exit 1
  fi
fi

echo "base image ready: $BASE_IMAGE"
echo "  ($(du -h "$BASE_IMAGE" | cut -f1), sha512 ${BASE_SHA512:0:16}...)"
