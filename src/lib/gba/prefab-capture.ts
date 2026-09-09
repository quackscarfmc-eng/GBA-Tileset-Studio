// Prefab capture pipeline (pure, DOM-free): crop a selected source region,
// resample it exactly like the import path would, quantize it on its own
// dedicated 16-colour GBA palette and slice the indexed map into 16×16
// metatile blocks.
//
// Extracted verbatim from the Import dialog's savePrefabFromSelection
// (steps 1–4, Task 9-c) — the dialog keeps only naming, persistence
// (savePrefab) and toasts (step 5).
import type { Block, GbaColor } from '@/lib/gba/types';
import { BLOCK_PX } from '@/lib/gba/types';
import { resizeCells, type ResizeMethod } from '@/lib/gba/rescale';
import { quantizeToGba } from '@/lib/gba/quantize';

/** Neutral Block-like object for prefab capture (attributes are added later). */
export const blockLike = (bottom: number[], id: number, top?: number[]): Block => ({
  id,
  label: '',
  behavior: '',
  layerType: 0,
  encounter: false,
  terrain: 0,
  priority: false,
  background: false,
  bottom,
  top: top ?? new Array<number>(BLOCK_PX * BLOCK_PX).fill(0),
});

export interface CapturedPrefab {
  blocks: Block[];
  /** Dedicated 16-entry palette (index 0 = transparent slot). */
  palette: GbaColor[];
  cols: number;
  rows: number;
}

/**
 * Capture a prefab from a source image (steps 1–4 of the dialog's
 * savePrefabFromSelection, relocated verbatim — same loop order, same
 * defaults):
 * 1) crop the selected region straight out of the decoded source pixels
 * 2) same resize the import will apply (source cells → 16px metatiles)
 * 3) quantize the region now: dedicated 16-colour palette + index map
 * 4) slice the indexed map into 16×16 metatile cells
 *
 * `sel` is the CLAMPED pixel rect in source-image coordinates (the dialog
 * computes it from the cell selection); `cell` is the source cell size and
 * `method` the resample method shared with the import.
 */
export function capturePrefabFromImage(
  img: ImageData,
  sel: { x: number; y: number; w: number; h: number },
  cell: number,
  method: ResizeMethod,
): CapturedPrefab {
  const { x: sx, y: sy, w: sw, h: sh } = sel;
  // 1) crop the region straight out of the decoded source pixels
  const cropped = new ImageData(sw, sh);
  for (let y = 0; y < sh; y++) {
    const from = (sy + y) * img.width + sx;
    cropped.data.set(img.data.subarray(from * 4, (from + sw) * 4), y * sw * 4);
  }
  // 2) same resize the import will apply (source cells → 16px metatiles)
  const work = cell !== BLOCK_PX ? resizeCells(cropped, cell, BLOCK_PX, method) : cropped;
  // 3) the import quantizes at confirm time — prefab capture quantizes its
  //    own region now: dedicated 16-colour palette + index map
  const q = quantizeToGba(work, { reserveTransparent: true });
  // 4) slice the indexed map into 16×16 metatile cells
  const cols = Math.max(1, Math.round(work.width / BLOCK_PX));
  const rows = Math.max(1, Math.round(work.height / BLOCK_PX));
  const blocks: Block[] = [];
  for (let i = 0; i < cols * rows; i++) {
    const bx = (i % cols) * BLOCK_PX;
    const by = Math.floor(i / cols) * BLOCK_PX;
    const bottom = new Array<number>(BLOCK_PX * BLOCK_PX);
    for (let y = 0; y < BLOCK_PX; y++) {
      for (let x = 0; x < BLOCK_PX; x++) {
        bottom[y * BLOCK_PX + x] = q.indexed[(by + y) * work.width + (bx + x)] ?? 0;
      }
    }
    blocks.push(blockLike(bottom, i));
  }
  return { blocks, palette: q.palette, cols, rows };
}
