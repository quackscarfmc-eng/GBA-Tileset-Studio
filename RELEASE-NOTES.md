# v2.4.0

Import parity for the starting screen and the sub-tileset builder's
original-layout grid (all 408 self-test checks still pass):

* **The starting screen's Import now offers the same options as any
  in-project import.** The empty-state hero button previously opened a
  stripped-down modal: it skipped the preview decode and the state reset,
  so a new project created from the starting screen got no image preview,
  no source-grid / smart-indexer choice, no tile-size selection, no
  indexing modes and no prefab capture. All import entry points (header
  button, empty-state hero, drag & drop, smoke-test startup) now route
  through one shared `beginImportFromPath` that always opens the full
  dialog with a clean state: preview viewport, SOURCE GRID (smart
  indexer / native 16 / fixed sizes / custom 4–128 px), the indexing
  modes with the colour-quality warning, the GBA-limits prompt and prefab
  capture. It also fixes two latent inconsistencies: drag & drop did not
  reset the previous import's indexing mode / prefab selection, and a
  stale prefab-selection rectangle could survive into the next dialog
  (on a fresh start the default state even pre-drew a phantom 1×1
  selection on cell 0).

* **The sub-tileset builder keeps the large tileset's original layout.**
  The builder's source grid re-flowed the sheet's metatiles to fill the
  panel width (a fixed 30 px cell with an arbitrary blocks-per-row), so
  the grid you selected on did not match the sheet's real arrangement —
  the metatile you clicked could sit somewhere else in the actual sheet.
  It now draws the sheet exactly like the sheet view and the import
  dialog's prefab-capture grid: `sheet.columns` metatiles per row, each
  cell at its true sheet position (the texture lookup is a 1:1 mapping),
  with a cell size that fits the original column count (readable
  minimum, capped) and a horizontal scrollbar plus wheel-tilt scrolling
  for sheets wider than the panel. Hit-testing is inverted from the same
  layout with floor division, so clicks, drag-paint and the budget
  counters all agree with what you see. The engine was already correct
  (the source sheet is never modified); this fixes the display and
  selection layer on top of it.

# v2.3.0

Demo project removed and the import dialog's grid made fully consistent
(self-test grew from 401 to 408 checks; all 401 existing checks still pass
unchanged):

* **Demo project removed.** The "Load Demo" buttons (header + empty-state
  hero), the `Load demo tileset?` confirmation dialog, the `--export-demo`
  CLI verb and the `--load-demo` smoke-test flag are gone — the app now
  starts cleanly on its own two actions, Import PNG and Open. The
  procedural demo art survives only as an internal self-test fixture
  (`src/gts/testart.nim`), invisible to users.

* **Import dialog: grid no longer drifts while navigating — tile and
  prefab selection stay locked to the visible grid.** Two bugs fixed:
  * the wheel-zoom anchor had its sign inverted, so zooming slid the sheet
    away from the cursor instead of keeping the point under the cursor
    fixed (the "grid moves around a bit" while panning/zooming);
  * the drawn grid overlay, the drag-selection hit-testing and the prefab
    capture each used a *different* grid: the overlay drew the smart
    tile-indexer's detected grid (origin offsets, separator pitch) while
    selection/capture snapped to a plain origin-0 grid — with an offset or
  gapped sheet the selection rectangle progressively walked off the tiles
  and captured prefabs were cropped from the wrong pixels. All three now
  share one geometry (`importGridGeom`), and the capture crops the exact
  tile content (`cropCellsTight`): gaps are spanned, never captured, and
  the first tile starts at the detected origin. Cell hit-testing now uses
  floor division (a click in the margin left of the grid no longer snaps
  onto the first tile) and clamps to the real cell range so drags past an
  edge extend to the last tile. Changing the tile size or grid mode clears
  the stale selection instead of keeping one that would lie.

* **Main sheet view: Ctrl+wheel zoom no longer jumps.** The zoom anchor
  was computed in window coordinates instead of view-relative ones, so
  every zoom step shifted the sheet by `panel-width × (zoom ratio - 1)`
  pixels. The metatile under the cursor now stays under the cursor.

* **Housekeeping** (all compiler warnings from the v2.2.1 build log
  cleared): unused imports removed from `sheet`, `project`, `importer`,
  `convert`, `subtilesets`, `filedlg`; the deprecated `delete(s, a, b)` /
  `..b` spellings updated; dead code dropped (the unused legacy `doImport`
  and `gScriptWheel`); the version string is now a single constant shared
  by the CLI, header and settings page (they had drifted to 2.2.0/2.2.1).

# v2.2.1

Build-system fix — no editor functionality changed:

* **`build.sh` now works when the project directory contains spaces or
  parentheses.** If the sources were unpacked into a folder like
  `gba-tileset-studio-nim (1)` (the name browsers give a duplicate
  download), the compile succeeded but the final link failed with
  `sh: -c: line 1: syntax error near unexpected token '('`.
  Cause: Nim splices `--passL` values verbatim into the gcc command line
  and runs it through `sh -c` without adding quotes of its own, so the
  unquoted raylib/X11 library paths split into bare shell tokens.
  All path-like linker flags (`libraylib.a`, the X11/OpenGL libraries,
  the Wayland libraries) are now single-quoted on the generated command
  line, so any directory name works. Workaround for older versions:
  rename the folder so it contains no spaces/parentheses.

# v2.2.0

Manual tile-size selection and a smart tile indexer for imported images
(self-test grew from 374 to 401 checks; all 374 existing checks still pass
unchanged):

* **Smart tile indexer** — automatic tile identification on import. Instead
  of scoring six fixed candidate sizes on an origin-aligned grid, the new
  detector (`smartdetect.nim`) scans every grid pitch from 4 to 64 px and
  every grid origin offset per axis, over a per-column/per-row
  boundary-energy profile that respects transparency (alpha < 128 and the
  magenta key produce no false edges). It correctly identifies the tiles
  of an imported image — typically 16×16 px — and additionally:
  * **origin offsets**: art that does not start at pixel (0,0) is detected
    (e.g. a 16 px grid whose first tile begins at (3,5)) and the sheet is
    repacked so slicing starts exactly on tile boundaries.
  * **separator bands**: sheets whose tiles are separated by 1–4 px of
    solid colour or transparency (grid pitch = tile + gap, e.g. 16 px
    tiles at a 17 px pitch) are split into tile + gap automatically; the
    gap never lands inside a metatile. The split is confirmed by a
    second-peak analysis plus an internal-uniformity check (a separator
    column is nearly constant down the sheet), so ordinary art structure
    cannot trigger it.
  * **confidence**: every detection reports a 0–100% match shown in the
    import dialog and the import toast; flat images and ambiguous nested
    grids (e.g. uniform 8 px art inside 16 px metatiles) still fall back
    to the native 16 px grid, matching the previous contract.
  * `detectTileSize` and the CLI's `--tile auto` delegate to the smart
    indexer, so GUI and build pipelines share one detector.
* **Manual tile size** — the import dialog's source-grid dropdown gains a
  **Custom** entry: any tile size from 4 to 128 px can be typed manually
  (numeric field), overriding the detector entirely. The `convert --tile`
  option accepts the same range headlessly. The preview overlay draws the
  detected grid (origin + pitch) in smart mode and the chosen size in
  manual mode; cell counts, the GBA-limits prompt and the subtile
  estimate follow the effective grid.

# v2.1.0

Accurate preprocessing for extremely large tilesets, raw (unindexed)
imports and GBA sub-tilesets (self-test grew from 307 to 374 checks;
all 307 existing checks — including the byte-exact TS parity fixtures —
still pass unchanged):

* **Indexing-quality analysis on import** — the import dialog now scans the
  decoded image and counts its distinct 15-bit colours before anything is
  committed. Above 15 colours a single GBA palette must merge colours, so
  the dialog warns with the exact count and offers three indexing modes:
  * **16 colours** — the classic quantized import (unchanged, still
    bit-exact with the web app's median-cut engine).
  * **Colour-group (exact)** — the v2.0 grouped indexing, now a peer mode
    with its threshold slider.
  * **Raw (no index)** — *don't index the colours for now*: the palette
    keeps up to 255 colours VERBATIM in frequency order (lossless for
    ≤ 255 colours; a larger colour count keeps the 255 most frequent and
    nearest-maps the rest, honestly counted in pixels). Raw sheets are
    flagged `RAW` in the palette panel (which grows to all 256 swatches),
    round-trip through `.tilesetproj` (the sheet codec now accepts 1–256
    entry primary palettes), compact without losing colours, and export
    with explicit warnings — the raw palette is planned exactly like a
    hi-colour group (top 15 by usage per slot, every shifted pixel
    counted) instead of being silently truncated.
  * Oversized imports report **live quantization progress %** in the
    progress modal, and `convert` gains `--no-index` for pipelines.
* **GBA sub-tilesets** — carve pokeemerald-sized tilesets out of an
  oversized sheet by manually selecting metatiles:
  * The import dialog **prompts**: when the import would exceed the
    pokeemerald caps (predicted metatiles, plus an RGB-content unique-
    subtile upper bound for native-16 grids), an amber *GBA LIMITS* panel
    offers *Open the sub-tileset builder after import* — pre-ticked — and
    the builder opens the moment the import lands.
  * The builder (also always reachable via the header's *Sub-tilesets*
    button) shows the full source grid (click to toggle, drag to paint,
    All / None / Invert) with **live budgets**: metatiles ≤ 512, unique
    8×8 subtiles ≤ 1024 and palette slots ≤ 16, maintained incrementally
    via patch-refcount tables — instant even on thousand-metatile sheets.
    Creation is blocked while over budget, with the reasons listed.
  * *Create from selection* copies the selected blocks in sheet order with
    sequential ids, labels, behaviours and layers verbatim; colour groups
    ride along re-based (slot 0 stays the primary). **The source sheet is
    never modified** — the imported layout is untouched by design.
    There is **no limit** on how many sub-tilesets exist.
  * Every sub-tileset is listed with a mini preview, its budgets and
    badges (hi-colour / raw), and can be renamed, deleted, **exported as
    its own Porymap ZIP** or opened in the editor as an undoable copy.
  * Sub-tilesets persist in `.tilesetproj` under an optional `subTilesets`
    key (omitted when empty, so old files — and the web app — are
    unaffected); the sheet JSON codec moved to a single shared
    implementation so project and sub-tileset serialization can never
    drift. The parser also tolerates a partial last row (the state
    `deleteBlocks` has always produced).

# v2.0.0

The two big engines — full parity with the web application (self-test grew
from 232 to 307 checks; cross-engine verdict PERFECT including the new
grouping stage):

* **Smart colour grouping (exact colour-group indexing)** — the port of the
  original's most demanding module. Blocks are clustered into
  palette-feasible colour groups; every group's palette holds its colours
  VERBATIM — pixels are never rewritten. Metatiles over 15 unique colours get
  verbatim hi-colour palettes (up to 256 entries) instead of being averaged
  away; over-budget sheets report honest slot pressure and export maps slots
  explicitly with per-group warnings.
  * A **Groups dialog** (header → *Groups*) previews the whole plan before
    anything is committed: block grid with group chips, per-group colour
    counts and hi-colour flags, the merge log, a threshold slider with live
    re-analysis on a worker thread, group renaming and one-undoable-step
    apply / clear.
  * The sheet view gains **group chips** (*Chips* toggle) and the metatile
    panel a **Colour group** selector for manual per-block reassignment.
  * The import dialog gains **Colour-group (exact)** indexing (with its own
    threshold) — imports that far exceed 16 colours keep every pixel exact.
  * Verified two ways: the cross-engine harness runs the TS engine and this
    port on a 6,144-metatile stress sheet and diffs *everything* — member
    ids, union histograms, merge logs, palettes, 1.57 M indexed pixels —
    bit-exact; and the self-test round-trips the stress sheet through
    grouped import → apply → export ZIP → re-import → project save/load with
    **1,566,594 of 1,566,594 opaque pixels bit-exact** (~0.3 s import).
* **Prefab system** — capture, library and stamping:
  * **Capture** in the import dialog: drag a region on the source preview
    (cell-snapped, wheel zoom anchored under the cursor, right-drag pan),
    name it and *Save prefab* — the region is cropped, resampled exactly
    like the import, quantized onto its own dedicated 16-colour palette and
    sliced into blocks, all through the shared pipeline.
  * A **Prefabs dock** (bottom of the tools panel) lists the library with
    mini previews and offers **Stamp** into the current sheet (appending
    rows as needed), inline **rename** and **delete** (with confirmation).
  * **Stamp after import**: tick library prefabs in the import dialog (live
    metatile counter) and they are stamped onto the sheet the moment the
    import finishes — colours remapped (exact 15-bit first, nearest dE00
    otherwise), labelled `NAME_ROW_COL` for Porymap.
  * The library persists at `~/.local/share/gba-tileset-studio/prefabs.json`,
    merges (by id) with project-embedded prefabs on open and rides project
    save/export verbatim (the v1.3.0 preservation guarantee).
* **Fixed**: duplicating a metatile or adding a blank row on a *narrow*
  sheet (an import fewer than 8 cells wide) crashed the sheet texture
  build — rows are now tracked with the sheet's own width (the engine
  self-test covers the regression).

# v1.4.0

Import & export breadth — self-sufficient for the sheets people actually
have (self-test grew from 167 to 232 checks; cross-engine verdict PERFECT):

* **Source-tile detection & resizing** — imports default to native 16×16
  (nothing is resized without your say-so), but sheets on other grids can be
  handled: *Auto-detect* scores the standard grids (8/16/24/32/48/64 px) and
  every choice resamples each source cell to 16 px — exact area-average for
  integer downscale, crisp nearest-neighbour otherwise. A standalone
  *Resize tileset* action applies the same engine to an already-loaded
  sheet as an undoable operation.
* **Import dialog with preview** — the decoded image renders in the dialog
  (fit or zoomed, wheel control, drag panning) with the source grid
  overlaid and the remove-empty and grid controls inline; the import
  button reports the resulting metatile count.
* **Export options** — *Export colour groups as separate tilesets* writes
  each group as a palette-exact tileset folder under `groups/` (metatile
  ids re-based, mapping documented in the ZIP README) and *Include
  prefabs.json* documents the prefab library for the exported sheet. The
  fixed single-tileset path remains the default.
* **Editor & palette batch** — rotate the metatile selection 90°; per-swatch
  palette usage counts with a compact-palette action (drops unused and
  duplicate slots, colours stay exact); palette import/export in JASC `.pal`
  and GIMP `.gpl` (colours remap through the exact-match/nearest engine);
  recent projects in the header; pixel-editor zoom via Ctrl+wheel with
  middle-drag panning and shift-constrained strokes; a metatile filter box
  for the sheet view.
* **Porymap tileset folder import** — point the import at a decomp tileset
  folder (`tiles.png` + `palettes/*.pal` + `metatiles.bin` …) and it loads
  directly, no zipping required (`--import-zip` accepts folders too).
* **Desktop integration** — window size and position are remembered and
  restored (clamped to the monitor); `./build.sh --install` installs the
  binary, a `.desktop` entry, a hicolor icon and the `.tilesetproj` MIME
  association into `~/.local` — no root required.
* **Headless convert verb** — `gba-tileset-studio convert <input> -o
  <out.zip>` for build pipelines: PNG, `.tilesetproj` or Porymap ZIP/folder
  in, options-aware Porymap ZIP out (`--tile`, `--resample`,
  `--remove-empty`, `--grouped`, `--threshold`, `--group-split`,
  `--prefabs-json`), one-line summary to stderr, non-zero exit on failure.
  Uses the same import pipeline and exporter as the GUI, so the two can
  never drift apart.
* *Internal*: the 1,800-line `app.nim` was split into per-view modules
  (`src/ui/views/`) with identical behaviour, gated on screenshot-equal
  before/after runs — the foundation the v2.0.0 dialogs build on.

# v1.3.0

Fidelity and responsiveness — zero data loss and a full round-trip workflow
(every engine change proven bit-exact against the original TypeScript engine;
self-test grew from 102 to 167 checks, cross-engine verdict PERFECT):

* **Prefab preservation fixed** — saving a project no longer silently
  discards its embedded prefab library (the v1.2.0 serializer always wrote
  an empty `prefabs` array). Prefabs now round-trip through `.tilesetproj`
  save/open verbatim, and opening a project merges its prefabs into the
  global library at `~/.local/share/gba-tileset-studio/prefabs.json` (by id,
  like the web app's store). Verified field-for-field against the TS engine.
* **Porymap ZIP import** — exported ZIPs (and third-party Porymap tileset
  bundles) can be re-imported for continued editing: `studio_meta.json` v2
  restores the full project pixel-perfect (colour groups and per-block
  palette slots included), the legacy v1 format is converted, and plain
  `tiles.png` + `palettes.json` + `metatiles.bin` + `metatile_attributes.bin`
  (+ optional labels) are reconstructed bit-exactly, including u16 ref-word
  and attribute unpacking, flips and multi-palette slots. Drag & drop a
  `.zip` onto the window, use Import, or run headless:
  `gba-tileset-studio --import-zip <file.zip>`.
* **Porymap tileset folders import too** — point the import at a decomp
  tileset folder (`tiles.png` + `palettes/00.pal ...`) and it loads directly,
  no need to zip it first.
* **Threaded import with progress** — PNG imports (decode, quantize, slice)
  run on a worker thread; the import modal shows the current stage with a
  progress bar and a Cancel button, and the window stays interactive while
  large sheets quantize (a 16,384-metatile import completes with the UI
  responsive throughout). Textures upload only after the worker joins.
* **Background metatile flag** — the studio-only background flag (already
  round-tripped through projects, studio_meta and ZIP export) finally has an
  editor control: a toggle in the metatile properties pane.
* **Behavior table generator** — `tools/gen_behaviors.py` regenerates
  `src/gts/behaviors.nim` from a `metatile_behaviors.h` header (local file
  or URL); `--selftest` mode proves the committed table regenerates
  byte-identically from the bundled fixture. Updating behaviors is now a
  script run instead of a hand edit of generated code.

# v1.2.0

Resizable panes, settings polish and a batch of UI fixes found by scripted
GUI testing (every fix verified on screenshots):

* **Resizable panes** — the gaps between the tools palette, the tilesheet
  view, the metatile panel and the pixel editor are now draggable
  splitters (highlight on hover, `resize` mouse cursors, minimum sizes so
  the centre view always stays usable). Pane sizes persist in settings.json
  (stored scale-independently, so they follow UI-scale changes) and a
  **Reset pane layout** button on the settings page restores the defaults.
* **Settings button** — the settings control is now a raised, bordered
  button with a sliders icon in the top-right corner (visible on the start
  screen too), instead of a subtle underlined tab.
* **Grid toggle fixed** — the Grid button (and the Ghost, Encounter,
  Priority and checker/magenta-background toggles) silently did nothing:
  `toggle()` returned the NEW state on click while call-sites negated their
  state again, cancelling the flip. The widget now reports "clicked this
  frame" like every other button; all call sites audited and fixed.
* **Tooltips fully on top** — tooltip backgrounds are now fully opaque (busy
  UI — palette swatches, panes, the tilesheet — can no longer bleed through
  a tip) and the tip gains a drop shadow. Verified: colour tips float above
  neighbouring swatches, header-button tips float above the panes below.
* **Settings page scrolls** — at large UI scales on short windows the page
  content (theme / UI scale / pane layout / about) used to overflow the
  panel and collide with the Done button; it now scrolls (wheel + scrollbar)
  with Done pinned to the bottom-left.
* **Palette index labels readable** — swatch numbers follow the swatch's
  brightness instead of the theme text colour, so labels no longer vanish
  on near-black or near-white palette entries in either theme.
* Scripted smoke-testing: `--script "frame m x,y|frame d|frame u|frame k <key>"`
  drives the real GUI under Xvfb (clicks, drags, keys, wheel) for automated
  end-to-end UI tests.

# v1.1.0

Settings page, themes and UI scale:

* New built-in **Settings** view (header, top-right): switch the **theme**
  between Dark, Light and System. "System" probes the desktop colour scheme
  (gsettings color-scheme, KDE kreadconfig, XFCE xfconf-query, GTK
  settings.ini, $GTK_THEME; falls back to dark) and applies it live.
* **UI scale** setting: 75 / 100 / 125 / 150 / 175%. Fonts, panels, buttons
  and every layout metric rescale instantly — no restart. The window grows
  (up to the monitor size) when the scaled chrome needs more room, the left
  and right panels become scrollable when their content outgrows the panel,
  and the header wraps its action buttons onto a second row on narrow
  windows instead of clipping them.
* Theme and scale are persisted in
  `~/.local/share/gba-tileset-studio/settings.json` and restored on launch
  (defaults stay dark at 100% for existing users).
* **Tooltip z-order fixed**: tooltips used to be drawn inline and could be
  hidden behind UI views that painted later in the frame (e.g. a palette
  swatch tip being covered by the tilesheet view). They are now deferred to
  a final overlay layer and render in front of everything in the window,
  with a short 0.3 s hover dwell before appearing.
* Pixel editor: the canvas zoom is now clamped to the available panel space
  and its side controls (-/+ zoom, Ghost, Bot/Top) use a compact grid so
  they never clip into neighbouring panels at large scales. New tooltips on
  all editor side controls.

# v1.0.2

Automatic recovery from broken GLX stacks:

* When window creation fails with a GLX error — e.g. "GLFW error 65543:
  GLX: Failed to create context: GLXBadFBConfig" on mismatched NVIDIA/Mesa
  driver setups — the app now relaunches itself once with Mesa software
  rendering forced (`__GLX_VENDOR_LIBRARY_NAME=mesa` +
  `LIBGL_ALWAYS_SOFTWARE=1`) and continues normally on llvmpipe. A clean
  `execv` restart makes libGLVND/Mesa re-read the environment with none of
  the failed GLX state cached. Verified end-to-end with an injected
  context-creation failure: the recovered session renders pixel-identical
  output to a healthy system.
* New `--software` (or `--sw`) command-line flag starts the GUI directly in
  Mesa software mode — for when you know hardware GL is broken and want to
  skip the first attempt. Composes with other flags (e.g. `--screenshot`).
* The retry is guarded by the `GTS_GL_FALLBACK` sentinel: if software GL
  also fails, the actionable diagnostics are printed and the app exits —
  exactly one retry, never a loop. stdio buffers are flushed before the
  relaunch so no log lines are lost.
* On-failure diagnostics and `--help` updated; UI version footer synced
  with the binary version.

# v1.0.1

Fixes for launch failures on some Linux graphics setups:

* raylib is now built against OpenGL 2.1 (compatibility context) instead of
  OpenGL 3.3 core. The core-profile request was the cause of
  "GLFW error 65543: GLX: Failed to create context (GLXBadFBConfig)" on some
  drivers (common on NVIDIA + XWayland and some Mesa configurations).
  Rendering output is pixel-identical (verified).
* Failed window creation no longer crashes with SIGSEGV — the app prints
  actionable diagnostics and exits with code 1.
* New opt-in build flag: `./build.sh --wayland` compiles GLFW's native
  Wayland backend into the binary (EGL instead of GLX on Wayland sessions;
  X11 still supported, chosen per session at runtime).
* raylib configuration changes (e.g. switching to/from --wayland) now force
  a clean rebuild of the raylib objects instead of silently reusing stale
  ones.
* build.sh: pacman/apt/dnf/zypper dependency installs fixed (package lists
  are now passed as separate arguments; pacman syncs repos with -Syu first).

# v1.0.0

First native release of GBA Tileset Studio (Nim rewrite).

* Engine bit-exact with the TypeScript web app (quantizer, project files,
  ZIP export, demo art) — verified head-to-head.
* PNG import (any PNG) → GBA 16-colour quantize → 16×16 metatiles.
* Two-layer pixel editor, palette editor, 240 behaviors, undo/redo,
  clipboard, flips, segmentation-aware Porymap ZIP export, autosave.
* Single-file x86_64 Linux binary, raylib 6.2 compiled in statically.
