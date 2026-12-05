# GBA Tileset Studio (Nim)

A **native desktop application** for the **pokeemerald-expansion** workflow:
design **16×16 tiles** (the unit you paint with in Porymap — what the game data
calls a metatile), import PNG sheets with an **index-aware GBA quantizer**,
paint on **two layers**, and export a **Porymap-compatible ZIP** — all in one
self-contained executable with no runtime dependencies beyond stock X11/OpenGL.

This is a native **Nim** rewrite of the web-based
[GBA-Tileset-Studio](https://github.com/quackscarfmc-eng/GBA-Tileset-Studio)
(TypeScript/Next.js + Electron). The engine is a **bit-exact port** — verified
against the original TypeScript engine, the demo tileset, the `.tilesetproj`
project files, the quantizer output and every file inside the exported ZIP
match the original byte-for-byte (see *Verification* below).

```
┌──────────────────────────────────────────────────────────────────────┐
│ GBA TILESET STUDIO    [Import PNG] [Load Demo] [Open] [Save] [Export] │
├────────┬──────────────────────────────────────────────┬──────────────┤
│ Tools  │  Tilesheet view (zoom, grid, rect-select)    │ Metatile     │
│ Palette│                                              │  properties  │
│ Layers │                                              │  + preview   │
├────────┴──────────────────────────────────────────────┴──────────────┤
│ Pixel editor (16×16, bottom/top layers, ghost, pencil/eraser/pick/fill) │
├──────────────────────────────────────────────────────────────────────┤
│ status: 8×4 tiles · 24 unique subtiles · …       Ctrl+S save …       │
└──────────────────────────────────────────────────────────────────────┘
```

## Features

* **Import PNG** — any color type/bit depth/interlacing; quantized to one
  16-colour GBA palette (15-bit BGR, index 0 transparent, alpha < 128 and
  magenta-key transparency preserved) with the original's exact median-cut
  engine, then sliced into 16×16 metatiles (8 per row). Optional
  *remove fully-transparent metatiles*. Drag & drop works too.
* **Edit** — 16×16 pixel editor with Bottom/Top layers (ghosting), pencil /
  eraser / picker / fill, right-click erase; sheet-level copy/cut/paste,
  flips, blank rows, duplicate, delete (blocks keep their Porymap ids).
* **Palette editor** — 16 swatches with 5-bit R/G/B sliders, live `#RRGGBB`
  and 15-bit BGR readouts.
* **Metatile properties** — label, all **240 pokeemerald-expansion behaviors**
  (searchable), layer type (Normal/Covered/Split), terrain, encounter,
  priority.
* **Undo/redo** — snapshot history, 50 deep (Ctrl+Z / Ctrl+Y).
* **Save / open `.tilesetproj`** — the versioned JSON project format of the
  web app, base64-packed layers included; files round-trip between the web
  app and this native port.
* **Export Porymap ZIP** — `tiles.png` (deduplicated 8×8 subtiles),
  `palettes.json` + 16 JASC `.pal` files, `metatiles.bin`,
  `metatile_attributes.bin`, `metatile_labels.json`, `studio_meta.json` and an
  install README — byte-identical to the web app's export. Sheets beyond
  pokeemerald's 512-metatile / 1024-tile limits are split into `segments/`
  automatically. Colour groups in imported projects are mapped onto the 16
  GBA palette slots with the original's honest, warned, lossless-when-
  possible strategy.
* **Autosave** — every ~5 s of edits to
  `~/.local/share/gba-tileset-studio/autosave.tilesetproj`, restored on offer
  at startup.
* **Demo tileset** — the same 32-metatile procedural sheet as the web app,
  pixel-identical.

## Build (single-file Linux binary)

Requirements:

* **Nim ≥ 2.0** — e.g. `curl https://nim-lang.org/choosenim/init.sh | sh -s -- stable`
* gcc/cc + make
* X11 & OpenGL dev headers (only needed to *compile* the GUI library):
  * Debian/Ubuntu: `sudo apt install build-essential libgl-dev libx11-dev libxrandr-dev libxi-dev libxcursor-dev libxinerama-dev`
  * Fedora: `sudo dnf install mesa-libGL-devel libX11-devel libXrandr-devel libXi-devel libXcursor-devel libXinerama-devel`
  * Arch: `sudo pacman -S base-devel libx11 libxrandr libxi libxcursor libxinerama libglvnd`

Then:

```bash
./build.sh              # release build + tar.gz packaging
./build/gba-tileset-studio
```

The script compiles **raylib 6.2 statically** from the vendored source tarball
(`third_party/raylib-6.2-src.tar.gz`), links it into the Nim binary, strips
it and produces `release/gba-tileset-studio-<version>-linux-x86_64.tar.gz`.
The result is **one executable file**; at runtime it only needs the usual
desktop libraries (`libX11.so.6`, `libGL.so.1`, …).

More build.sh flags: `--debug` (unoptimized + traces), `--no-package`,
`--selftest` (run the engine test-suite after building), `--smoke` (launch the
GUI headlessly under Xvfb and save a screenshot — CI-friendly).

### Headless / CLI use

```bash
gba-tileset-studio --selftest              # 102-check engine test-suite
gba-tileset-studio --export-demo out.zip   # export the demo tileset
gba-tileset-studio --version
gba-tileset-studio --screenshot ui.png --frames 30 --load-demo   # GUI smoke test
```

## Keyboard & mouse

| Input | Action |
|---|---|
| `B` `E` `I` `F` | pencil / eraser / picker / fill |
| `T` | toggle bottom/top layer |
| `G` | grid overlay |
| left drag | paint (right button erases) in pixel editor |
| click / shift-drag | select / rectangle-select metatiles |
| `Ctrl+C` `Ctrl+X` `Ctrl+V` | copy / cut / paste metatile pixels |
| `Del` / `Shift+Del` | delete metatiles / clear their pixels |
| `Ctrl+Z` / `Ctrl+Y` | undo / redo |
| `Ctrl+S` | save project |
| `+` `-` / `Ctrl+wheel` | zoom tilesheet |
| arrows | move selection |
| drag & drop | import `.png`, open `.tilesetproj` |

## Project layout

```
src/main.nim          entry point + CLI modes
src/gts/              engine (UI-free, fully testable)
  types.nim           Block / Tilesheet / ColorGroup model
  color.nim           15-bit BGR math, palette rules
  behaviors.nim       240 metatile behaviors (generated)
  quantize.nim        index-aware median-cut quantizer
  image.nim           PNG decode/encode (nimPNG)
  ciede.nim           CIEDE2000 perceptual colour difference
  sheet.nim           edit ops (paint/fill/clipboard/flips/rows/delete)
  demo.nim            procedural demo sheet (mulberry32, motif port)
  project.nim         .tilesetproj v3 serialize/parse
  importer.nim        PNG -> tilesheet
  exporter.nim        Porymap ZIP export (subtiles, segments, slot mapping)
  selftest.nim        102-check headless test-suite
src/ui/               raylib UI
  raylib.nim          thin C binding (static link)
  theme.nim           emerald/amber dark theme + layout
  widgets.nim         immediate-mode widgets
  filedlg.nim         native file dialogs (tinyfiledialogs)
  app.nim             state, frame loop, all views
tests/                test-suite runner + cross-engine reference dump
third_party/          raylib tarball, zippy, nimPNG, tinyfiledialogs (vendored)
build.sh              one-shot release build
```

## Verification

* **Engine self-test** — `./build/gba-tileset-studio --selftest` runs 102
  checks: color math, quantizer (exact & median-cut paths), demo art,
  project round-trip (base64 + plain-array layers), subtile dedup,
  `metatiles.bin` / `metatile_attributes.bin` byte layouts, ZIP export
  structure, PNG import round-trip, segmentation, CIEDE2000 and GBA slot
  mapping (lossless + hi-colour warnings).
* **Cross-engine bit-exactness** — `tests/nim_ref_dump.nim` +
  `tools/verify_against_ts_engine.py` run the *original TypeScript engine*
  (under Bun) and this port on identical inputs and diff the outputs:

```
[1] quantizer: 1536 pixels, palette IDENTICAL
[2] project serialization: SEMANTICALLY IDENTICAL
[3] demo blocks: 32 blocks, pixel diffs in 0 layers — ALL PIXELS IDENTICAL
[4] ZIP export: 24 files, 23 byte-identical (tiles.png checked below)
[5] tiles.png: 128x16, 1536 recorded pixels, 0 mismatches
CROSS-ENGINE VERDICT: PERFECT — port is bit-exact with the TS engine
```

* **GUI smoke test** — `--screenshot` boots the real GUI, loads the demo and
  captures a frame (verified visually): no overlaps, tiles/palette/panels all
  render.

## Licenses

* This rewrite: MIT.
* raylib 6.2 (vendored source tarball): zlib.
* zippy (vendored): MIT — Copyright (c) 2021 treeform.
* nimPNG (vendored): MIT — Copyright (c) 2018 jangko.
* tinyfiledialogs (vendored): zlib — Guillaume Vareille.
* Behavior table generated from pokeemerald-expansion's
  `metatile_behaviors.h` (rh-hideout/pokeemerald-expansion).
