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
