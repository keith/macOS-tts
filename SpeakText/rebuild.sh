#!/bin/bash
set -euo pipefail

# Kill running SpeakText, rebuild, and relaunch.
#
# Usage:
#   ./rebuild.sh              # Release build
#   ./rebuild.sh --debug      # Debug build

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="SpeakText"
APP_BUNDLE="$SCRIPT_DIR/build/$APP_NAME.app"

# ── 1. Kill running instance ────────────────────────────────────────────────
if pkill -x "$APP_NAME" 2>/dev/null; then
    echo "Killed running $APP_NAME."
    sleep 0.5
fi

# ── 2. Rebuild ──────────────────────────────────────────────────────────────
"$SCRIPT_DIR/bundle.sh" "$@"

# ── 3. Launch ───────────────────────────────────────────────────────────────
echo "Launching $APP_BUNDLE..."
open "$APP_BUNDLE"
