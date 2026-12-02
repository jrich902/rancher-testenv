#!/bin/bash
# Regenerate the architecture diagram (docs/architecture.svg) via the
# PlantUML CLI in a container, and stop the container after.
#
# Requires docker or podman on the host. The image defaults to
# docker.io/plantuml/plantuml:latest; pass PLANTUML_IMAGE=... to override
# (e.g. docker.io/plantuml/plantuml:v1.2026.10) for reproducible output.
#
# Behavior:
#   - Copies docs/architecture.puml into a temp dir, mounts it into the
#     container, and generates docs/architecture.svg via the PlantUML CLI.
#   - The container always exits (--rm) and the temp dir is cleaned up.
#   - The committed docs/architecture.svg is left updated, readable by git
#     and renderable by GitHub offline.
#
# Usage: bash scripts/diagram.sh
#   (run via `make diagram`, or directly)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

SRC="docs/architecture.puml"
OUT="docs/architecture.svg"
IMAGE="${PLANTUML_IMAGE:-docker.io/plantuml/plantuml:latest}"

if [ ! -f "$SRC" ]; then
  echo "ERROR: PlantUML source not found: $SRC" >&2
  exit 1
fi

# Pick a container runtime. docker is preferred; podman (Docker-compatible)
# is the fallback used on this host.
CMD=""
if command -v docker >/dev/null 2>&1; then
  CMD="docker"
elif command -v podman >/dev/null 2>&1; then
  CMD="podman"
else
  echo "ERROR: need docker or podman on the host" >&2
  exit 1
fi

# Build in a temp dir so the container's working directory is writable.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$SRC" "$TMP/architecture.puml"

echo "generating $OUT from $SRC"
echo "  (image: $IMAGE, runtime: $CMD)"

# --user root: the PlantUML image runs as a non-root user that cannot
# write to the mounted build dir. --rm: remove the container when it exits.
"$CMD" run --rm --user root -v "$TMP:/data:Z" "$IMAGE" -tsvg architecture.puml

if [ ! -s "$TMP/architecture.svg" ]; then
  echo "ERROR: $IMAGE did not produce architecture.svg" >&2
  exit 1
fi

cp "$TMP/architecture.svg" "$OUT"

echo "diagram regenerated: $OUT"
echo "container removed (--rm)"
echo "  (source: $SRC)"
