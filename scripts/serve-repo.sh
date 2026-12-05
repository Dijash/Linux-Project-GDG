#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REPO_DIR="${1:-$DISTRO_ROOT/images/repo}"
PORT="${PORT:-8000}"

mkdir -p "$REPO_DIR"

echo "[REPO] Serving $REPO_DIR at http://0.0.0.0:${PORT} (QEMU guest: http://10.0.2.2:${PORT})"
exec python3 -m http.server "$PORT" --directory "$REPO_DIR"
