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
