# v1.0.0

First native release of GBA Tileset Studio (Nim rewrite).

* Engine bit-exact with the TypeScript web app (quantizer, project files,
  ZIP export, demo art) — verified head-to-head.
* PNG import (any PNG) → GBA 16-colour quantize → 16×16 metatiles.
* Two-layer pixel editor, palette editor, 240 behaviors, undo/redo,
  clipboard, flips, segmentation-aware Porymap ZIP export, autosave.
* Single-file x86_64 Linux binary, raylib 6.2 compiled in statically.
