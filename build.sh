#!/usr/bin/env bash
# =============================================================================
# GBA Tileset Studio (Nim) — one-shot Linux release build.
#
# Produces:
#   build/gba-tileset-studio                     (single-file executable,
#                                                raylib compiled in statically)
#   release/gba-tileset-studio-<ver>-linux-x86_64.tar.gz
#
# This script bootstraps ALL of its dependencies automatically:
#   - gcc / make / binutils          (via apt / dnf / pacman / zypper)
#   - X11 + OpenGL dev headers       (via apt / dnf / pacman / zypper)
#   - Nim >= 2.0                     (official prebuilt binary tarball,
#                                     installed into ./.tools/nim — no root)
# You only need: bash, a package manager, sudo (or run as root), and internet
# access on the first run.
#
# The binary itself needs only the usual runtime libs (libX11.so.6, libGL.so.1,
# …) present on every desktop Linux — everything else is compiled in.
#
# Usage:
#   ./build.sh                 full release build (installs deps if missing)
#   ./build.sh --no-install    never touch the system package manager
#                              (Nim is still downloaded into ./.tools if absent)
#   ./build.sh --debug         unoptimized debug build
#   ./build.sh --no-package    skip the tar.gz packaging step
#   ./build.sh --selftest      run the engine self-test after building
#   ./build.sh --install       install to ~/.local (binary, .desktop entry,
#                               hicolor icon, .tilesetproj MIME type)
#   ./build.sh --wayland       also compile GLFW's native Wayland backend
#                              (for Wayland systems with broken GLX; the
#                              binary then works on both X11 and Wayland,
#                              choosing per session at runtime)
#
# The renderer is built against OpenGL 2.1 (shader-based, works on every
# Linux driver from ~2006 on — including llvmpipe, XWayland and VMs).
# A 2D pixel editor gains nothing from a 3.3-core context, and asking for
# one is exactly what triggers "GLFW 65543: GLX: Failed to create context:
# GLXBadFBConfig" on some driver setups.
# =============================================================================
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$(pwd)"

# single source of truth: src/ui/app.nim's AppVersion (main.nim re-exports it)
VERSION="$(grep -m1 'AppVersion\* = "' src/ui/app.nim | sed 's/.*"\(.*\)".*/\1/' || true)"
[ -n "$VERSION" ] || VERSION="1.0.0"

BUILD_TYPE=release
PACKAGE=1
RUN_SELFTEST=0
RUN_SMOKE=0
INSTALL_SYS=1
BUILD_WAYLAND=0
DO_INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --debug) BUILD_TYPE=debug ;;
    --no-package) PACKAGE=0 ;;
    --selftest) RUN_SELFTEST=1 ;;
    --smoke) RUN_SMOKE=1 ;;
    --no-install) INSTALL_SYS=0 ;;
    --install) DO_INSTALL=1 ;;
    --wayland) BUILD_WAYLAND=1 ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (try --help)"; exit 2 ;;
  esac
done

msg() { printf '\e[1;32m==>\e[0m %s\n' "$*"; }
die() { printf '\e[1;31merror:\e[0m %s\n' "$*" >&2; exit 1; }

# passq <string>: single-quote a flag value for Nim's linker invocation.
# Nim splices --passL/--passC values VERBATIM into the gcc command line and
# runs that line through `sh -c` — it adds no quoting of its own.  A project
# path containing spaces or parentheses ("…/gba-tileset-studio-nim (1)/",
# as browsers name duplicate downloads) therefore reached the shell as bare
# tokens and killed the final link with:
#     sh: -c: line 1: syntax error near unexpected token `('
# Wrapping path-like values in single quotes keeps each one a single shell
# token no matter what the directory is called.
passq() {
  local s=$1
  s=${s//\'/\'\\\'\'}
  printf "'%s'" "$s"
}

# ------------------------------------------------------- system dependencies
# Detect the distro's package manager and, when allowed, install the build
# toolchain and X11/OpenGL dev headers. Idempotent: only runs when something
# is actually missing.
NIM_VERSION="2.2.4"
# raylib OpenGL API — 2.1 for maximum driver compatibility (see header note)
RAYLIB_GRAPHICS=GRAPHICS_API_OPENGL_21

pkg_mgr=""
if   command -v apt-get >/dev/null 2>&1; then pkg_mgr=apt
elif command -v dnf     >/dev/null 2>&1; then pkg_mgr=dnf
elif command -v pacman  >/dev/null 2>&1; then pkg_mgr=pacman
elif command -v zypper  >/dev/null 2>&1; then pkg_mgr=zypper
fi

sys_pkgs() {  # $1..$4 = package lists for apt / dnf / pacman / zypper (space-separated).
  # The list variables are deliberately UNQUOTED: word splitting must turn
  # them into one argument per package — quoted, pacman/apt/dnf would look
  # for a single package literally named "base-devel curl xz …".
  case "$pkg_mgr" in
    apt)    $SUDO apt-get update -qq && $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $1 ;;
    dnf)    $SUDO dnf install -y -q --refresh $2 ;;
    pacman) $SUDO pacman -Syu --needed --noconfirm $3 ;;
    zypper) $SUDO zypper -n --gpg-auto-import-keys refresh && $SUDO zypper -n install $4 ;;
    *)      die "no supported package manager (apt/dnf/pacman/zypper) — install deps manually, see README" ;;
  esac
}
SUDO="sudo"
[ "$(id -u)" = 0 ] && SUDO=""

have_cc=0
if command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1; then have_cc=1; fi
have_make=0
if command -v make >/dev/null 2>&1; then have_make=1; fi
have_xlib=1
for h in X11/Xlib.h X11/Xlib-xcb.h X11/extensions/Xrandr.h X11/extensions/XInput2.h \
         X11/extensions/Xcursor.h X11/extensions/Xinerama.h GL/gl.h; do
  found=0
  for d in /usr/include /usr/X11R6/include /usr/local/include; do
    [ -f "$d/$h" ] && found=1
  done
  [ "$found" = 1 ] || have_xlib=0
done

# Wayland dev bits (only relevant with --wayland)
have_wayland=1
command -v wayland-scanner >/dev/null 2>&1 || have_wayland=0
command -v pkg-config  >/dev/null 2>&1 || have_wayland=0
pkg-config --exists wayland-client xkbcommon 2>/dev/null || have_wayland=0
if [ "$BUILD_WAYLAND" = 1 ] && [ "$have_wayland" = 0 ]; then have_xlib=0; fi  # force the installer below

if [ "$INSTALL_SYS" = 1 ] && { [ "$have_cc" = 0 ] || [ "$have_make" = 0 ] || [ "$have_xlib" = 0 ]; }; then
  [ -n "$pkg_mgr" ] || die "cannot auto-install: no supported package manager found. Install gcc/make + X11/OpenGL headers manually (see README), or pass a custom RAYLIB_CFLAGS."
  msg "installing build toolchain + X11/OpenGL dev headers via $pkg_mgr (may ask for your sudo password)"
  if [ "$pkg_mgr" = pacman ]; then
    msg "pacman: syncing repos with -Syu — Arch requires a full sync+upgrade before installing (other system packages may be updated)"
  fi
  # --wayland pulls in the native Wayland backend deps as well
  APT_LIST="build-essential curl xz-utils ca-certificates pkg-config libgl-dev libx11-dev libxrandr-dev libxi-dev libxcursor-dev libxinerama-dev"
  DNF_LIST="@development-tools curl xz pkgconf-pkg-config mesa-libGL-devel libX11-devel libXrandr-devel libXi-devel libXcursor-devel libXinerama-devel"
  PAC_LIST="base-devel curl xz pkgconf libx11 libxrandr libxi libxcursor libxinerama libglvnd"
  ZYP_LIST="curl xz pkg-config pattern:devel_basis Mesa-libGL-devel libX11-devel libXrandr-devel libXi-devel libXcursor-devel libXinerama-devel"
  if [ "$BUILD_WAYLAND" = 1 ]; then
    APT_LIST="$APT_LIST libwayland-dev libxkbcommon-dev wayland-protocols"
    DNF_LIST="$DNF_LIST wayland-devel libxkbcommon-devel wayland-protocols-devel"
    PAC_LIST="$PAC_LIST wayland libxkbcommon wayland-protocols"
    ZYP_LIST="$ZYP_LIST libwayland-client-devel libxkbcommon-devel wayland-protocols"
  fi
  if ! sys_pkgs "$APT_LIST" "$DNF_LIST" "$PAC_LIST" "$ZYP_LIST"
  then
    if [ "$pkg_mgr" = pacman ]; then
      echo "hint: run 'sudo pacman -Syu' once yourself to check mirrors/keyring, then re-run ./build.sh" >&2
    fi
    die "package installation failed — install the packages listed in README.md manually and re-run"
  fi
fi

# ------------------------------------------------------------- Nim bootstrap
find_nim() {
  if   command -v nim >/dev/null 2>&1; then       command -v nim
  elif [ -x "$ROOT/.tools/nim/bin/nim" ]; then     echo "$ROOT/.tools/nim/bin/nim"
  elif [ -x "$HOME/.nimble/bin/nim" ]; then       echo "$HOME/.nimble/bin/nim"
  elif [ -x "/usr/local/bin/nim" ]; then          echo "/usr/local/bin/nim"
  else echo ""; fi
}

NIM="$(find_nim)"
if [ -z "$NIM" ]; then
  msg "Nim not found — downloading official prebuilt Nim $NIM_VERSION into ./.tools/nim (no root needed)"
  command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 \
    || die "neither curl nor wget available — install one first (sudo apt install curl)"
  mkdir -p .tools
  TARBALL="nim-$NIM_VERSION-linux_x64.tar.xz"
  URL="https://nim-lang.org/download/$TARBALL"
  if command -v curl >/dev/null 2>&1; then
    curl -fSL --retry 3 -o ".tools/$TARBALL" "$URL" || die "download failed: $URL"
  else
    wget -q --tries=3 -O ".tools/$TARBALL" "$URL" || die "download failed: $URL"
  fi
  rm -rf ".tools/nim-$NIM_VERSION" .tools/nim
  tar -xJf ".tools/$TARBALL" -C .tools
  mv ".tools/nim-$NIM_VERSION" .tools/nim
  NIM="$ROOT/.tools/nim/bin/nim"
  "$NIM" --version >/dev/null 2>&1 || die "downloaded Nim is not runnable"
  msg "Nim $NIM_VERSION installed locally at .tools/nim"
fi
msg "nim: $($NIM -v 2>/dev/null | head -1)"

# ---------------------------------------------------------------- tool checks
msg "checking tools"
command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1 || die "gcc/cc not found (re-run without --no-install, or install build-essential)"
command -v make >/dev/null 2>&1 || die "make not found (re-run without --no-install)"
if [ "$have_xlib" = 0 ] && [ -z "${RAYLIB_CFLAGS:-}" ]; then
  # last chance: a sysroot provided via RAYLIB_CFLAGS is honoured later
  for d in /usr/include /usr/X11R6/include /usr/local/include; do
    [ -f "$d/X11/Xlib.h" ] && have_xlib=1
  done
fi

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

msg "compiling raylib (static, $RAYLIB_GRAPHICS$( [ "$BUILD_WAYLAND" = 1 ] && echo ' +Wayland backend' ))"
RL_STAMP=".build/raylib-config.txt"
RL_NEED_BUILD=0
[ -f .build/raylib/libraylib.a ] || RL_NEED_BUILD=1
RL_STAMP_VAL="$(cat "$RL_STAMP" 2>/dev/null || true)"
[ "$RL_STAMP_VAL" = "$RAYLIB_GRAPHICS:$BUILD_WAYLAND" ] || RL_NEED_BUILD=1
if [ "$RL_NEED_BUILD" = 1 ]; then
  if [ "$have_xlib" = 0 ] && [ -z "${RAYLIB_CFLAGS:-}" ]; then
    die "X11 headers not found — re-run without --no-install so they can be installed"
  fi
  # make does not notice that CFLAGS (-D_GLFW_WAYLAND / -DGRAPHICS_API_*)
  # changed — stale .o files from a previous configuration would be reused
  # silently. Wipe them whenever the configuration differs from the stamp.
  if [ -n "$RL_STAMP_VAL" ] && [ "$RL_STAMP_VAL" != "$RAYLIB_GRAPHICS:$BUILD_WAYLAND" ]; then
    msg "raylib configuration changed — cleaning previous objects"
    make -C .build/raylib clean > /dev/null 2>&1 || rm -f .build/raylib/*.o
  fi
  RL_CFLAGS="${RAYLIB_CFLAGS:-}"
  RL_WAYLAND=FALSE
  if [ "$BUILD_WAYLAND" = 1 ]; then
    RL_WAYLAND=TRUE
    command -v wayland-scanner >/dev/null 2>&1 || die "--wayland: wayland-scanner not found (install libwayland-dev + wayland-protocols, or drop --wayland)"
    RL_CFLAGS="$RL_CFLAGS $(pkg-config --cflags wayland-client wayland-cursor wayland-egl xkbcommon 2>/dev/null || true)"
  fi
  make -C .build/raylib -j"$(nproc 2>/dev/null || echo 2)" \
    PLATFORM=PLATFORM_DESKTOP RAYLIB_LIBTYPE=STATIC RAYLIB_RELEASE_PATH=. \
    RAYLIB_SRC_PATH=. \
    GRAPHICS="$RAYLIB_GRAPHICS" \
    GLFW_LINUX_ENABLE_X11=TRUE GLFW_LINUX_ENABLE_WAYLAND="$RL_WAYLAND" \
    CUSTOM_CFLAGS="$RL_CFLAGS" \
    > .build/raylib-build.log 2>&1 || { tail -30 .build/raylib-build.log; die "raylib build failed"; }
  echo "$RAYLIB_GRAPHICS:$BUILD_WAYLAND" > "$RL_STAMP"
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
  --threads:On
  --path:src
  --path:third_party/zippy/src
  --path:third_party/nimpng
  --nimcache:.build/nimcache-app
  --passL:"$(passq "$ROOT/.build/raylib/libraylib.a")"
  --passL:"$(passq "${LINKS[X11]}")" --passL:"$(passq "${LINKS[Xrandr]}")" --passL:"$(passq "${LINKS[Xi]}")"
  --passL:"$(passq "${LINKS[Xcursor]}")" --passL:"$(passq "${LINKS[Xinerama]}")" --passL:"$(passq "${LINKS[GL]}")"
  --passL:"-lm" --passL:"-lpthread" --passL:"-ldl" --passL:"-lrt"
)
if [ "$BUILD_TYPE" = release ]; then
  NIMFLAGS+=(-d:release --opt:speed)
else
  NIMFLAGS+=(-d:debug --stackTrace --lineTrace --excessiveStackTrace:off)
fi
if [ "$BUILD_WAYLAND" = 1 ]; then
  if pkg-config --exists wayland-client wayland-cursor wayland-egl xkbcommon 2>/dev/null; then
    WL_LIBS="$(pkg-config --libs wayland-client wayland-cursor wayland-egl xkbcommon)"
  else
    WL_LIBS="-lwayland-client -lwayland-cursor -lwayland-egl -lxkbcommon"
  fi
  for l in $WL_LIBS; do NIMFLAGS+=(--passL:"$(passq "$l")"); done
  msg "wayland link libs: $WL_LIBS"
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
    if ! DISPLAY=:99 ./build/gba-tileset-studio --screenshot .build/smoke.png          --frames 30 2>&1 | grep -q "screenshot saved"; then
      kill $XVFB_PID 2>/dev/null || true
      die "GUI smoke test failed"
    fi
    kill $XVFB_PID 2>/dev/null || true
    msg "smoke ok: .build/smoke.png"
  else
    echo "Xvfb not found — skipped (install xvfb to run the GUI smoke test)"
  fi
fi

# ------------------------------------------------------- user-local install
# build.sh --install: binary + .desktop entry + hicolor icon + .tilesetproj
# MIME association, all under $HOME/.local (no root required)
if [ "$DO_INSTALL" = 1 ]; then
  msg "installing to user-local directories (~/.local)"
  BIN_DIR="$HOME/.local/bin"
  APP_DIR="$HOME/.local/share/applications"
  ICON_DIR="$HOME/.local/share/icons/hicolor/128x128/apps"
  MIME_DIR="$HOME/.local/share/mime/packages"
  mkdir -p "$BIN_DIR" "$APP_DIR" "$ICON_DIR" "$MIME_DIR"
  install -m 755 build/gba-tileset-studio "$BIN_DIR/gba-tileset-studio"
  if [ -f assets/icon.png ]; then
    install -m 644 assets/icon.png "$ICON_DIR/gba-tileset-studio.png"
  else
    die "assets/icon.png missing — install needs the icon"
  fi
  cat > "$APP_DIR/gba-tileset-studio.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=GBA Tileset Studio
GenericName=Tileset editor
Comment=Design pokeemerald-expansion metatile tilesets (native port)
Exec=$BIN_DIR/gba-tileset-studio %f
Icon=gba-tileset-studio
Terminal=false
Categories=Development;Graphics;
MimeType=application/x-gba-tileset-studio;
Keywords=gbA;tileset;metatile;porymap;pokeemerald;pixel;
DESKTOP
  cat > "$MIME_DIR/application-x-gba-tileset-studio.xml" <<MIMEXML
<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="application/x-gba-tileset-studio">
    <comment>GBA Tileset Studio project</comment>
    <glob pattern="*.tilesetproj"/>
  </mime-type>
</mime-info>
MIMEXML
  # validate + refresh the desktop databases where the tools exist
  if command -v desktop-file-validate >/dev/null 2>&1; then
    desktop-file-validate "$APP_DIR/gba-tileset-studio.desktop" \
      || die "desktop-file-validate rejected the .desktop entry"
    msg ".desktop entry validated"
  fi
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APP_DIR" 2>/dev/null || true
  command -v update-mime-database >/dev/null 2>&1 && update-mime-database "$HOME/.local/share/mime" 2>/dev/null || true
  msg "installed: $BIN_DIR/gba-tileset-studio"
  msg "installed: $APP_DIR/gba-tileset-studio.desktop"
  msg "installed: $ICON_DIR/gba-tileset-studio.png + .tilesetproj MIME type"
  msg "log out/in (or run the app once) so the menu entry and file association appear"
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
