#!/usr/bin/env bash
# ============================================================================
# Headless smoke test for the GBA Tileset Studio desktop shell.
#
# Usage:
#   bun run desktop:smoke                      # shell in --dev mode against the
#                                              # running Next dev server (:3000)
#   bun run desktop:smoke <binary-or-appimage> # real production path
#
# What it proves: bundle resolution → free-port pick → server spawn → health
# check → window paint → the renderer really is the studio (preload bridge,
# button count, title). Prints SMOKE_OK on success; non-zero exit otherwise.
#
# NOTE: an AppImage is launched AS-IS — on a FUSE-less machine it fails with
# the libfuse error, which is exactly what the test should report. To opt into
# the extraction fallback explicitly:
#   APPIMAGE_EXTRACT_AND_RUN=1 bun run desktop:smoke <appimage>
#
# Environment overrides:
#   GBA_DESKTOP_SMOKE_OUT  screenshot path   (default /tmp/gba-desktop-smoke.png)
#   GBA_DESKTOP_SMOKE_WAIT settle ms before capture (default 9000)
#   DISPLAY                reused as-is when set; otherwise Xvfb :99 is used
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET="${1:-}"
OUT="${GBA_DESKTOP_SMOKE_OUT:-/tmp/gba-desktop-smoke.png}"
WAIT="${GBA_DESKTOP_SMOKE_WAIT:-9000}"

# Headless machines: provide a display (manual Xvfb — xvfb-run needs xauth,
# which is frequently missing in minimal containers).
if [ -z "${DISPLAY:-}" ]; then
  command -v Xvfb >/dev/null 2>&1 || { echo "error: no DISPLAY and Xvfb is not installed" >&2; exit 2; }
  Xvfb :99 -screen 0 1600x1000x24 >/dev/null 2>&1 &
  XVFB_PID=$!
  trap 'kill "$XVFB_PID" 2>/dev/null || true' EXIT
  sleep 0.7
  export DISPLAY=:99
fi

if [ -n "$TARGET" ]; then
  [ -e "$TARGET" ] || { echo "error: no such file: $TARGET" >&2; exit 2; }
  [ -x "$TARGET" ] || chmod +x "$TARGET"
  CMD=("$TARGET")
else
  [ -x node_modules/.bin/electron ] || { echo "error: electron not installed — run bun install" >&2; exit 2; }
  CMD=("$PWD/node_modules/.bin/electron" . --dev)
fi

LOG="$(mktemp /tmp/gba-smoke-log.XXXXXX)"
echo "==> smoke: ${CMD[*]}  (screenshot: $OUT, settle ${WAIT}ms)"
CODE=0
env GBA_DESKTOP_SMOKE_OUT="$OUT" GBA_DESKTOP_SMOKE_WAIT="$WAIT" \
    "${CMD[@]}" >"$LOG" 2>&1 || CODE=$?

if grep -q '^SMOKE_OK' "$LOG"; then
  grep -E '^\[desktop\]|^SMOKE_' "$LOG" | tail -n 14
  echo "==> SMOKE OK — screenshot: $OUT"
  exit 0
fi

echo "==> SMOKE FAILED (exit $CODE) — last log lines:" >&2
tail -n 30 "$LOG" >&2
exit 1
