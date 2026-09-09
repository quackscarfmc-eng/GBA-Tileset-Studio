// Core data model for GBA Tileset Studio (v2 — 16×16 block engine).
// All structures are JSON-serializable on purpose (zustand persist + window.__studio QA).
//
// The primary editing unit is a 16×16 "block" — what Porymap shows as a metatile.
// 8×8 hardware subtiles (SUBTILE_PX) exist only at export/import granularity:
// export.ts slices blocks into deduplicated subtile patches, import-zip.ts
// reassembles blocks from metatiles.bin refs.

/** A GBA hardware color: 5 bits per channel (0..31), 15-bit BGR in memory. */
export interface GbaColor {
  r: number; // 0..31
  g: number; // 0..31
  b: number; // 0..31
}

/** A 16×16 tile (Porymap "metatile"): two 16×16 index layers, 256 entries each, row-major. */
export interface Block {
  id: number; // metatile id (0-based sequential)
  label: string; // metatile label
  behavior: string; // 'MB_NORMAL' etc, or custom hex string like '0x2F'
  /** 0=Normal, 1=Covered, 2=Split (pokeemerald layerType bits) */
  layerType: 0 | 1 | 2;
  encounter: boolean; // attribute bit 11
  terrain: number; // 0..7, attribute bits 12-14
  /** studio metadata (not part of emerald attribute bits; kept in sidecar json) */
  priority: boolean;
  background: boolean;
  bottom: number[]; // 256 palette indices 0..15, 0 = transparent
  top: number[]; // 256 palette indices 0..15
  /** GBA palette slot this block's subtiles reference (0-15). 0 / undefined =
   *  primary palette (single-palette mode). Multi-palette mode: slot = ColorGroup id. */
  palette?: number;
}

/**
 * A colour group: blocks that share one optimised 16-color palette (one GBA
 * palette slot). Produced by the smart-indexing engine (grouping.ts); each
 * group's palette is median-cut from ONLY its member blocks, so member tiles
 * lose nothing perceptible even on huge tilesets.
 */
export interface ColorGroup {
  /** GBA palette slot 0..15 (also referenced by Block.palette). */
  id: number;
  name: string;
  /** 16 entries; index 0 is the transparent slot. */
  palette: GbaColor[];
  /** Member block IDs. */
  blockIds: number[];
}

/** A tilesheet: one 16-color palette + grid of 16×16 blocks (8 columns standard = 128px tiles.png). */
export interface Tilesheet {
  name: string;
  columns: number; // blocks per row, standard 8
  rows: number;
  /** index 0 is the transparent slot (magenta 31,0,31 by convention) */
  palette: GbaColor[]; // always 16 entries — the primary palette (slot 0)
  blocks: Block[]; // length = columns * rows
  /** Optional colour groups (multi-palette / smart-indexing mode). When
   *  present, blocks may reference group palettes via Block.palette. */
  groups?: ColorGroup[];
}

export const MAX_COLOR_GROUPS = 16; // GBA palette slots per tileset
export const OPAQUE_COLORS_PER_PALETTE = 15; // index 0 reserved for transparency

export const BLOCK_COLUMNS = 8; // blocks per sheet row
export const BLOCK_PX = 16; // pixels per block edge
export const SUBTILE_PX = 8; // hardware subtile edge (export/import granularity)

/** TL,TR,BL,BR quadrant origins of one 16×16 block, in 8×8 subtile units.
 *  Single hardware fact — import (assembly), export (slicing) and the demo
 *  composer all read this one definition so quadrant order can never drift. */
export const QUAD_OFFSETS: ReadonlyArray<readonly [number, number]> = [
  [0, 0],
  [SUBTILE_PX, 0],
  [0, SUBTILE_PX],
  [SUBTILE_PX, SUBTILE_PX],
];

/** The two editable layers, in composite order (bottom first). */
export const BLOCK_LAYERS: readonly BlockLayer[] = ['bottom', 'top'];

export type Tool = 'pencil' | 'eraser' | 'picker' | 'fill';

/** Which block layer a UI action targets. */
export type BlockLayer = 'bottom' | 'top';

export type TransparentMode = 'checker' | 'magenta';

/** Inclusive block-index range selection. */
export interface Selection {
  start: number;
  end: number;
}
