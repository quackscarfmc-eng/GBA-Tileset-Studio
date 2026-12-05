#!/usr/bin/env bash
# =============================================================================
# GBA Tileset Studio (Nim) — one-shot Linux release build.
#
# Produces:
#   build/gba-tileset-studio                     (single-file executable,
#                                                raylib compiled in statically)
#   release/gba-tileset-studio-<ver>-linux-x86_64.tar.gz
#
# Requirements:
#   - Nim >= 2.0 (https://nim-lang.org — `curl https://nim-lang.org/choosenim/init.sh | sh`)
#   - gcc / make
#   - X11 + OpenGL dev headers (the GUI library compiles from source):
#       Debian/Ubuntu:  sudo apt install build-essential libgl-dev libx11-dev \
#                       libxrandr-dev libxi-dev libxcursor-dev libxinerama-dev
#       Fedora:         sudo dnf install mesa-libGL-devel libX11-devel \
#                       libXrandr-devel libXi-devel libXcursor-devel libXinerama-devel
#       Arch:           sudo pacman -S base-devel libx11 libxrandr libxi \
#                       libxcursor libxinerama libglvnd
#
# The binary itself needs only the usual runtime libs (libX11.so.6, libGL.so.1,
# …) present on every desktop Linux — everything else is compiled in.
#
# Usage:
#   ./build.sh              full release build
#   ./build.sh --debug      unoptimized debug build
#   ./build.sh --no-package skip the tar.gz packaging step
#   ./build.sh --selftest   run the engine self-test after building
# =============================================================================
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$(pwd)"

VERSION="$(grep -m1 'AppVersion' src/main.nim | sed 's/.*"\(.*\)".*/\1/' || true)"
[ -n "$VERSION" ] || VERSION="1.0.0"

BUILD_TYPE=release
PACKAGE=1
RUN_SELFTEST=0
RUN_SMOKE=0
for arg in "$@"; do
  case "$arg" in
    --debug) BUILD_TYPE=debug ;;
    --no-package) PACKAGE=0 ;;
    --selftest) RUN_SELFTEST=1 ;;
    --smoke) RUN_SMOKE=1 ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (try --help)"; exit 2 ;;
  esac
done

msg() { printf '\e[1;32m==>\e[0m %s\n' "$*"; }
die() { printf '\e[1;31merror:\e[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- tool checks
msg "checking tools"
command -v cc  >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1 || die "gcc/cc not found (install build-essential)"
command -v make >/dev/null 2>&1 || die "make not found"
if command -v nim >/dev/null 2>&1; then
  NIM=nim
elif [ -x "$HOME/.nimble/bin/nim" ]; then
  NIM="$HOME/.nimble/bin/nim"
else
  die "Nim not found. Install it with:  curl https://nim-lang.org/choosenim/init.sh | sh -s -- stable"
fi
msg "nim: $($NIM -v 2>/dev/null | head -1)"

missing_header() {
  local h="$1" pkg="$2"
  die "missing $h — install it with:  sudo apt install $pkg  (or your distro's equivalent)"
}

# ---------------------------------------------------------------- raylib build
msg "preparing raylib 6.2 sources (vendored tarball)"
mkdir -p .build
if [ ! -f .build/raylib/raylib.h ]; then
  if [ -f third_party/raylib-6.2-src.tar.gz ]; then
    rm -rf .build/raylib
    mkdir -p .build/raylib
    tar xf third_party/raylib-6.2-src.tar.gz -C .build/raylib
  else
    die "third_party/raylib-6.2-src.tar.gz missing — re-fetch the project sources"
  fi
fi

msg "compiling raylib (static)"
if [ ! -f .build/raylib/libraylib.a ]; then
  make -C .build/raylib -j"$(nproc 2>/dev/null || echo 2)" \
    PLATFORM=PLATFORM_DESKTOP RAYLIB_LIBTYPE=STATIC RAYLIB_RELEASE_PATH=. \
    CUSTOM_CFLAGS="${RAYLIB_CFLAGS:-}" \
    > .build/raylib-build.log 2>&1 || { tail -30 .build/raylib-build.log; die "raylib build failed"; }
fi
test -f .build/raylib/libraylib.a || die "raylib static lib missing"
msg "raylib ok: $(du -h .build/raylib/libraylib.a | cut -f1)"

# ------------------------------------------------------------- system libraries
msg "resolving X11/OpenGL link libraries"
# Classic -lX11 etc. when the dev symlink exists; otherwise link the runtime
# versioned .so directly so the build also works without the -dev packages.
declare -A LINKS
for spec in "X11:libX11.so:libX11.so.6" "Xrandr:libXrandr.so:libXrandr.so.2" \
            "Xi:libXi.so:libXi.so.6" "Xcursor:libXcursor.so:libXcursor.so.1" \
            "Xinerama:libXinerama.so:libXinerama.so.1" "GL:libGL.so:libGL.so.1"; do
  name="${spec%%:*}"; rest="${spec#*:}"
  devname="${rest%%:*}"; soname="${rest#*:}"
  LINKS[$name]="-l$name"
  found_dev=""
  found_soname=""
  for dir in /usr/lib/x86_64-linux-gnu /usr/lib64 /usr/lib /usr/lib/aarch64-linux-gnu; do
    [ -z "$found_dev" ] && [ -e "$dir/$devname" ] && found_dev="$dir/$devname"
    [ -z "$found_soname" ] && [ -e "$dir/$soname" ] && found_soname="$dir/$soname"
  done
  if [ -n "$found_dev" ]; then
    LINKS[$name]="-l$name"
  elif [ -n "$found_soname" ]; then
    LINKS[$name]="$found_soname"
  else
    die "cannot find $soname — install the X11/OpenGL runtime libraries"
  fi
done
msg "link libs: ${LINKS[X11]} ${LINKS[Xrandr]} ${LINKS[Xi]} ${LINKS[Xcursor]} ${LINKS[Xinerama]} ${LINKS[GL]}"

# ------------------------------------------------------------------ nim build
msg "compiling GBA Tileset Studio ($BUILD_TYPE)"
mkdir -p build
NIMFLAGS=(
  --cc:gcc
  --path:src
  --path:third_party/zippy/src
  --path:third_party/nimpng
  --nimcache:.build/nimcache-app
  --passL:"$ROOT/.build/raylib/libraylib.a"
  --passL:"${LINKS[X11]}" --passL:"${LINKS[Xrandr]}" --passL:"${LINKS[Xi]}"
  --passL:"${LINKS[Xcursor]}" --passL:"${LINKS[Xinerama]}" --passL:"${LINKS[GL]}"
  --passL:"-lm" --passL:"-lpthread" --passL:"-ldl" --passL:"-lrt"
)
if [ "$BUILD_TYPE" = release ]; then
  NIMFLAGS+=(-d:release --opt:speed)
else
  NIMFLAGS+=(-d:debug --stackTrace --lineTrace --excessiveStackTrace:off)
fi
"$NIM" c "${NIMFLAGS[@]}" -o:build/gba-tileset-studio src/main.nim

msg "stripping binary"
strip --strip-unneeded build/gba-tileset-studio 2>/dev/null || true
msg "binary: $(du -h build/gba-tileset-studio | cut -f1) — $(file -b build/gba-tileset-studio | cut -d, -f1)"

# ------------------------------------------------------------------ self-test
if [ "$RUN_SELFTEST" = 1 ]; then
  msg "running engine self-test"
  ./build/gba-tileset-studio --selftest
fi

# ------------------------------------------------------------------ GUI smoke
if [ "$RUN_SMOKE" = 1 ]; then
  msg "GUI smoke test (Xvfb screenshot)"
  if command -v Xvfb >/dev/null 2>&1; then
    Xvfb :99 -screen 0 1280x800x24 >/dev/null 2>&1 &
    XVFB_PID=$!
    sleep 1.5
    if ! DISPLAY=:99 ./build/gba-tileset-studio --screenshot .build/smoke.png          --frames 30 --load-demo 2>&1 | grep -q "screenshot saved"; then
      kill $XVFB_PID 2>/dev/null || true
      die "GUI smoke test failed"
    fi
    kill $XVFB_PID 2>/dev/null || true
    msg "smoke ok: .build/smoke.png"
  else
    echo "Xvfb not found — skipped (install xvfb to run the GUI smoke test)"
  fi
fi

# ------------------------------------------------------------------ packaging
if [ "$PACKAGE" = 1 ]; then
  msg "packaging release tarball (v$VERSION)"
  mkdir -p release
  OUT="release/gba-tileset-studio-$VERSION-linux-x86_64.tar.gz"
  rm -f "$OUT"
  STAGE=".build/release-stage/gba-tileset-studio-$VERSION-linux-x86_64"
  rm -rf .build/release-stage
  mkdir -p "$STAGE"
  cp build/gba-tileset-studio "$STAGE/"
  cp README.md "$STAGE/" 2>/dev/null || true
  cp RELEASE-NOTES.md "$STAGE/" 2>/dev/null || true
  tar -czf "$OUT" -C .build/release-stage "gba-tileset-studio-$VERSION-linux-x86_64"
  msg "release: $OUT ($(du -h "$OUT" | cut -f1))"
fi

echo
msg "done — run ./build/gba-tileset-studio"
