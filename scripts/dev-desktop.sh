#!/usr/bin/env bash
# Run the desktop shell against the Next DEV server (http://localhost:3000).
# Start `bun run dev` first. No production build required.
#   Usage: bash scripts/dev-desktop.sh
set -euo pipefail
cd "$(dirname "$0")/.."
export GBA_DESKTOP_DEV=1
exec ./node_modules/.bin/electron . --dev "$@"
