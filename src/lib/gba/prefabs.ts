// Prefab library — reusable multi-metatile structures (2×2 trees, 3×2 houses…)
//
// Prefabs are captured in the import dialog from the SOURCE tilesheet and live
// in a global library (persisted across sessions, shared between projects).
// Pixels are stored as palette indices RELATIVE TO `palette` (the source
// palette snapshot), so a prefab stamps faithfully into any project: on insert
// every source colour is mapped to the target sheet's palette (exact 15-bit
// match, else nearest).
//
// On export the studio writes a `prefabs.json` documenting how prefabs map to
// metatile ids, so Porymap mappers see the pre-built structures.
import type { Block, GbaColor } from './types';
import { bgr15, TRANSPARENT_COLOR } from './color';
import { gbaDeltaE } from './ciede';

export interface PrefabLayerPair {
  bottom: number[];
  top: number[];
}

export interface Prefab {
  id: string;
  name: string;
  /** Width in metatiles (16×16 blocks). */
  cols: number;
  /** Height in metatiles. */
  rows: number;
  /** cols*rows entries, row-major; each holds 256 palette indices per layer. */
  blocks: PrefabLayerPair[];
  /** Source palette the indices refer to (16 entries). */
  palette: GbaColor[];
  createdAt: number;
  /** Source tilesheet/image the prefab was captured from (informational). */
  source?: string;
}

export function createPrefabId(): string {
  if (typeof crypto !== 'undefined' && 'randomUUID' in crypto) return crypto.randomUUID();
  return `p_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 10)}`;
}

/** Build a prefab from whole Block objects (deep-copies layers, drops attributes). */
export function prefabFromBlocks(
  name: string,
  cols: number,
  blocks: readonly Block[],
  palette: readonly GbaColor[],
  source?: string,
): Prefab {
  return {
    id: createPrefabId(),
    name,
    cols,
    rows: Math.max(1, Math.ceil(blocks.length / Math.max(1, cols))),
    blocks: blocks.map((b) => ({ bottom: [...b.bottom], top: [...b.top] })),
    palette: palette.map((c) => ({ ...c })),
    createdAt: Date.now(),
    source,
  };
}

/**
 * Map one source layer onto a target palette: exact 15-bit match wins, nearest
 * ΔE00 otherwise, index 0 stays transparent. Returns a fresh 256-entry array.
 */
export function mapLayerToPalette(
  layer: readonly number[],
  sourcePalette: readonly GbaColor[],
  targetPalette: readonly GbaColor[],
): number[] {
  // exact 15-bit lookup target-side
  const exact = new Map<number, number>();
  targetPalette.forEach((c, i) => {
    const k = bgr15(c);
    if (!exact.has(k)) exact.set(k, i);
  });
  // per source-index LUT (16 entries — computed lazily)
  const lut = new Int8Array(16).fill(-1);

  const out = new Array<number>(layer.length);
  for (let i = 0; i < layer.length; i++) {
    const idx = layer[i] ?? 0;
    if (idx === 0) {
      out[i] = 0;
      continue;
    }
    let mapped = lut[idx];
    if (mapped < 0) {
      const color = sourcePalette[idx] ?? TRANSPARENT_COLOR;
      const hit = exact.get(bgr15(color));
      if (hit !== undefined) {
        mapped = hit;
      } else {
        mapped = 1;
        let best = Infinity;
        for (let j = 1; j < targetPalette.length; j++) {
          const t = targetPalette[j];
          if (!t) continue;
          const d = gbaDeltaE(color, t);
          if (d < best) {
            best = d;
            mapped = j;
          }
        }
      }
      lut[idx] = mapped;
    }
    out[i] = mapped;
  }
  return out;
}

/** Insertion plan: mapped layers + generated labels for one stamp. */
export interface PrefabStampPlan {
  blocks: PrefabLayerPair[];
  labels: string[];
}

/**
 * Prepare a prefab for stamping into a sheet whose palette is `targetPalette`.
 * Empty target labels get `<NAME>_<ROW>_<COL>` so exports identify prefab
 * structures (Porymap shows them as labeled metatiles).
 */
export function planPrefabStamp(prefab: Prefab, targetPalette: readonly GbaColor[]): PrefabStampPlan {
  const safeName = prefab.name.toUpperCase().replace(/[^A-Z0-9_]+/g, '_').replace(/^_+|_+$/g, '') || 'PREFAB';
  return {
    blocks: prefab.blocks.map((pair) => ({
      bottom: mapLayerToPalette(pair.bottom, prefab.palette, targetPalette),
      top: mapLayerToPalette(pair.top, prefab.palette, targetPalette),
    })),
    labels: prefab.blocks.map((_b, i) => {
      const row = Math.floor(i / prefab.cols) + 1;
      const col = (i % prefab.cols) + 1;
      return `${safeName}_${row}_${col}`;
    }),
  };
}
