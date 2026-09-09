// Palette-shape rules shared by the store, renderer, grouping engine and
// exporter. One home so the "slot 0 is the transparent filler" contract and
// the block→palette resolution can never drift between call sites.
import type { Block, GbaColor, Tilesheet } from './types';

/** The reserved transparent slot colour (GBA magenta convention). */
export function isMagenta(c: GbaColor): boolean {
  return c.r === 31 && c.g === 0 && c.b === 31;
}

/** Opaque (non-transparent-filler) entry count of a palette; slot 0 never counts. */
export function opaqueCount(palette: readonly GbaColor[]): number {
  let n = 0;
  for (let i = 1; i < palette.length; i++) {
    if (!isMagenta(palette[i]!)) n++;
  }
  return n;
}

/**
 * Effective palette for one block: its colour-group palette (multi-palette
 * mode) or the sheet primary. Tolerates a missing block (treated as slot 0).
 * Shared by the sheet renderer and the block previews so both stay in sync.
 */
export function effectivePalette(sheet: Tilesheet, block: Block | undefined): GbaColor[] {
  const slot = block?.palette ?? 0;
  if (slot > 0 && sheet.groups) {
    const g = sheet.groups.find((gr) => gr.id === slot);
    if (g) return g.palette;
  }
  return sheet.palette;
}
