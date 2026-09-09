#!/usr/bin/env bash
# ============================================================================
# GBA Tileset Studio — one-shot desktop build (Linux / Cachy OS first-class).
#
# Produces:
#   dist-desktop/GBA Tileset Studio-<version>-x64.AppImage   ← double-click run
#   dist-desktop/GBA Tileset Studio-<version>-x64.tar.gz     ← portable fallback
#
# Prerequisites: bun (or node+npm), ~1.5 GB free disk, internet access for
# first-run downloads (Electron binaries). No system packages needed.
# Usage:   bash scripts/build-desktop.sh
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
step() { bold "==> $*"; }

PKG_MGR="bun"
command -v bun >/dev/null 2>&1 || PKG_MGR="npm"

step "1/8  Installing dependencies ($PKG_MGR)"
if [ "$PKG_MGR" = "bun" ]; then bun install; else npm ci; fi

# Fail fast: validate electron-builder.yml BEFORE spending minutes on the
# Next.js production build (schema errors would otherwise only surface at
# step 6). Uses electron-builder's own validator.
step "2/8  Validating electron-builder.yml"
if [ "$PKG_MGR" = "bun" ]; then bun scripts/validate-desktop-config.mjs; else node scripts/validate-desktop-config.mjs; fi

step "3/8  Building the Next.js standalone bundle (production)"
# package.json "build" already copies .next/static + public into the
# standalone output — exactly the layout electron-builder ships.
if [ "$PKG_MGR" = "bun" ]; then bun run build; else npm run build; fi

# Defensive re-copy (no-op when the npm script already did it).
mkdir -p .next/standalone/.next .next/standalone/public
cp -r .next/static .next/standalone/.next/ 2>/dev/null || true
cp -r public/. .next/standalone/public/ 2>/dev/null || true

# Stage the standalone bundle one level deeper (.next/desktop-server/bundle/).
# electron-builder's file filter silently drops a TOP-LEVEL node_modules from
# every extraResources copy; nesting the payload under bundle/ moves
# node_modules off the copy root so it ships intact (see electron-builder.yml).
step "4/8  Staging the server bundle for packaging"
rm -rf .next/desktop-server
mkdir -p .next/desktop-server
# cp -a preserves the symlinks Next emits inside the standalone output
cp -a .next/standalone/. .next/desktop-server/bundle/

step "5/8  Verifying the staged bundle"
node -e "
const {resolveStandaloneServer}=require('./desktop/server-manager.cjs');
const fs=require('fs'), path=require('path');
const script=resolveStandaloneServer('.next/desktop-server');
const nm=path.join(path.dirname(script),'node_modules');
if(!fs.existsSync(nm)) throw new Error('staged bundle has no node_modules next to '+script+' — the packaged server could not start');
console.log('   staged server.js →', script);
"

step "6/8  Packaging with electron-builder (AppImage + tar.gz)"
bunx electron-builder --config electron-builder.yml --publish never

# Fail the BUILD — not the user's first double-click — if the packaged bundle
# is missing or incomplete. Any drift here means the artifacts are broken.
step "7/8  Verifying the packaged bundle"
node -e "
const {resolveStandaloneServer}=require('./desktop/server-manager.cjs');
const fs=require('fs'), path=require('path');
const script=resolveStandaloneServer('dist-desktop/linux-unpacked/resources/server');
const nm=path.join(path.dirname(script),'node_modules');
if(!fs.existsSync(nm)) throw new Error('packaged bundle has no node_modules next to '+script+' — packaging dropped it; see docs/DESKTOP.md → Packaging-config invariants');
console.log('   packaged server.js →', script);
"

step "8/8  Done. Artifacts:"
ls -lh dist-desktop/ | awk 'NR>1 {print "   " $9 "  (" $5 ")"}'
bold "Run it:   ./dist-desktop/GBA\\ Tileset\\ Studio-*-x86_64.AppImage"
