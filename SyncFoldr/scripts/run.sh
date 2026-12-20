#!/bin/bash
# Build (if needed) and launch SyncFoldr.app.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_DIR="$ROOT/build/SyncFoldr.app"

if [[ ! -d "$APP_DIR" || "${SYNCFOLDR_REBUILD:-0}" == "1" ]]; then
  "$ROOT/scripts/build-app.sh"
fi

if [[ "${1:-}" == "--binary" ]]; then
  exec "$APP_DIR/Contents/MacOS/SyncFoldr"
fi

open "$APP_DIR"
