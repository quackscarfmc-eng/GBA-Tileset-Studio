# GBA Tileset Studio

A **standalone desktop application** (also runs as a web app) for the **pokeemerald-expansion** workflow. Design **16×16 tiles** (the unit you paint with in Porymap — what the game data calls a metatile), import huge sheets with a **zero-loss exact colour-group engine**, resize tilesets from any source grid (8/16/24/32/48/64 px) down to 16×16 when *you* choose to, and export a **Porymap-compatible ZIP** — all client-side, no server or account needed.

![desktop](https://img.shields.io/badge/desktop-Electron%20AppImage-emerald) ![stack](https://img.shields.io/badge/Next.js-16-black) ![lang](https://img.shields.io/badge/TypeScript-5-blue) ![ui](https://img.shields.io/badge/Tailwind-4%20%2B%20shadcn%2Fui-emerald)

> **Want a double-click app?** Jump to **[Desktop application](#0-desktop-application)** — or read [`docs/DESKTOP.md`](docs/DESKTOP.md) for the full desktop guide (install, build, security, troubleshooting).

---

## 0. Desktop application

The studio ships as a native-feeling **standalone desktop app**:

* Build it: `bun run desktop:build` → `dist-desktop/GBA Tileset Studio-1.0.0-x86_64.AppImage` (+ portable `.tar.gz`). No system packages required, even on Cachy OS/Arch.
* Run it: double-click the AppImage (or `./GBA\ Tileset\ Studio-1.0.0-x86_64.AppImage`). A splash window appears in well under a second while the local server boots; the studio is typically interactive in ~1–3 s. Native menu, app icon, remembered window bounds, single-instance lock.
* Under the hood the desktop shell serves the bundled production build on `127.0.0.1` (loopback only) and renders it in an Electron window — web and desktop are the **same code base, same guarantees**.
* Desktop-layer tests: `bun run desktop:check` (packaging-config schema validation, also runs as step 2 of `desktop:build`), `bun run desktop:test` (server-manager unit suite) and `bun run desktop:smoke` (headless launch → screenshot → renderer probe; works on a packaged AppImage too).
* **Pushing to GitHub?** The packaged artifacts and `node_modules` binaries exceed GitHub's 100 MB per-file limit — they are `.gitignore`d on purpose; publish them via GitHub Releases instead. `bun run repo:check` fails loudly if anything committable crosses the limit (see [`docs/DESKTOP.md`](docs/DESKTOP.md) → *Repository size*).

---

## 1. Get the code

### Option A — Download the source ZIP (easiest)
Grab `gba-tileset-studio-source.zip` from the sandbox **download panel** (it lives in the project's `download/` folder). Unzip it anywhere:

```bash
unzip gba-tileset-studio-source.zip -d gba-tileset-studio
cd gba-tileset-studio
```

### Option B — From your workspace
If you have filesystem access to this sandbox project, copy the whole folder **except** these generated directories (they are rebuilt automatically):

```
node_modules/   .next/   dist-desktop/   dev.log   server.log   db/
```

There is no Git remote — the project is fully self-contained in the folder.

---

## 2. Install a runtime

The project is developed and tested with **[Bun](https://bun.sh)** ≥ 1.1 (Node.js ≥ 20 with `npm`/`pnpm` also works — substitute `npm run …` for `bun run …` below).

```bash
# macOS / Linux
curl -fsSL https://bun.sh/install | bash

# Windows (PowerShell)
powershell -c "irm bun.sh/install.ps1 | iex"
```

---

## 3. Install, run, build

```bash
bun install          # install dependencies (~1 min)
bun run dev          # dev server → http://localhost:3000 (hot reload)
```

Other scripts:

| Command | What it does |
|---|---|
| `bun run build` | Production build (standalone output, copies static assets) |
| `bun run start` | Serve the production build on port 3000 |
| `bun run desktop:dev` | Open the Electron desktop window against the dev server |
| `bun run desktop:build` | Full desktop packaging → `dist-desktop/*.AppImage` + `.tar.gz` (validates the packaging config first) |
| `bun run desktop:check` | Validate `electron-builder.yml` against the electron-builder API schema (~2 s) |
| `bun run desktop:test` | Desktop server-manager unit tests (13 tests) |
| `bun run desktop:smoke` | Headless smoke test: real launch → screenshot + renderer probe (dev shell or packaged binary) |
| `bun run repo:check` | Fail if any committable file exceeds GitHub's 100 MB per-file limit |
| `bun run lint` | ESLint (Next.js rules) |
| `bunx tsc --noEmit` | Type-check without emitting |
| `bun run db:push` | Push Prisma schema (not needed for the studio itself — it persists to `localStorage`) |

> **Tip:** The first load seeds a demo project so you can experiment immediately. Your work is saved in the browser's `localStorage` under the key `gba-tileset-studio` (writes are debounced 600 ms and flushed when the tab hides/closes — large tilesets stay butter-smooth).

---

## 4. Using the app

1. **Import** a PNG tilesheet (header → *Import*) — or click **Load Demo**. Images are quantized to GBA 15-bit BGR with an index-aware median-cut palette (16 colors, index 0 = transparent). Imports run in a **Web Worker**, so even multi-megapixel sheets never freeze the UI.
2. **Resize (opt-in)** — imports default to **native 16×16 (no resize)**. If the sheet really uses another grid, pick **Auto-detect** (or a specific size) in the *Source tile size* dropdown and every source tile is resized to **16×16** (area-average down / crisp nearest up). Auto-detection is a *suggestion* — real sheets often contain stronger false grids (e.g. 64px art blocks on a 16px sheet), so nothing is resized without your explicit choice. You can also resize an already-loaded tileset later via header → *Resize tileset*.
3. **Capture prefabs while importing** — in the import dialog, drag rectangles on the source preview and **Save prefab** (name it, e.g. `big_tree`). The preview has **192/288/384px size steps** and an **Enlarge** button that opens the source **full-screen** so you can see exactly what you are selecting — the selection syncs both ways and you can save straight from the enlarged view. Inside the enlarged window the **mouse wheel zooms** (scroll up = in, scroll down = out, anchored under the cursor), **+ / − / Fit** buttons and a % readout sit in a toolbar, **holding the RIGHT mouse button drag-pans** the view (the browser context menu is suppressed), and the **LEFT button is strictly for selecting** prefabs. The image is **always rendered in exact source proportion** — width is derived from the zoom level and the height follows the true aspect ratio, so nothing ever stretches or squashes, at any zoom level, on any sheet shape. The amber source-cell grid is drawn at screen resolution, so it stays crisp at every zoom level. Prefabs live in a global library (header → *Project* panel shows the count; the **Prefabs** dock/tab lists them) and can be **stamped** into any project — their colours are remapped to the current palette (exact 15-bit match, nearest otherwise) and stamped metatiles get `<NAME>_<row>_<col>` labels so Porymap shows them as pre-built structures. Exports include a `prefabs.json` documenting every prefab.
4. **Stamp prefabs alongside any import** — the import dialog lists your saved prefabs under **Stamp prefabs after import**: tick the ones you want and the moment the import finishes they are re-coloured to the new sheet's palette and appended as labeled metatiles (a live counter shows how many metatiles will be added). Works for PNG and Porymap ZIP imports alike — one action produces a ready-to-map sheet.
5. **Exact colour-group indexing (lossless)** — enable **Exact colour-group indexing** in the import dialog (or run header → *Groups* on the loaded sheet): blocks are clustered so every group's colour union fits one GBA palette, and **each group's palette holds its colours VERBATIM — pixels are never rewritten**. Metatiles that need more than 15 unique colours (anti-aliased / gradient art) get their own **hi-colour palette** (up to 256 entries) that keeps every single colour; nothing is averaged, nothing is pruned. The Groups dialog previews assignments, flags hi-colour groups (`36c ⚠`) and slot pressure honestly, renames groups, and everything is undoable. The sheet editor overlays group chips (*Layers* toggle), and the Blocks pane has a per-block **Colour group** selector for manual reassignment.
   - **Zero-loss guarantee (measured):** importing the bundled 6,144-metatile stress sheet round-trips **1,226,496/1,226,496 opaque pixels bit-exact** through import → regroup → apply → export ZIP → re-import → project save/load. The engine runs in a Web Worker (~0.5 s for 6,144 metatiles).
   - **Honest GBA limits:** the GBA format physically caps a single tileset at 16 palettes × 15 opaque colours (240). When a sheet exceeds that, the studio stays exact and the **export** maps groups onto the 16 slots with explicit, per-group warnings (union merges first — lossless whenever colours fit together — then top-15 + nearest remap, with every shifted pixel counted). “Export colour groups as separate tilesets” remains available for per-group tileset folders.
6. **Edit tiles** — copy/paste/cut 16×16 blocks on the sheet (`C` / `V` / `X`), flip, add rows, zoom with `+` / `-`.
7. **Delete metatiles** — select one or more blocks (click + shift-click/shift-drag for a rect) and press `Del` (or the trash toolbars) to remove them from the sheet entirely — surviving blocks keep their Porymap metatile ids. `Shift+Del` (eraser toolbar) instead just **clears the selected blocks' pixels**, keeping the metatiles in place.
8. **Paint pixels** — 16×16 pixel editor with a **Bottom/Top layer toggle** (`T`); the inactive layer renders ghosted. Tools: pencil `B`, eraser `E`, pipette `I`, bucket `F`; right-click erases.
9. **Set metatile properties** — per block: label, behavior (all 240 pokeemerald-expansion behaviors), layer type (Normal/Covered/Split), encounter, priority, terrain.
10. **Save / open projects** — header → *Project* → **Save .tilesetproj** writes a versioned JSON project (sheet + groups + prefab library + UI settings, tile layers embedded as base64 binary — ~4× smaller than plain JSON). **Open…** restores it anywhere; `Ctrl+S` saves; the panel shows unsaved-changes state and your resources. Autosave to the browser continues in the background (localStorage, 600 ms debounce).
11. **Remove empty metatiles automatically** — the import dialog's **Remove empty metatiles** switch drops metatiles that are fully transparent after import and re-indexes the survivors; a toast logs exactly which ids were removed.
12. **Export** — header → *Export ZIP* produces `tiles.png`, `palettes.json`, `palettes/*.pal` (JASC), `metatiles.bin`, `metatile_attributes.bin`, `metatile_labels.json`, `studio_meta.json` and a README — drop it into your pokeemerald-expansion project's tileset folder, or re-import it here (Import accepts `.zip` for round-trip editing).

> **Segmented export (Porymap's 512-metatile limit):** pokeemerald caps a tileset at 512 metatiles and 1024 hardware tiles. Sheets that fit stay flat (single tileset). Bigger sheets are split — in sheet order — into self-contained `segments/<name>_00/`, `<name>_01/`, … folders, one Porymap tileset each (≤512 metatiles AND ≤1024 unique subtiles per segment), plus the full project in `studio_meta.json` so re-importing the ZIP here restores everything as one editable project. The in-ZIP README lists per-segment `tileset.json` values.

> **Multi-palette export (colour groups):** when colour groups are active, each metatile's reference words carry real **palette bits** (GBA palette slot per block), `palettes.json` slot *i* holds group *i*'s palette, and `tiles.png` renders each deduped subtile with its own group's colours — Porymap matches colours across all 16 slots. The export dialog also offers **Export colour groups as separate tilesets**: every group becomes a self-contained, palette-exact tileset folder under `groups/` (metatile ids re-based, original↔new mapping documented in the in-ZIP README) — the standard fix for tilesets whose colour count exceeds what 16 palettes can cover.

> **Why the exported `tiles.png` contains 8×8 tiles:** the GBA hardware (and the pokeemerald format) stores 8×8 subtiles; a 16×16 metatile is four of them per layer. The studio edits in 16×16 and automatically slices your art into deduplicated 8×8 subtiles on export — identical subtiles are stored once, so `tiles.png` stays small.

### PWA install
The app is installable: use your browser's **Install App** button (or address-bar install icon) to add it to your desktop/home screen — it then runs offline via its service worker.

---

## 5. Where to make changes (code map)

```
desktop/                        # ← desktop application layer (Electron shell)
├── launcher.cjs                # entry: early --no-sandbox re-exec (zygote-safe)
├── main.cjs                    # window/menu/lifecycle + smoke-test hooks
├── preload.cjs                 # contextBridge → window.gbaDesktop
├── server-manager.cjs          # pure-Node: ports/spawn/health/stop/bundle-resolve
└── build/icon.png              # 512×512 app icon
scripts/
├── build-desktop.sh            # one-shot desktop packaging (bun run desktop:build)
├── dev-desktop.sh              # shell attached to the dev server
└── verify-desktop.mjs          # desktop unit tests (bun run desktop:test)
docs/
└── DESKTOP.md                  # full desktop guide (install/build/security/troubleshooting)
electron-builder.yml            # AppImage + tar.gz packaging config
src/
├── app/
│   ├── page.tsx                  # the whole app shell (layout, tabs, shortcuts, theming)
│   ├── layout.tsx                # metadata, fonts, service-worker registration
│   ├── manifest.ts               # PWA manifest
│   └── globals.css               # design tokens + .pixelated / .nice-scroll helpers
├── components/
│   ├── studio/                   # ← most UI work happens here
│   │   ├── header.tsx            # brand, project name, import/groups/export/demo, project menu, theme, PWA
│   │   ├── tilesheet-editor.tsx  # 16×16 block sheet: select/copy/paste/flips/rows/zoom/grid + group overlay
│   │   ├── tile-pixel-editor.tsx # 16×16 pixel canvas + Bottom/Top layers + tools + palette editor
│   │   ├── palette-swatch.tsx    # 2×8 palette grid with active-swatch ring
│   │   ├── metatile-pane.tsx     # block list + identity/behavior/layer-type/group editor + live preview
│   │   ├── grouping-dialog.tsx   # smart colour grouping: threshold, preview, merge/reassign, apply
│   │   ├── prefab-panel.tsx      # prefab library dock: preview/stamp/rename/delete
│   │   ├── project-menu.tsx      # .tilesetproj save/open + resources tree + Ctrl+S
│   │   ├── import-dialog.tsx     # PNG (auto-detect + resize + smart indexing + prefab capture) & ZIP import
│   │   ├── rescale-dialog.tsx    # standalone "Resize tileset" dialog
│   │   ├── pwa-button.tsx        # "Install App" (beforeinstallprompt)
│   │   ├── register-sw.tsx       # service-worker bootstrap (production only)
│   │   ├── status-footer.tsx     # sticky footer: stats + kbd cheatsheet
│   │   └── empty-state.tsx       # first-run hero
│   └── ui/                       # shadcn/ui primitives (don't edit — compose instead)
├── lib/gba/                      # ← engine, pure TypeScript, UI-free
│   ├── types.ts                  # GbaColor / Block (16×16) / ColorGroup / Tilesheet models
│   ├── color.ts                  # 15-bit BGR ↔ hex math, magenta transparency
│   ├── ciede.ts                  # CIEDE2000 perceptual colour difference
│   ├── quantize.ts               # index-aware median-cut quantizer
│   ├── grouping.ts               # smart colour-group clustering engine (+ grouped image quantize)
│   ├── grouping-run.ts           # worker-orchestrated grouping entry points
│   ├── cleanup.ts                # empty-metatile removal + re-indexing
│   ├── prefabs.ts                # prefab model + palette remapping for stamping
│   ├── project.ts                # .tilesetproj serialize/parse (base64 layer binary)
│   ├── worker-client.ts          # shared Web Worker access (sync fallback)
│   ├── rescale.ts                # tile-grid auto-detect + lossless resize engine
│   ├── image.ts                  # file→ImageData, canvas→PNG, download helpers
│   ├── render.ts                 # canvas block/sheet renderers (layers, ghosting, per-block palettes)
│   ├── import-zip.ts             # Porymap ZIP → project (round-trip, multi-palette, v1 conversion)
│   ├── export.ts                 # project → Porymap ZIP (multi-palette, segments, groups/, prefabs.json)
│   ├── behaviors.ts              # 240 metatile behaviors (GENERATED — see below)
│   └── demo.ts                   # procedural demo sheet (32 blocks) + palette
├── workers/
│   └── gba.worker.ts             # compute worker: quantize + colour grouping off the main thread
├── store/
│   ├── studio.ts                 # zustand store: all state + actions, undo/redo, groups, prefabs,
│   │                             #   project save/open, persistence; window.__studio for QA
│   └── prefabs.ts                # global prefab library (persisted; window.__prefabs for QA)
└── components.json / tailwind config at root
scripts/
├── gen-behaviors.ts              # regenerates lib/gba/behaviors.ts from a
│                                 #   pokeemerald-expansion metatile_behaviors.h
└── gen-icons.mjs                 # rasterizes public/icons/*.png from icon.svg (sharp)
public/
├── sw.js                         # hand-written service worker (offline shell)
└── icons/                        # PWA icons (generated from icon.svg)
```

### Common modifications

| I want to… | Touch |
|---|---|
| Change tools / editor behavior | `components/studio/tile-pixel-editor.tsx` + `store/studio.ts` (`paintBlockPixel`) |
| Add an export format | `lib/gba/export.ts` (add a file to the ZIP; `computeSegments` controls the Porymap 512-metatile/1024-tile segmentation; `PorymapExportOptions` toggles group-split + prefabs.json) |
| Add an import format | `lib/gba/import-zip.ts` + `import-dialog.tsx` |
| Change resize behavior | `lib/gba/rescale.ts` (detection/scoring lives in `detectTileSize`) |
| Tweak colour grouping | `lib/gba/grouping.ts` (clustering), `grouping-dialog.tsx` (UI) |
| Tweak prefabs | `lib/gba/prefabs.ts` (model/stamp mapping), `prefab-panel.tsx` + `import-dialog.tsx` (UI), `store/prefabs.ts` (library) |
| Change the project format | `lib/gba/project.ts` (bump `PROJECT_VERSION`, keep the parser tolerant of older versions) |
| Tweak the palette | `components/studio/palette-swatch.tsx` + `tile-pixel-editor.tsx` |
| Change theming | `app/globals.css` tokens (project theme = emerald/amber) |
| Update behavior list | `bun scripts/gen-behaviors.ts` after refreshing the header URL inside |
| Change PWA icon | edit `public/icons/icon.svg`, then `bun scripts/gen-icons.mjs` |

### Conventions & gotchas

- **State lives only in the zustand store** (`src/store/studio.ts`). Components read via `useStudio(...)` and mutate via actions — never keep a second copy of project state.
- **Undo/redo** is snapshot-based (50 deep) and wired inside the store's mutating actions — call actions, not `setState`, so history stays intact.
- **Engine must stay UI-free**: `lib/gba/*` has no React/DOM imports (except `image.ts`/`render.ts` canvas helpers) so it stays testable and portable.
- **16×16 blocks, 8×8 subtiles**: `Block.bottom/top` are 256-entry index arrays; export slices them into 8×8 patches and deduplicates (`buildSubtileTableFromBlocks` — the dedup key includes the block's palette slot). `metatiles.bin` keeps the pokeemerald layout — per metatile: bottom TL,TR,BL,BR then top, u16 LE `tile \| flipX<<10 \| flipY<<11 \| palette<<12` (the palette bits are real when colour groups are active); attributes pack `behavior(9b) \| layerType<<9 \| encounter<<11 \| terrain<<12`. Keep `export.ts` and `import-zip.ts` in sync.
- **Palette invariants**: `Tilesheet.palette` is ALWAYS 16 entries; `ColorGroup.palette` may hold 1..16 (the importer pads with the transparent slot). Blocks not in any group use slot 0. `sheet.groups` exists only in multi-palette mode.
- **Perf contract (keep it!)**: every store mutation is copy-on-write, history snapshots are shallow references (no `structuredClone`), and persistence goes through `createDebouncedLocalStorage()` (600 ms trailing, flushed on `pagehide`/hidden). `renderTilesheetCanvas` draws via 1:1 `ImageData` + palette LUT + GPU upscale; the tilesheet editor caches that raster and only blits it for hover/selection overlays; `metatile-pane` renders previews with `renderBlockImageData` into tiny canvases and window-scrolls the block list; PNG quantization and colour clustering run in `workers/gba.worker.ts` (`worker-client.ts` falls back to sync). The grouping engine bounds pathological inputs (scan window + forced consolidation ≤16 groups). Breaking any of these brings back the multi-MB-per-action jank on big tilesets.
- `z-ai-web-dev-sdk` (if you add AI features) is **backend-only** — never import it from client components.

---

## 6. Troubleshooting

| Symptom | Fix |
|---|---|
| `localhost:3000` busy | `PORT=3001 bun run dev` |
| Stale chunks after editing | hard-refresh; the service worker is production-only, but `Application → Service workers → Unregister` clears any old one |
| Export button disabled | you need ≥ 1 tile and ≥ 1 metatile (load the demo or import a sheet) |
| Type errors in `examples/` or `skills/` | scaffold leftovers, outside the app — `bunx tsc --noEmit -p .` scoped errors under `src/` are the ones that matter |
