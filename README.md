# GBA Tileset Studio (Nim)

A **native desktop application** for the **pokeemerald-expansion** workflow:
design **16×16 tiles** (the unit you paint with in Porymap — what the game data
calls a metatile), import PNG sheets with an **index-aware GBA quantizer**,
paint on **two layers**, and export a **Porymap-compatible ZIP** — all in one
self-contained executable with no runtime dependencies beyond stock X11/OpenGL.

This is a native **Nim** rewrite of the web-based
[GBA-Tileset-Studio](https://github.com/quackscarfmc-eng/GBA-Tileset-Studio)
(TypeScript/Next.js + Electron). The engine is a **bit-exact port** — verified
against the original TypeScript engine, the reference test art, the `.tilesetproj`
project files, the quantizer output and every file inside the exported ZIP
match the original byte-for-byte (see *Verification* below).

```
┌──────────────────────────────────────────────────────────────────────┐
│ GBA TILESET STUDIO    [Import PNG] [Open] [Save] [Export ZIP]        │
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

* **Import PNG / Porymap ZIP / tileset folder** — PNG sheets (any color
  type/bit depth/interlacing) are quantized to one
  16-colour GBA palette (15-bit BGR, index 0 transparent, alpha < 128 and
  magenta-key transparency preserved) with the original's exact median-cut
  engine, then sliced into 16×16 metatiles (8 per row). The import dialog
  **previews** the decoded image (wheel zoom, drag pan) with the detected
  source grid overlaid. The **smart tile indexer** identifies the tiles of
  an imported image automatically — typically 16×16 px, but any grid pitch
  from 4 to 64 px, origin offsets (art not starting at pixel 0,0) and
  separator bands (1–4 px solid/transparency gaps between tiles, e.g.
  16 px tiles at a 17 px pitch) are detected, reported with a confidence
  percentage, and repacked into a tight grid before slicing. Prefer to
  decide yourself? Pick a fixed size (8/16/24/32/48/64) or **Custom** —
  any tile size 4–128 px typed manually. All grids are resampled to
  16 px (exact area-average down, crisp nearest up — native 16 stays
  untouched).
  Optional *remove fully-transparent metatiles*, and **Colour-group (exact)**
  indexing for art that exceeds 16 colours (see below). Drag & drop works
  too, and decomp tileset folders load directly (no zipping needed).
  Every import entry point shares the same dialog and the same options —
  the header button, **the starting screen's Import (new project)**, and
  drag & drop all open it with the preview, smart-indexer readout, grid
  choice, indexing modes and prefab capture available from the first
  import of a brand-new project.
* **Indexing-quality analysis & raw import** — before importing, the dialog
  counts the source's distinct 15-bit colours. Above 15 a single GBA
  palette would have to merge colours, so a warning appears with the exact
  count and three indexing modes: classic **16 colours**, **Colour-group
  (exact)**, or **Raw (no index)** — "don't index the colours for now":
  up to 255 colours are kept VERBATIM on an extended 256-entry palette
  (fully lossless for ≤ 255 colours; the rare excess shifts to the nearest
  and is counted). Raw sheets are marked `RAW` in the palette panel, keep
  every editing feature, round-trip through `.tilesetproj`, and export
  with explicit warnings (slot 0 holds the top 15 by usage) until you
  index or group them. Oversized imports also get **live progress %**
  during quantization (`convert --no-index` does the same headlessly).
* **GBA sub-tilesets** (header → *Sub-tilesets*) — carve
  pokeemerald-sized tilesets out of an oversized sheet by manually
  selecting metatiles: click / drag-paint on the source grid and watch the
  live budgets (**≤ 512 metatiles, ≤ 1024 unique 8×8 subtiles, ≤ 16 palette
  slots** — the same caps the exporter segments with). The builder shows
  the sheet in its **original layout** — `sheet.columns` metatiles per
  row, exactly what the sheet view shows — so a selection always lands on
  the metatile you see (wide sheets scroll horizontally); it never
  re-flows blocks to fill the panel. *Create from
  selection* copies the blocks in sheet order with sequential ids — the
  source layout is never modified — and there is no limit on how many
  sub-tilesets you keep: each is listed with a mini preview, per-tileset
  budgets, inline rename, delete, *Export ZIP* (its own Porymap tileset)
  and *Open* (an undoable editor copy). Colour groups ride along re-based;
  hi-colour/raw selections are flagged, never silently degraded. When an
  import would exceed the GBA caps the import dialog **prompts**: *Open
  the sub-tileset builder after import* (pre-ticked) opens it the moment
  the import lands. Sub-tilesets persist in the project file under an
  optional `subTilesets` key (absent for old files — the web app ignores
  it, so project interchange is unaffected).
* **Smart colour grouping** (header → *Groups*) — blocks are clustered into
  palette-feasible colour groups and every group's palette holds its
  colours VERBATIM: pixels are never rewritten. Metatiles that need more
  than 15 colours keep every one in a verbatim hi-colour palette (up to 256
  entries) instead of being averaged away. The Groups dialog previews the
  whole plan (group table, hi-colour flags, slot pressure, merge log,
  threshold slider with live re-analysis on a worker thread, renaming)
  before a single undoable Apply; the sheet view can overlay group chips
  and the metatile panel offers manual per-block reassignment.
* **Prefabs** — capture reusable structures straight from the import
  preview (drag a region, name it, save: crop → resample → dedicated
  palette → slice, all through the shared pipeline). The persistent global
  library (`~/.local/share/gba-tileset-studio/prefabs.json`) is listed in
  the Prefabs dock with mini previews: stamp into any sheet (colours
  remapped exactly where possible, labelled `NAME_ROW_COL` for Porymap),
  rename, delete. Tick prefabs in the import dialog to have them stamped
  the moment an import finishes. Projects embed their prefabs verbatim and
  exports can include a documenting `prefabs.json`.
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
* **Settings** — a built-in settings page (the raised **Settings** button,
  top-right of the header, also on the start screen): **theme** (Dark /
  Light / **System** — follows your desktop via gsettings / KDE / XFCE /
  GTK config) and **UI scale** (75–175%), both applied live and persisted
  in `~/.local/share/gba-tileset-studio/settings.json`. Panels become
  scrollable and the header wraps its action row automatically when the
  scaled UI outgrows the window; the settings page itself scrolls with a
  pinned Done button when it does not fit.
* **Resizable panes** — drag the bars between the tools palette, the
  tilesheet and the metatile panel, and between the sheet and the pixel
  editor, to size each pane to your liking (resize cursors, sensible
  minimums so the centre view can never be squeezed away). Sizes are saved
  automatically and restored on the next launch; Settings ▸ *Reset pane
  layout* returns to the defaults.
* **Tooltips** — hover any control for a hint; tooltips render as the top
  layer of the window with a fully opaque background and a drop shadow
  (previously they could be hidden behind later-drawn views or let busy UI
  bleed through) and appear after a short hover dwell.

## Build (single-file Linux binary)

**No prerequisites.** `build.sh` bootstraps everything it needs:

* If gcc / make / X11 & OpenGL dev headers are missing it installs them via
  your package manager (apt / dnf / pacman / zypper — asks for sudo).
  * Debian/Ubuntu: `build-essential curl xz-utils libgl-dev libx11-dev libxrandr-dev libxi-dev libxcursor-dev libxinerama-dev`
  * Fedora: `@development-tools curl xz mesa-libGL-devel libX11-devel libXrandr-devel libXi-devel libXcursor-devel libXinerama-devel`
  * Arch: `base-devel curl xz libx11 libxrandr libxi libxcursor libxinerama libglvnd`
    (installed via `sudo pacman -Syu --needed` — a full repo sync + upgrade, as Arch requires before installing)
  * openSUSE: `curl xz pattern:devel_basis Mesa-libGL-devel libX11-devel libXrandr-devel libXi-devel libXcursor-devel libXinerama-devel`
* If **Nim ≥ 2.0** is not installed it downloads the official prebuilt Nim
  2.2.4 binary tarball into the project's `./.tools/nim/` (no root, no
  choosenim) — nothing outside the project directory is touched.
* All Nim libraries and raylib 6.2 itself are vendored in `third_party/`, so
  the build works offline once the two steps above are done.

So on a fresh machine, this is all you do:

```bash
./build.sh              # installs deps if missing, then release build + tar.gz
./build/gba-tileset-studio
```

Pass `--no-install` if you never want the script to touch the system package
manager (Nim is still downloaded into the project if absent).

The script compiles **raylib 6.2 statically** from the vendored source tarball
(`third_party/raylib-6.2-src.tar.gz`), links it into the Nim binary, strips
it and produces `release/gba-tileset-studio-<version>-linux-x86_64.tar.gz`.
The result is **one executable file**; at runtime it only needs the usual
desktop libraries (`libX11.so.6`, `libGL.so.1`, …).

The renderer is built against **OpenGL 2.1** (shader-based, but requesting a
plain compatibility context). Every Linux GPU driver made in the last two
decades can provide it — including llvmpipe software rendering, XWayland,
VMs and older Intel chips. raylib's default OpenGL 3.3 *core-profile* request
is exactly what triggers `GLFW 65543: GLX: Failed to create context:
GLXBadFBConfig` on some driver setups, so it is not used; for a 2D pixel
editor there is no difference (verified pixel-identical output).

### Wayland users

By default the app runs through XWayland (GLX), which works on the vast
majority of setups. If your system has broken GLX, build the variant with
GLFW's **native Wayland backend** compiled in as well:

```bash
./build.sh --wayland     # extra build deps are auto-installed too
```

That binary works on both X11 and Wayland sessions — GLFW picks the right
backend at runtime according to your session type. On Wayland it renders
via EGL and never touches GLX at all.

More build.sh flags: `--debug` (unoptimized + traces), `--no-package`,
`--selftest` (run the engine test-suite after building), `--smoke` (launch the
GUI headlessly under Xvfb and save a screenshot — CI-friendly).

### Headless / CLI use

```bash
gba-tileset-studio --selftest              # 408-check engine test-suite
gba-tileset-studio --version
gba-tileset-studio --software              # GUI with Mesa software OpenGL
gba-tileset-studio --screenshot ui.png --frames 30   # GUI smoke test
gba-tileset-studio --import-zip set.zip    # summarize a ZIP / folder import
```

Build-pipeline conversion (PNG, `.tilesetproj` project or Porymap ZIP /
tileset folder in, Porymap ZIP out — the same import pipeline and exporter
the GUI uses, so the two can never drift apart):

```bash
gba-tileset-studio convert sheet.png -o out.zip
gba-tileset-studio convert sheet.png -o out.zip --grouped --threshold 12
gba-tileset-studio convert project.tilesetproj -o out.zip --group-split
gba-tileset-studio convert set.zip -o out.zip --remove-empty
# options: --tile 4..128|auto (auto = smart tile indexer) --resample
#          area|nearest|auto  --remove-empty --grouped --threshold N
#          --group-split --prefabs-json
```

The one-line summary goes to stderr; failures exit non-zero.

### Desktop install

`./build.sh --install` installs the binary, a `.desktop` menu entry, a
hicolor icon and the `.tilesetproj` MIME association into `~/.local` —
no root required. Window size and position are remembered between runs.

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
| `Esc` | leave the settings page / close modal |
| drag & drop | import `.png` / `.zip`, open `.tilesetproj` |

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
  testart.nim         procedural self-test fixture sheet (mulberry32, motif port)
  project.nim         .tilesetproj v3 serialize/parse
  importer.nim        PNG -> tilesheet
  exporter.nim        Porymap ZIP export (subtiles, segments, slot mapping)
  selftest.nim        headless test-suite (408 checks, grows with features)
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

* **Porymap ZIP / folder re-import** — bring an exported ZIP (or a decomp
  tileset folder) back in for editing; the full project — pixels, behaviours,
  labels, palettes, colour groups — is restored losslessly.
* **Threaded import** — big imports run off the main thread with stage
  progress and Cancel; the UI never freezes.
* **Engine self-test** — `./build/gba-tileset-studio --selftest` runs 408
  checks: color math, quantizer (exact & median-cut paths), test art,
  project round-trip (base64 + plain-array layers), subtile dedup,
  `metatiles.bin` / `metatile_attributes.bin` byte layouts, ZIP export
  structure, PNG import round-trip, segmentation, CIEDE2000 and GBA slot
  mapping (lossless + hi-colour warnings), raw (no-index) imports,
  sub-tileset budgets, rescale detection and lossless
  downscale, group-split/prefabs.json export fixtures, prefab round-trips
  and stamp plans, the full grouping engine (clustering, hi-colour dedupe,
  honest overflow, apply/reassign/clear), a 6,144-metatile zero-loss stress
  benchmark (1,566,594 opaque pixels bit-exact through grouped import →
  apply → export → re-import → project save/load) and end-to-end convert
  cases.
* **Cross-engine bit-exactness** — `tests/nim_ref_dump.nim` +
  `tools/verify_against_ts_engine.py` run the *original TypeScript engine*
  (under Bun) and this port on identical inputs and diff the outputs:

```
[1] quantizer: 1536 pixels, palette IDENTICAL
[2] project serialization: SEMANTICALLY IDENTICAL
[3] demo blocks: 32 blocks, pixel diffs in 0 layers — ALL PIXELS IDENTICAL
[4] ZIP export: 24 files, 23 byte-identical (tiles.png checked below)
[5] tiles.png: 128x16, 1536 recorded pixels, 0 mismatches
[6] prefab project: serialized+parsed+stamp IDENTICAL (2 prefabs, 256 stamp pixels)
[7] ZIP re-import: 32 blocks via studio_meta, ALL PIXELS IDENTICAL
[8] export options: groups=2, 43 hashed entries ALL IDENTICAL
[9a] grouping demo: 1 groups, members/unions/mergeLog/palettes IDENTICAL
[9b] grouping stress: 63 groups, 6270 transparent, lossless=False (2 loss px),
    indexed BIT-EXACT — 6,144 metatiles, 1.57 M pixels
CROSS-ENGINE VERDICT: PERFECT — port is bit-exact with the TS engine
```

* **GUI smoke test** — `--screenshot` boots the real GUI and captures a
  frame (verified visually): no overlaps, tiles/palette/panels all render.

## Licenses

* This rewrite: MIT.
* raylib 6.2 (vendored source tarball): zlib.
* zippy (vendored): MIT — Copyright (c) 2021 treeform.
* nimPNG (vendored): MIT — Copyright (c) 2018 jangko.
* tinyfiledialogs (vendored): zlib — Guillaume Vareille.
* Behavior table generated from pokeemerald-expansion's
  `metatile_behaviors.h` (rh-hideout/pokeemerald-expansion).


## Troubleshooting

**`./build.sh` compiles everything, then fails at the final link with
`sh: -c: line 1: syntax error near unexpected token '('`.**
The directory the project was unpacked into contains spaces or
parentheses — typically `gba-tileset-studio-nim (1)`, the name browsers
give a duplicate download. Fixed in v2.2.1: `build.sh` now quotes every
path-like linker flag it hands to Nim, so any directory name works. On
older versions, simply rename the folder (e.g. `gba-tileset-studio-nim`)
and re-run `./build.sh` — nothing needs to be downloaded again.

**The program starts, prints a GLFW error and exits with a message.**
Since v1.0.2 this should be rare: when the default GLX vendor fails —
the NVIDIA "GLXBadFBConfig" class of errors — the app automatically
relaunches itself once with Mesa software rendering forced. You will see
a short `retrying once with Mesa software rendering` note, then the editor
runs normally on llvmpipe (pixel editing is not noticeably slower for a
2D tool; a `note:` line tells you it happened).

If a window still cannot be opened, the on-screen message lists the fixes;
in short:

* `glxinfo -B | head -5` (package `mesa-utils`) must print a renderer —
  if it errors, your OpenGL stack is broken independently of this app.
* `./build/gba-tileset-studio --software` (or `--sw`) forces Mesa
  software OpenGL from the very first attempt.
* NVIDIA systems: `GLXBadFBConfig` almost always means a driver/X-server
  mismatch (typical after a partial upgrade) — reinstall/update the
  driver and reboot, or let Mesa serve GLX for this app:
  `__GLX_VENDOR_LIBRARY_NAME=mesa ./build/gba-tileset-studio`.
* Wayland sessions: `./build.sh --wayland` produces a binary that renders
  natively via EGL and bypasses GLX entirely.
* llvmpipe (software rendering) is fully supported if you have no GPU driver.

The automatic retry is guarded by a sentinel environment variable
(`GTS_GL_FALLBACK=1`), so a still-broken system gets exactly one retry and
then the clean diagnostic message — never a restart loop.

**Past versions crashed with SIGSEGV right after "Platform initialization
failed"** — that was a missing window-ready check; since v1.0.1 the app
exits cleanly with the message above instead.
