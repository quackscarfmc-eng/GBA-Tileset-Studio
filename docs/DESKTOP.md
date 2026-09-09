# GBA Tileset Studio — Desktop Application

The studio ships as a **standalone desktop application** (Electron) in addition
to its web form. The desktop app bundles the entire Next.js studio as a local
production server plus a native window: double-click the AppImage and edit —
no terminal, no dev server, no browser tabs.

```
┌────────────────────────────────────────────────────────────────────┐
│  GBA Tileset Studio.appimage                                       │
│                                                                    │
│  ┌──────────────┐        ┌──────────────────────────────────────┐  │
│  │ Electron     │ loads  │ Next.js standalone server (Node)      │  │
│  │ main process ├───────▶│ 127.0.0.1:4123 (localhost only)      │  │
│  │ (window,     │ HTTP   │  - full studio UI (React/canvas)     │  │
│  │  menu, icon) │◀───────┤  - grouping/quantization engines     │  │
│  └──────────────┘        │  - ZIP import/export, prefabs        │  │
│        ▲                 └──────────────────────────────────────┘  │
│        └── preload bridge: window.gbaDesktop (read-only metadata)  │
└────────────────────────────────────────────────────────────────────┘
```

**Why this architecture?** The studio is 100 % client-side (canvas rendering,
colour-grouping engines, JSZip, localStorage persistence all run in the
browser engine). Serving the real production build over loopback keeps every
web feature working unchanged — pixel-exact guarantees included — while the
Electron shell adds a native window, taskbar/dock identity, application menu,
single-instance lock and window-state persistence. There is no separate code
base to drift: web and desktop ship the same bundle.

---

## 1. Install (end users, Cachy OS / Arch / any modern Linux)

Grab a release artifact (`dist-desktop/` after a build, or a published release):

| File | Use |
|---|---|
| `GBA Tileset Studio-<ver>-x86_64.AppImage` | **Recommended.** One file, no install: `chmod +x` then double-click (or `./GBA\ Tileset\ Studio-1.0.0-x86_64.AppImage`). |
| `GBA Tileset Studio-<ver>-x64.tar.gz` | Portable fallback for systems without FUSE: extract, run `gba-tileset-studio`. |

Notes:
* **Startup**: the window appears in well under a second (built-in splash) while the local studio server boots — typically ~1–3 s to interactive. Every milestone is printed as `[desktop] … in <ms>` timeline lines, so a slow start on an unusual machine can be triaged from the log alone. The AppImage's squashfs mount adds ~0.5–1 s on top.
* **FUSE**: if the AppImage complains (`error while loading shared libraries: libfuse.so.2`), install it once: `sudo pacman -S fuse2` (Debian/Ubuntu: `sudo apt install libfuse2`). Without FUSE the AppImage still runs via `--appimage-extract-and-run`, but that fully extracts ~220 MB to /tmp on EVERY launch — expect very slow starts. On a FUSE-less machine prefer the `.tar.gz` build (extract once, instant launches forever).
* **Wayland**: the app runs on XWayland out of the box; for native Wayland set `ELECTRON_OZONE_PLATFORM=wayland` before launching.
* **First launch** builds Electron's local caches; subsequent launches are fast.
* **Native file dialogs**: Open/Save buttons (`.png`, `.zip`, `.tilesetproj`) open your desktop's file chooser, and the last window size/position is remembered between sessions.

## 2. Build from source

Prerequisites: [`bun`](https://bun.sh) (or Node 20+ / npm), ~1.5 GB free disk,
internet for the first dependency download. No system packages required.

```bash
git clone <your-repo> gba-tileset-studio && cd gba-tileset-studio
bun install                 # or: npm ci
bun run desktop:build       # validate config → next build (standalone) → electron-builder
# → dist-desktop/GBA Tileset Studio-1.0.0-x86_64.AppImage
# → dist-desktop/GBA Tileset Studio-1.0.0-x64.tar.gz
```

What `desktop:build` does, step by step:

1. `bun install` — dependencies (Electron + electron-builder are devDependencies).
2. `bun run desktop:check` — validates `electron-builder.yml` against
   electron-builder's API schema in ~2 s. Without this, a packaging-config
   error would only surface AFTER the multi-minute Next.js build (this exact
   failure mode is why the check exists).
3. `bun run build` — production Next.js build with `output: "standalone"`, then
   copies `.next/static` and `public/` into the standalone bundle (this layout
   is what makes the server fully self-contained).
4. **Stage** — copies `.next/standalone` into `.next/desktop-server/bundle/`
   (symlink-preserving). See the node_modules copy-trap invariant below for
   why this extra level is mandatory.
5. Verify the staged bundle — resolves `server.js` and asserts its
   `node_modules` is present.
6. `electron-builder` — packs `desktop/` sources into the asar and the staged
   server bundle into `resources/server/bundle/`, emitting the Linux targets
   configured in `electron-builder.yml`.
7. **Verify the packaged bundle** — resolves `server.js` inside
   `dist-desktop/linux-unpacked/resources/server` and asserts `node_modules`
   sits next to it. Any packaging drift fails the BUILD with a precise
   message instead of failing at the user's first double-click.

### Packaging-config invariants (do not break these)

These constraints were each verified against a real electron-builder 26.x
build; breaking any of them reproduces a specific failure:

* **THE node_modules copy trap (the big one).** electron-builder's file
  filter hard-excludes a TOP-LEVEL `node_modules` directory from every copy
  operation — `extraResources` included
  (`app-builder-lib/out/util/filter.js`: `if (relative === "node_modules")
  return false`). Copying `.next/standalone` directly therefore SILENTLY
  strips the standalone server's own `node_modules`: the bundle resolves,
  the server spawns, and it dies instantly with `Cannot find module
  'next/…'` — which the app used to report misleadingly as *"No standalone
  server bundle found"*. **Never copy a tree whose root contains
  node_modules; stage it one level deeper first** (build step 4 packages
  `.next/desktop-server/bundle/…`, verified in steps 5 and 7).
* **`linux.desktop` schema (electron-builder ≥ 26).** The old flat
  key/value block (`Name:`, `Comment:`, `Keywords:`, …) no longer validates —
  electron-builder aborts with *"configuration.linux.desktop should be one of
  these: null"*. The 26.x schema accepts only `desktop.entry`
  (key→value overrides merged into the auto-generated `[Desktop Entry]`) and
  `desktopActions`. `Name`, `Comment`, `Exec`, `Icon`, `Categories` and
  `StartupWMClass` are generated automatically; the config overrides only
  `Keywords` (nothing auto-generates it).
* **Window↔launcher association.** Electron 44 derives its `app_id`/WM_CLASS
  from `desktopName` in package.json. The trio `package.json: desktopName` +
  `linux.syncDesktopName: true` names the installed .desktop file
  `gba-tileset-studio.desktop` and sets its `StartupWMClass` to the same
  value, so desktop environments correctly link running windows to the
  launcher entry on X11 and Wayland.
* **`desktop/launcher.cjs` must be in `files`.** It is package.json `main`;
  if it is missing from the asar, electron-builder aborts with *"Application
  entry file … was not found in this archive"*.
* **`"!**/node_modules/**"` must stay in `files`.** Without it,
  electron-builder collects every production dependency (~500 MB of
  Next/React/Prisma/…) into the shell asar. The shell uses only Electron
  built-ins; the server bundle under `extraResources` carries its own
  pruned node_modules. With the negation the asar holds 5 files.
* **`npmRebuild: false`.** No shell dependency is native; rebuilding the
  collected modules for Electron would only burn build time.
* **AppImage `Exec` carries `--no-sandbox`** — electron-builder 26.x adds it
  by default for AppImages, matching `desktop/launcher.cjs`'s own early
  re-exec (see Security notes).

### Daily development with the desktop shell

```bash
bun run dev            # terminal 1 — Next dev server on :3000
bun run desktop:dev    # terminal 2 — native window attached to the dev server
```

No production build is involved; Fast Refresh works and the window reloads
like a browser tab would.

## 3. Repository size & GitHub's 100 MB limit

GitHub **hard-rejects any file over 100 MB** at push time. The predictable offenders in this project are never source code — they are build outputs and dependency binaries:

| File | Size | What it is | Where it belongs |
|---|---|---|---|
| `dist-desktop/*.AppImage` | ~114 MB | packaged app | **GitHub Releases** (2 GiB/file) |
| `dist-desktop/*.tar.gz` | ~135 MB | packaged app (portable) | GitHub Releases |
| `dist-desktop/linux-unpacked/**` | ~220–360 MB | unpacked packaging staging | never in git |
| `node_modules/@next/swc-*/next-swc.*.node` | ~110 MB each | Next.js compiler binaries (build-time only) | `node_modules` is never committed |

All of these are already excluded by `.gitignore` (`node_modules`, `/dist-desktop/`, plus `/upload/`, `/tool-results/`, `/agent-ctx/` scratch dirs). The artifacts stay fully functional on disk — they are only kept out of version control, and both are reproducible with `bun run desktop:build`.

**Guard: `bun run repo:check`.** Scans everything git would carry (tracked + untracked-but-not-ignored — exactly what `git add .` would pick up) and fails, naming the offending path and the fix, if anything crosses the limit. Run it before pushing.

Already committed the files before this rule existed? Untrack them without deleting:

```bash
git rm -r --cached dist-desktop node_modules   # keeps the files on disk
git commit -m "chore: keep build artifacts and node_modules out of the repo"
git push
```

If oversized files already made it into pushed **history**, the remote needs a history rewrite (`git filter-repo --path dist-desktop --invert-paths`) or a fresh repo from the now-clean tree. Also note GitHub's **web drag-and-drop upload ignores `.gitignore`** — it will happily try to upload all of `node_modules`; use git, or upload a source archive.

## 4. Test suite

| Command | What it proves |
|---|---|
| `bun run desktop:check` | `electron-builder.yml` parses and matches the electron-builder **API schema** (runs the exact validator electron-builder itself uses, via `app-builder-lib`). Runs automatically as step 2 of `desktop:build`. |
| `bun run desktop:test` | **13 unit tests** for the server manager: port picking + collision fallback, spawn + health polling + real HTTP response, early-exit detection, health timeout, idempotent kill, standalone-bundle resolution (direct, packaged `bundle/` depth-2 layout, deep workspace nesting at depth 3, shallowest-first, node_modules never traversed, missing → throws). |
| Smoke run (used by CI/dev) | Launches the real Electron shell headlessly, waits for load, captures a screenshot, then probes the live renderer via `executeJavaScript` for `window.gbaDesktop`, the button count and the document title. Exits non-zero on any failure (including renderer crashes and load failures — no modal can hang it). |
| Production-path test | Boots the shell **without** `--dev` against a standalone bundle: verifies bundle resolution → free-port pick (4123+) → `ELECTRON_RUN_AS_NODE` spawn → health check → window paint. |

Run the smoke test yourself:

```bash
bun run desktop:smoke                                                        # shell in --dev mode vs a running dev server
bun run desktop:smoke "dist-desktop/GBA Tileset Studio-1.0.0-x86_64.AppImage"  # the real production artifact
bun run desktop:smoke dist-desktop/linux-unpacked/gba-tileset-studio           # production path without AppImage mount overhead
# log ends with: SMOKE_PAGE {"desktop":true,...}  SMOKE_OK bytes=…
```

The smoke harness starts its own Xvfb display on headless machines and launches the target AS-IS (a FUSE-less machine will report the libfuse error rather than silently masking it; opt in with `APPIMAGE_EXTRACT_AND_RUN=1` if you want the extraction fallback). The startup timeline lines (`electron ready / window visible / server healthy / studio page loaded in <ms>`) double as a startup profile of the machine under test.

The web app itself carries the full E2E suite (import → lossless grouping →
prefab capture → export ZIP round-trip → project save/load); the desktop shell
serves the exact same bundle, so those guarantees transfer.

## 5. Security notes

* The renderer loads **only** `http://127.0.0.1:<port>` (spawned by us) and has
  `contextIsolation: on`, `nodeIntegration: off`, `sandbox: on`. Navigation
  away from the local origin is redirected to the system browser.
* **Sandbox (Chromium) is disabled on Linux** — `desktop/launcher.cjs`
  re-execs the app with `--no-sandbox` *before* the zygote spawns. Reason:
  Electron's chrome-sandbox needs a setuid-root binary, which is impossible
  inside AppImages (squashfs) and frequently misconfigured on rolling
  distros; when it is missing, Chromium falls back to a restricted mount
  namespace in which `/dev/shm` is invisible and renderers crash-loop. The
  app never loads remote content and the server binds loopback only, so the
  practical exposure is limited to the files you explicitly open.
* `/dev/shm` compatibility: if `statfs` shows `/dev/shm` is not a real tmpfs
  (containers), the app redirects Chromium's shared-memory temp files to a
  writable dir under the user-data path and disables the GPU process —
  invisible on normal desktops.

## 6. Data & storage

| What | Where (Linux) |
|---|---|
| Window bounds, desktop metadata | `~/.config/GBA Tileset Studio/window-state.json` |
| Studio projects & prefab library (localStorage) | `~/.config/GBA Tileset Studio/Partitions/…` (Chromium profile) |
| Shared-memory fallback (containers only) | `~/.config/GBA Tileset Studio/shm/` |

Projects are portable: `.tilesetproj` files and exported ZIPs open identically
in the web and desktop editions.

## 7. Troubleshooting

| Symptom | Fix |
|---|---|
| Startup dialog: "No standalone server bundle found" (with the **Checked:** list) | The packaged app really has no bundle — you ran an unpackaged build or the artifacts are broken. Run `bun run build` then `bun run desktop:build`. |
| Startup dialog: "The studio server bundle was found but failed to start" | Read the `reason:` line — it carries the server's own stderr tail (e.g. `Cannot find module 'next/…'` = the bundle's node_modules was stripped by packaging → make sure build step 4 (staging) is intact; see the node_modules copy-trap invariant above). |
| `desktop:build` fails at "Validating electron-builder.yml" | Read the schema error — it names the offending key (e.g. `configuration.linux.desktop…`). See *Packaging-config invariants* above; run `bun run desktop:check` to re-test in 2 s. |
| `desktop:build` fails with "Application entry file … was not found in this archive" | `desktop/launcher.cjs` was removed from `files` in `electron-builder.yml` — restore it (it is package.json `main`). |
| `desktop:build` fails at "Verifying the staged/packaged bundle" | The bundle lost its node_modules somewhere between build and packaging — the invariant above explains the staging layout; do not "simplify" it away. |
| AppImage is enormous (>300 MB) | The `"!**/node_modules/**` negation was removed from `files` — electron-builder is packing all production deps into the shell. Restore it. (Note: ≈150–250 MB is NORMAL — the server bundle's own node_modules live in `resources/server/bundle/`.) |
| AppImage is slow to open | Two different causes. (1) **No `fuse2`** → every launch fully extracts ~220 MB to /tmp — install `fuse2` once (`sudo pacman -S fuse2`) or prefer the `.tar.gz` build for near-instant launches. (2) Even with FUSE, the studio's local server takes a moment to boot — the window now shows a splash in <1 s while it does, and the `[desktop] … in <ms>` console timeline shows exactly which stage is slow on your machine. |
| AppImage: `libfuse.so.2` error | Install FUSE once: `sudo pacman -S fuse2` (Debian/Ubuntu: `libfuse2`); or use the `.tar.gz`; or run once with `--appimage-extract-and-run` (works but fully extracts each launch — slow). |
| Port 4123 busy | The app auto-scans the next free ports (4123–4146). Nothing to do. |
| Blank window in a VM / remote desktop | Software rendering is used automatically when `/dev/shm` is not tmpfs; if needed add `LIBGL_ALWAYS_SOFTWARE=1` to the launch environment. |
| Wayland window decoration issues | Keep XWayland (default) or set `ELECTRON_OZONE_PLATFORM=wayland`. |
| Two instances open | Impossible — the single-instance lock focuses the existing window instead. |

## 8. File map (desktop layer)

```
desktop/
  launcher.cjs          # entry (package.json "main"): early --no-sandbox re-exec
  main.cjs              # window, menu, lifecycle, smoke-test hooks
  preload.cjs           # contextBridge → window.gbaDesktop (read-only)
  server-manager.cjs    # pure-Node: ports, spawn, health, stop, bundle resolve
  build/icon.png        # 512×512 app icon (also used by the window)
scripts/
  build-desktop.sh            # one-shot production build + packaging
  validate-desktop-config.mjs # electron-builder.yml API-schema pre-check (desktop:check)
  smoke-desktop.sh            # headless smoke run — dev shell or packaged binary (desktop:smoke)
  check-repo-size.mjs         # GitHub 100 MB repo guard (repo:check)
  dev-desktop.sh              # attach the shell to the dev server
  verify-desktop.mjs          # server-manager unit tests (bun run desktop:test)
electron-builder.yml    # packaging config (AppImage + tar.gz, extraResources)
```
