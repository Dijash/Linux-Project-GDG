#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REPO_DIR="$DISTRO_ROOT/images/repo"
PORT="${1:-8000}"

if [[ ! -d "$REPO_DIR" ]]; then
    echo "Error: $REPO_DIR does not exist. Run scripts/pkg-build.sh first." >&2
    exit 1
fi

echo "[REPO] Serving $REPO_DIR on http://0.0.0.0:${PORT}"
exec python3 -m http.server "$PORT" --directory "$REPO_DIR"
