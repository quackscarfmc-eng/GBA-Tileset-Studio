// Porymap-compatible ZIP export for pokeemerald(-expansion) tilesets.
// 16×16 block model: each block (Porymap "metatile") is sliced into four 8×8
// subtiles per layer; identical patches (including the all-blank patch) are
// deduplicated into a single hardware tile table written to tiles.png.
//
// Multi-palette mode (colour groups): a block's `palette` field names the GBA
// palette slot its subtiles use (slot 0 = primary). Identical index patterns
// in DIFFERENT slots are different hardware tiles (dedup keys include the
// slot), tiles.png draws each tile with its own slot's colours, metatile ref
// words carry the slot in palette bits 12-15, and palettes.json slot i holds
// colour group i's palette (unused slots mirror slot 0).
//
// Porymap / pokeemerald limit a single tileset to 512 metatiles and 1024
// hardware tiles. Sheets that exceed those limits are exported as SEGMENTS:
// self-contained sub-folders (tiles.png + metatiles.bin + …), one tileset
// each. A single-segment export keeps the flat root layout so ZIP round-trip
// stays unchanged. With `groupSplit`, each colour group is instead exported
// as its own self-contained single-palette tileset folder under `groups/`.
import JSZip from 'jszip';
import type { Block, ColorGroup, GbaColor, Tilesheet } from './types';
import { BLOCK_LAYERS, BLOCK_PX, QUAD_OFFSETS, SUBTILE_PX } from './types';
import { bgr15, gbaToRgb8, TRANSPARENT_COLOR } from './color';
import { canvasToPngBlob, newCanvas } from './image';
import { isMagenta, opaqueCount } from './palette';
import { resolveBehavior } from './behaviors';
import { remapLayerToPalette } from './grouping';
import { paletteDistance } from './ciede';
import type { Prefab } from './prefabs';

/** Top-`cap` opaque colours by palette order (palettes are frequency-sorted). */
function capPalette(palette: readonly GbaColor[], cap: number): GbaColor[] {
  const out: GbaColor[] = [{ ...TRANSPARENT_COLOR }];
  for (let i = 1; i < palette.length && opaqueCount(out) < cap; i++) {
    const c = palette[i]!;
    if (!isMagenta(c)) out.push({ ...c });
  }
  while (out.length < 16) out.push({ ...TRANSPARENT_COLOR });
  return out;
}

/** Count pixels whose colour changes when a layer is remapped from → to. */
function countShiftedPixels(layer: readonly number[], from: readonly GbaColor[], to: readonly GbaColor[]): number {
  let shifted = 0;
  for (let i = 0; i < layer.length; i++) {
    const idx = layer[i] ?? 0;
    if (idx === 0) continue;
    const src = from[idx];
    if (!src) continue;
    // find the index this colour lands on (exact or nearest) in `to`
    let best = 1;
    let bestD = Infinity;
    for (let j = 1; j < to.length; j++) {
      const t = to[j]!;
      if (t.r === src.r && t.g === src.g && t.b === src.b) {
        best = j;
        bestD = -1;
        break;
      }
      const dr = t.r - src.r;
      const dg = t.g - src.g;
      const db = t.b - src.b;
      const d = dr * dr * 30 + dg * dg * 59 + db * db * 11;
      if (d < bestD) {
        bestD = d;
        best = j;
      }
    }
    if (bestD !== -1) shifted++;
  }
  return shifted;
}

export function sanitizeTilesetName(raw: string): string {
  const s = raw
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_]+/g, '_')
    .replace(/^_+|_+$/g, '');
  return s.length ? s : 'custom_tileset';
}

/* pokeemerald tileset limits (include/constants/tilesets.h) */
export const MAX_METATILES_PER_SEGMENT = 512;
export const MAX_TILES_PER_SEGMENT = 1024;

function jascPal(palette: GbaColor[]): string {
  const lines = ['JASC-PAL', '0100', '16'];
  for (let i = 0; i < 16; i++) {
    const [r, g, b] = gbaToRgb8(palette[i] ?? palette[0] ?? TRANSPARENT_COLOR);
    lines.push(`${r} ${g} ${b}`);
  }
  return lines.join('\n');
}

/* ------------------------------------------------------------------ */
/* Multi-palette slot resolution (colour groups)                        */
/* ------------------------------------------------------------------ */

/** Defensive 16-entry copy: missing/short palettes fall back to `fallback`. */
function normalizePalette16(raw: readonly GbaColor[] | undefined, fallback: readonly GbaColor[]): GbaColor[] {
  return Array.from({ length: 16 }, (_v, i) => {
    const c = raw?.[i];
    if (c && Number.isFinite(c.r) && Number.isFinite(c.g) && Number.isFinite(c.b)) {
      return { r: c.r, g: c.g, b: c.b } as GbaColor;
    }
    const f = fallback[i] ?? fallback[0] ?? TRANSPARENT_COLOR;
    return { ...f };
  });
}

/**
 * The 16 GBA palette slots for a whole sheet. With colour groups, slot i =
 * group i's palette (blocks reference it via Block.palette); slots without a
 * group mirror slot 0. Single-palette mode: all 16 slots are the sheet palette.
 */
/* ------------------------------------------------------------------ */
/* Honest GBA-slot planning (exact engine hand-off)                     */
/* ------------------------------------------------------------------ */

export interface SlotPlan {
  /** Final 16 GBA palettes (slot → palette). */
  slots: GbaColor[][];
  /** Export view of the blocks: palette fields renumbered onto slots, layers
   *  remapped ONLY where a group could not keep a private slot. */
  blocks: Block[];
  /** Empty when the mapping kept every colour bit-exact. */
  warnings: string[];
  /** True when no pixel changed through the mapping. */
  lossless: boolean;
}

/**
 * Map the studio's exact colour groups onto the GBA's 16 physical palette
 * slots — explicitly, never silently:
 *
 *  1. Groups that own ≤ 15 opaque colours keep a 1:1 slot whenever possible
 *     (their original id, else the next free slot) — pixels untouched.
 *  2. Leftover 15-colour groups first try a LOSSLESS union merge into an
 *     already-claimed slot (union ≤ 15 → both groups' colours survive), then
 *     fall back to a nearest-palette remap (explicit loss, warned).
 *  3. Hi-colour groups (> 15 opaque colours — no GBA palette can hold them)
 *     keep their top-15 colours by usage and remap; every shifted pixel is
 *     counted and warned.
 *
 * The studio state is NEVER mutated — this plans an export VIEW.
 */
export function planSlotMapping(sheet: Tilesheet): SlotPlan {
  const slot0 = normalizePalette16(sheet.palette, sheet.palette);
  const slots: GbaColor[][] = Array.from({ length: 16 }, () => slot0.map((c) => ({ ...c })));
  const warnings: string[] = [];
  const groups = (sheet.groups ?? []).filter((g) => g && Array.isArray(g.blockIds) && g.blockIds.length > 0);

  // ---- 1. direct-fit groups claim their slots ------------------------------
  const claimed = new Set<number>();
  const pending: ColorGroup[] = [];
  for (const g of groups) {
    const opaque = opaqueCount(g.palette);
    if (g.id >= 0 && g.id <= 15 && opaque <= 15 && !claimed.has(g.id)) {
      claimed.add(g.id);
      slots[g.id] = normalizePalette16(g.palette, slot0);
    } else {
      pending.push(g);
    }
  }

  const blocks: Block[] = sheet.blocks.map((b) => ({ ...b }));
  let lossless = true;

  if (pending.length === 0) {
    // every group has its own slot — pure 1:1 mapping
    return { slots, blocks, warnings, lossless: true };
  }

  // ---- 2. leftover groups: free slots → lossless union merge → remap -------
  const freeSlots: number[] = [];
  for (let s = 0; s < 16; s++) if (!claimed.has(s)) freeSlots.push(s);
  // biggest groups first — they earn the free slots and the best merges
  pending.sort((a, b) => b.blockIds.length - a.blockIds.length);

  const slotUnion = (slot: number, palette: readonly GbaColor[]): number => {
    const keys = new Set<number>();
    for (let i = 1; i < slots[slot]!.length; i++) {
      const c = slots[slot]![i]!;
      if (!isMagenta(c)) keys.add(bgr15(c));
    }
    for (let i = 1; i < palette.length; i++) {
      const c = palette[i]!;
      if (!isMagenta(c)) keys.add(bgr15(c));
    }
    return keys.size;
  };

  for (const g of pending) {
    const opaque = opaqueCount(g.palette);
    const memberIds = new Set(g.blockIds);
    const members = blocks.filter((b) => memberIds.has(b.id));

    // 2a. free slot + fits → claim verbatim (works for exact 15-colour groups)
    if (opaque <= 15 && freeSlots.length > 0) {
      const slot = freeSlots.shift()!;
      claimed.add(slot);
      slots[slot] = normalizePalette16(g.palette, slot0);
      for (const b of members) b.palette = slot;
      if (g.id > 15) {
        warnings.push(`Palette "${g.name}" (${members.length} metatiles) was assigned slot ${slot} — the sheet has more exact groups than slots; pixels are untouched.`);
      }
      continue;
    }

    // 2b. lossless union merge into a claimed slot whose union still fits
    if (opaque <= 15) {
      let bestSlot = -1;
      let bestCost = Infinity;
      for (let s = 0; s < 16; s++) {
        if (s === 0 || !claimed.has(s)) continue;
        if (slotUnion(s, g.palette) > 15) continue; // would drop colours
        const cost = paletteDistance(slots[s]!, g.palette);
        if (cost < bestCost) {
          bestCost = cost;
          bestSlot = s;
        }
      }
      if (bestSlot >= 0) {
        // grow the slot palette to the exact union (frequency order preserved)
        const unionKeys = new Map<number, GbaColor>();
        for (let i = 1; i < slots[bestSlot]!.length; i++) {
          const c = slots[bestSlot]![i]!;
          if (!isMagenta(c)) unionKeys.set(bgr15(c), c);
        }
        for (let i = 1; i < g.palette.length; i++) {
          const c = g.palette[i]!;
          if (!isMagenta(c)) unionKeys.set(bgr15(c), c);
        }
        const merged: GbaColor[] = [{ ...TRANSPARENT_COLOR }, ...unionKeys.values()];
        while (merged.length < 16) merged.push({ ...TRANSPARENT_COLOR });
        // existing slot users keep their colours (superset); new members remap EXACTLY
        let shifted = 0;
        for (const b of members) {
          shifted += countShiftedPixels(b.bottom, g.palette, merged);
          shifted += countShiftedPixels(b.top, g.palette, merged);
          b.bottom = remapLayerToPalette(b.bottom, g.palette, merged);
          b.top = remapLayerToPalette(b.top, g.palette, merged);
          b.palette = bestSlot;
        }
        slots[bestSlot] = merged;
        if (shifted === 0) {
          warnings.push(`Palette "${g.name}" (${members.length} metatiles) merged into slot ${bestSlot} — LOSSLESS (colours fit one palette together).`);
        } else {
          lossless = false;
          warnings.push(`Palette "${g.name}" merged into slot ${bestSlot} with ${shifted} shifted pixels.`);
        }
        continue;
      }
    }

    // 2c. hi-colour group or no feasible merge: top-15 + explicit remap
    const target = capPalette(g.palette, 15);
    let slot: number;
    if (freeSlots.length > 0) {
      slot = freeSlots.shift()!;
      claimed.add(slot);
      slots[slot] = target;
    } else {
      let bestSlot = 0;
      let bestCost = Infinity;
      for (let s = 1; s < 16; s++) {
        const cost = paletteDistance(slots[s]!, g.palette);
        if (cost < bestCost) {
          bestCost = cost;
          bestSlot = s;
        }
      }
      slot = bestSlot;
    }
    let shifted = 0;
    for (const b of members) {
      shifted += countShiftedPixels(b.bottom, g.palette, slots[slot]!);
      shifted += countShiftedPixels(b.top, g.palette, slots[slot]!);
      b.bottom = remapLayerToPalette(b.bottom, g.palette, slots[slot]!);
      b.top = remapLayerToPalette(b.top, g.palette, slots[slot]!);
      b.palette = slot;
    }
    lossless = false;
    warnings.push(
      `Palette "${g.name}" uses ${opaque} opaque colours — more than any single GBA palette can hold. Kept its top ${Math.min(15, opaque)} colours on slot ${slot}; ${shifted} pixel${shifted === 1 ? '' : 's'} shifted. The studio copy remains exact — use “Export colour groups as separate tilesets” for a lossless per-group export.`,
    );
  }

  // ---- 3. any block still pointing past slot 15 (stale groups) → slot 0 ----
  for (const b of blocks) {
    const p = b.palette ?? 0;
    if (p > 15) {
      // remap the layers too — dangling indices > 15 must never reach metatiles.bin
      const from = sheet.groups?.find((g) => g.id === p)?.palette ?? slot0;
      b.bottom = remapLayerToPalette(b.bottom, from, slot0);
      b.top = remapLayerToPalette(b.top, from, slot0);
      b.palette = 0;
      lossless = false;
    }
  }

  return { slots, blocks, warnings, lossless };
}

/* ------------------------------------------------------------------ */
/* Subtile extraction + deduplication                                  */
/* ------------------------------------------------------------------ */

const LAYERS = BLOCK_LAYERS;

/** Extract the TL,TR,BL,BR 8×8 patches of one 256-entry block layer. */
export function extractLayerPatches(layer: number[]): number[][] {
  const patches: number[][] = [];
  for (const [ox, oy] of QUAD_OFFSETS) {
    const patch = new Array<number>(SUBTILE_PX * SUBTILE_PX).fill(0);
    for (let y = 0; y < SUBTILE_PX; y++) {
      for (let x = 0; x < SUBTILE_PX; x++) {
        patch[y * SUBTILE_PX + x] = layer[(oy + y) * BLOCK_PX + (ox + x)] ?? 0;
      }
    }
    patches.push(patch);
  }
  return patches;
}

export interface SubtileTable {
  /** Unique 8×8 patches in first-appearance order (the all-blank patch is usually index 0). */
  patches: number[][];
  /** Palette slot each patch was extracted with — parallel to `patches`.
   *  Identical index patterns in different slots are DIFFERENT hardware tiles. */
  slots: number[];
  /** One packed u16 word per block-layer-quad: tile[10b] | xflip<<10 (never set) | yflip<<11 (never set) | palette<<12.
   *  The palette bits stay 0 here; buildMetatilesBin ORs the block's palette slot in. */
  refs: number[];
}

/** Slice every block layer into 8×8 patches and deduplicate them (exact-match key per palette slot). */
export function buildSubtileTableFromBlocks(blocks: readonly Block[]): SubtileTable {
  const patches: number[][] = [];
  const slots: number[] = [];
  const tileByPatch = new Map<string, number>();
  const refs: number[] = [];
  const push = (slot: number, patch: number[]): void => {
    const key = `${slot}:${patch.join(',')}`;
    const found = tileByPatch.get(key);
    if (found !== undefined) {
      refs.push(found);
      return;
    }
    const tile = patches.length;
    patches.push(patch);
    slots.push(slot);
    tileByPatch.set(key, tile);
    refs.push(tile);
  };
  for (const block of blocks) {
    const slot = block.palette ?? 0;
    for (const layer of LAYERS) {
      for (const patch of extractLayerPatches(block[layer])) push(slot, patch);
    }
  }
  return { patches, slots, refs };
}

/** Whole-sheet convenience wrapper. */
export function buildSubtileTable(sheet: Tilesheet): SubtileTable {
  return buildSubtileTableFromBlocks(sheet.blocks);
}

/* ------------------------------------------------------------------ */
/* Segmentation (Porymap 512-metatile / 1024-tile tileset limits)       */
/* ------------------------------------------------------------------ */

export interface SegmentPlan {
  /** Blocks belonging to this segment (in sheet order). */
  blocks: Block[];
  /** Index of the segment's first block within sheet.blocks. */
  startBlock: number;
  /** Unique 8×8 subtiles this segment writes to its tiles.png. */
  uniqueTiles: number;
}

/**
 * Split blocks into Porymap-safe segments: each ≤ MAX_METATILES_PER_SEGMENT
 * metatiles and ≤ MAX_TILES_PER_SEGMENT unique 8×8 subtiles. Greedy first-fit
 * walk in sheet order; a block that would overflow the current segment starts
 * a new one.
 */
export function computeSegments(sheet: Tilesheet): SegmentPlan[] {
  const segments: SegmentPlan[] = [];
  let cur: { blocks: Block[]; start: number; seen: Set<string>; tiles: number } | null = null;

  const close = () => {
    if (cur && cur.blocks.length > 0) {
      segments.push({ blocks: cur.blocks, startBlock: cur.start, uniqueTiles: cur.tiles });
    }
    cur = null;
  };

  for (let i = 0; i < sheet.blocks.length; i++) {
    const block = sheet.blocks[i]!;
    const slot = block.palette ?? 0; // palette-qualified: same pixels in different slots are different hardware tiles
    const patches: string[] = [];
    for (const layer of LAYERS) {
      for (const patch of extractLayerPatches(block[layer])) patches.push(`${slot}:${patch.join(',')}`);
    }
    // count how many of this block's patches are new to the current segment
    const fresh = new Set(patches.filter((k) => !cur || !cur.seen.has(k)));
    const wouldOverflowTiles = cur !== null && cur.tiles + fresh.size > MAX_TILES_PER_SEGMENT;
    const wouldOverflowMetatiles = cur !== null && cur.blocks.length >= MAX_METATILES_PER_SEGMENT;
    if (wouldOverflowTiles || wouldOverflowMetatiles) close();
    if (!cur) cur = { blocks: [], start: i, seen: new Set(), tiles: 0 };
    cur.blocks.push(block);
    for (const k of patches) {
      if (!cur.seen.has(k)) {
        cur.seen.add(k);
        cur.tiles++;
      }
    }
    if (cur.blocks.length >= MAX_METATILES_PER_SEGMENT) close();
  }
  close();
  return segments;
}

/* ------------------------------------------------------------------ */
/* Binary builders                                                     */
/* ------------------------------------------------------------------ */

/** 16 bytes per block: bottom TL,TR,BL,BR then top, u16 LE tile|flip|palette words.
 *  Palette bits 12-15 carry the block's GBA palette slot (0 in single-palette mode). */
function buildMetatilesBin(blocks: readonly Block[], table: SubtileTable): ArrayBuffer {
  const buf = new ArrayBuffer(blocks.length * 16);
  const view = new DataView(buf);
  blocks.forEach((block, i) => {
    const palBits = ((block.palette ?? 0) & 0xf) << 12;
    for (let w = 0; w < 8; w++) {
      const word = ((table.refs[i * 8 + w] ?? 0) & 0x3ff) | palBits;
      view.setUint16(i * 16 + w * 2, word, true);
    }
  });
  return buf;
}

/** 2 bytes per block: behavior(9b) | layerType<<9 | encounter<<11 | terrain<<12. */
function buildAttributesBin(blocks: readonly Block[]): ArrayBuffer {
  const buf = new ArrayBuffer(blocks.length * 2);
  const view = new DataView(buf);
  blocks.forEach((b, i) => {
    const behavior = resolveBehavior(b.behavior) & 0x1ff;
    const v = (behavior | (b.layerType << 9) | (b.encounter ? 1 << 11 : 0) | ((b.terrain & 7) << 12)) >>> 0;
    view.setUint16(i * 2, v, true);
  });
  return buf;
}

/** Labels for one segment; `id` is the metatile index WITHIN the tileset. */
function buildLabelsJson(name: string, blocks: readonly Block[]): string {
  const out: Record<string, { id: number; position: string }> = {};
  blocks.forEach((b, i) => {
    if (!b.label.trim()) return;
    const key = `${name.toUpperCase()}_${b.label.trim().toUpperCase().replace(/[^A-Z0-9_]+/g, '_')}`;
    out[key] = { id: i, position: 'bottom' };
  });
  return JSON.stringify(out, null, 4);
}

/* ------------------------------------------------------------------ */
/* tiles.png                                                           */
/* ------------------------------------------------------------------ */

const SUBTILE_COLUMNS = 16; // 128px tiles.png row = 16 hardware 8×8 subtiles

function drawPatch(ctx: CanvasRenderingContext2D, patch: number[], dx: number, dy: number, palette: GbaColor[]): void {
  for (let y = 0; y < SUBTILE_PX; y++) {
    for (let x = 0; x < SUBTILE_PX; x++) {
      const idx = patch[y * SUBTILE_PX + x] ?? 0;
      const c = palette[idx] ?? palette[0];
      const [r, g, b] = gbaToRgb8(c); // index 0 → the magenta transparent slot, exactly like before
      ctx.fillStyle = `rgb(${r},${g},${b})`;
      ctx.fillRect(dx + x, dy + y, 1, 1);
    }
  }
}

/** Draw the deduped subtiles; each patch is coloured with ITS palette slot's colours. */
async function buildTilesPng(table: SubtileTable, slots: readonly GbaColor[][]): Promise<Blob> {
  const rows = Math.max(1, Math.ceil(table.patches.length / SUBTILE_COLUMNS));
  const canvas = newCanvas(SUBTILE_COLUMNS * SUBTILE_PX, rows * SUBTILE_PX);
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('Canvas 2D unavailable — export needs a browser environment.');
  table.patches.forEach((patch, i) => {
    const dx = (i % SUBTILE_COLUMNS) * SUBTILE_PX;
    const dy = Math.floor(i / SUBTILE_COLUMNS) * SUBTILE_PX;
    drawPatch(ctx, patch, dx, dy, slots[table.slots[i] ?? 0] ?? slots[0]!);
  });
  return canvasToPngBlob(canvas);
}

/* ------------------------------------------------------------------ */
/* Per-segment file set                                                */
/* ------------------------------------------------------------------ */

export interface SegmentArtifacts {
  tilesPng: Blob;
  metatilesBin: ArrayBuffer;
  attributesBin: ArrayBuffer;
  labelsJson: string;
  uniqueTiles: number;
}

/** Build one segment's tiles.png + .bin files (tiles.png dedup is per segment; palette-qualified). */
async function buildSegmentArtifacts(
  segName: string,
  blocks: readonly Block[],
  slots: readonly GbaColor[][],
): Promise<SegmentArtifacts> {
  const table = buildSubtileTableFromBlocks(blocks);
  return {
    tilesPng: await buildTilesPng(table, slots),
    metatilesBin: buildMetatilesBin(blocks, table),
    attributesBin: buildAttributesBin(blocks),
    labelsJson: buildLabelsJson(segName, blocks), // ids are segment-relative
    uniqueTiles: table.patches.length,
  };
}

/** palettes.json slots array (Porymap modern JSON format). */
function buildPalettesJsonSlots(slots: readonly GbaColor[][]): string {
  const palettesJson = slots.map((palette) => ({
    palette: palette.map((c) => {
      const [r, g, b] = gbaToRgb8(c);
      return [r, g, b];
    }),
  }));
  return JSON.stringify(palettesJson, null, 4);
}

function writeSegmentFiles(
  folder: JSZip,
  artifacts: SegmentArtifacts,
  slots: readonly GbaColor[][],
): void {
  folder.file('tiles.png', artifacts.tilesPng);
  folder.file('metatiles.bin', artifacts.metatilesBin);
  folder.file('metatile_attributes.bin', artifacts.attributesBin);
  folder.file('metatile_labels.json', artifacts.labelsJson);
  folder.file('palettes.json', buildPalettesJsonSlots(slots));
  const palFolder = folder.folder('palettes');
  for (let i = 0; i < 16; i++) {
    palFolder?.file(`${i.toString().padStart(2, '0')}.pal`, jascPal(slots[i] ?? slots[0]!));
  }
}

/** All-16-mirrors slots array for a single-palette tileset (group folders). */
function mirroredSlots(palette: readonly GbaColor[]): GbaColor[][] {
  const p = normalizePalette16(palette, palette);
  return Array.from({ length: 16 }, () => p.map((c) => ({ ...c })));
}

/* ------------------------------------------------------------------ */
/* Per-colour-group tileset folders (groupSplit layout)                 */
/* ------------------------------------------------------------------ */

interface GroupFolderPlan {
  /** Sanitized, unique folder name under groups/. */
  folderName: string;
  group: ColorGroup;
  /** The group's member blocks in sheet order (metatile ids re-base to 0..n-1 by this order). */
  members: Block[];
  /** The single palette this folder's tileset uses (its palettes.json slot 0). */
  palette: GbaColor[];
}

interface GroupFolderInfo {
  folderName: string;
  groupName: string;
  metatiles: number;
  tiles: number; // unique subtiles total (summed per segment, like the flat README count)
  segments: number; // 1 = files sit directly in the group folder
  originalIds: number[]; // original sheet metatile ids, in re-based order
}

/**
 * One plan per colour group that actually owns blocks. Members are claimed via
 * the group's blockIds AND a matching Block.palette slot (guards against stale
 * memberships); blocks whose palette is 0/undefined are only exported when
 * colour group 0 claims them — everything else is skipped by group export.
 *
 * Hi-colour groups (> 15 opaque colours) CANNOT be a single-palette tileset:
 * their members are remapped onto the group's top-15 palette (usage ordered)
 * and every folder where that happened is reported as an explicit warning —
 * the studio copy stays exact.
 */
function planGroupFolders(sheet: Tilesheet): { plans: GroupFolderPlan[]; warnings: string[] } {
  const plans: GroupFolderPlan[] = [];
  const warnings: string[] = [];
  const usedNames = new Set<string>();
  for (const group of sheet.groups ?? []) {
    if (!group || !Array.isArray(group.blockIds)) continue;
    const memberIds = new Set(group.blockIds);
    let members = sheet.blocks.filter((b) => memberIds.has(b.id) && (b.palette ?? 0) === group.id);
    if (members.length === 0) continue; // empty / unclaimed group → no folder
    // Group 0 = primary palette slot: its blocks' indices are relative to sheet.palette.
    let palette =
      group.id === 0 ? normalizePalette16(sheet.palette, sheet.palette) : normalizePalette16(group.palette, sheet.palette);
    if (opaqueCount(group.id === 0 ? sheet.palette : group.palette) > 15) {
      // hi-colour group: cap the folder palette to the top-15 and remap members
      palette = capPalette(group.id === 0 ? sheet.palette : group.palette, 15);
      let shifted = 0;
      members = members.map((b) => {
        const from = group.id === 0 ? sheet.palette : group.palette;
        shifted += countShiftedPixels(b.bottom, from, palette);
        shifted += countShiftedPixels(b.top, from, palette);
        return {
          ...b,
          bottom: remapLayerToPalette(b.bottom, from, palette),
          top: remapLayerToPalette(b.top, from, palette),
        };
      });
      warnings.push(
        `Group folder "${group.name}" uses ${opaqueCount(group.id === 0 ? sheet.palette : group.palette)} opaque colours — capped to its top 15 for the single-palette folder (${shifted} shifted pixels).`,
      );
    }
    let folderName = sanitizeTilesetName(group.name) || `palette_${group.id + 1}`;
    if (usedNames.has(folderName)) folderName = `${folderName}_${group.id}`;
    while (usedNames.has(folderName)) folderName = `${folderName}_x`;
    usedNames.add(folderName);
    plans.push({ folderName, group, members, palette });
  }
  return { plans, warnings };
}

/**
 * Write one group's self-contained single-palette tileset folder. Every
 * metatile is re-based to id 0..n-1 (group-member order) and references
 * palette slot 0; `palette` becomes the folder's slot 0 (15 mirrors). Groups
 * exceeding the 512-metatile / 1024-tile caps are split into `_00`, `_01…`
 * subfolders via the same computeSegments logic as the segmented layout.
 */
async function writeGroupFolder(groupsRoot: JSZip, plan: GroupFolderPlan): Promise<GroupFolderInfo> {
  const folder = groupsRoot.folder(plan.folderName) ?? groupsRoot;
  // Re-based tileset: every ref word uses palette slot 0 (the group's palette).
  const rebased: Block[] = plan.members.map((b) => ({ ...b, palette: 0 }));
  const tempSheet: Tilesheet = {
    name: plan.folderName,
    columns: 8, // standard 8-block grid for a self-contained tileset
    rows: Math.max(1, Math.ceil(rebased.length / 8)),
    palette: plan.palette,
    blocks: rebased,
  };
  const slots = mirroredSlots(plan.palette);
  const segments = computeSegments(tempSheet);
  let tiles = 0;
  if (segments.length === 1) {
    const artifacts = await buildSegmentArtifacts(plan.folderName, segments[0]!.blocks, slots);
    writeSegmentFiles(folder, artifacts, slots);
    tiles = artifacts.uniqueTiles;
  } else {
    for (let i = 0; i < segments.length; i++) {
      const segName = `${plan.folderName}_${String(i).padStart(2, '0')}`;
      const segFolder = folder.folder(`_${String(i).padStart(2, '0')}`) ?? folder;
      const artifacts = await buildSegmentArtifacts(segName, segments[i]!.blocks, slots);
      writeSegmentFiles(segFolder, artifacts, slots);
      tiles += artifacts.uniqueTiles;
    }
  }
  return {
    folderName: plan.folderName,
    groupName: plan.group.name,
    metatiles: rebased.length,
    tiles,
    segments: segments.length,
    originalIds: plan.members.map((b) => b.id),
  };
}

/* ------------------------------------------------------------------ */
/* prefabs.json                                                        */
/* ------------------------------------------------------------------ */

/** Root-level prefab manifest: how prefabs map to labeled metatiles. */
function buildPrefabsJson(prefabs: readonly Prefab[]): string {
  return JSON.stringify(
    {
      version: 1,
      prefabs: prefabs.map((p) => ({
        name: p.name,
        cols: p.cols,
        rows: p.rows,
        source: p.source ?? null,
        note: 'prefab definition; metatiles stamped from this prefab are labeled <NAME>_<row>_<col> in metatile_labels.json',
      })),
    },
    null,
    2,
  );
}

/* ------------------------------------------------------------------ */
/* README (inside the ZIP)                                             */
/* ------------------------------------------------------------------ */

/** '0-37, 44, 50-63' style compression for long id lists. */
function formatIdRanges(ids: readonly number[]): string {
  if (ids.length === 0) return '(none)';
  const sorted = [...ids].sort((a, b) => a - b);
  const parts: string[] = [];
  let start = sorted[0]!;
  let prev = sorted[0]!;
  for (const id of sorted.slice(1)) {
    if (id === prev + 1) {
      prev = id;
      continue;
    }
    parts.push(start === prev ? `${start}` : `${start}-${prev}`);
    start = id;
    prev = id;
  }
  parts.push(start === prev ? `${start}` : `${start}-${prev}`);
  return parts.join(', ');
}

function tilesetJsonGuidance(name: string, metatiles: number, tileRows: number): string {
  return `3. Open the existing \`tileset.json\` in that folder (copy one from an existing tileset as a template) and confirm:
   - \`"isSecondary"\` matches your folder,
   - \`"tilesImage"\`: \`"data/tilesets/primary/general/${name}/tiles.png"\`,
   - \`"metatilesFile"\` and \`"metatileAttributesFile"\` point to the .bin files above,
   - \`"numTiles"\` = 16 × ${tileRows} = ${SUBTILE_COLUMNS * tileRows} (one entry per 8×8 subtile slot in tiles.png),
   - \`"numMetatiles"\` = ${metatiles},
   - \`"numPalettes"\` = 16.`;
}

function buildReadme(
  name: string,
  sheet: Tilesheet,
  segments: SegmentPlan[],
  artifacts: SegmentArtifacts[],
  extra?: { hasPrefabs?: boolean },
): string {
  const segmented = segments.length > 1;
  const totalTiles = artifacts.reduce((s, a) => s + a.uniqueTiles, 0);
  const groups = sheet.groups ?? [];
  const multiPalette = groups.length > 0;

  /* Contents block (pre-built lines avoid nested-template noise) */
  const contents: string[] = [];
  if (segmented) {
    contents.push(
      '- ' +
        segments
          .map((_s, i) => `\`segments/${name}_${String(i).padStart(2, '0')}/\``)
          .join(', ') +
        ` — one self-contained Porymap tileset per folder (the sheet exceeds pokeemerald's ${MAX_METATILES_PER_SEGMENT}-metatile limit, so it is split into ${segments.length} segments)`,
    );
    contents.push(
      '- Each segment folder contains its own `tiles.png`, `palettes.json`, `palettes/*.pal`, `metatiles.bin`, `metatile_attributes.bin`, `metatile_labels.json`',
    );
  } else {
    contents.push(
      `- \`tiles.png\`        — tilesheet image, ${SUBTILE_COLUMNS} hardware 8×8 subtiles per row (128px wide, 4bpp)`,
    );
    contents.push(
      multiPalette
        ? "- `palettes.json`    — 16 palette slots in Porymap's modern JSON format (slot i holds colour group i's palette; slots without a group mirror slot 0)"
        : "- `palettes.json`    — 16 palette slots in Porymap's modern JSON format (slot 0 is your palette; slots 1-15 mirror it)",
    );
    contents.push('- `palettes/00.pal…15.pal` — JASC-PAL copies for legacy tooling');
    contents.push(
      multiPalette
        ? `- \`metatiles.bin\`    — ${sheet.blocks.length} metatiles (16 bytes each: bottom TL,TR,BL,BR then top, u16 LE: tile[10b] | xflip[10] | yflip[11] | palette[12-15] = the block's colour-group palette slot; this export never emits flip bits)`
        : `- \`metatiles.bin\`    — ${sheet.blocks.length} metatiles (16 bytes each: bottom TL,TR,BL,BR then top, u16 LE: tile[10b] | xflip[10] | yflip[11] | palette[12-15]; this export never emits flip bits and always uses palette 0)`,
    );
    contents.push(
      `- \`metatile_attributes.bin\` — ${sheet.blocks.length} u16 LE entries: behavior[0-8] | layerType[9-10] | encounter[11] | terrain[12-14]`,
    );
    contents.push('- `metatile_labels.json`    — Porymap metatile labels');
  }
  if (extra?.hasPrefabs) {
    contents.push(
      '- `prefabs.json` — prefab definitions; metatiles stamped from a prefab are labeled `<NAME>_<row>_<col>` in `metatile_labels.json`',
    );
  }
  contents.push(
    '- `studio_meta.json` — full GBA Tileset Studio v2 project (16×16 blocks; re-import the ZIP to keep editing everything as one project)',
  );

  /* Notes block */
  const notes: string[] = [];
  notes.push(
    '- Metatiles are edited as 16×16 pixels (two 16×16 index layers) — exactly what Porymap shows as a metatile.',
  );
  if (segmented) {
    notes.push(
      `- pokeemerald caps a tileset at ${MAX_METATILES_PER_SEGMENT} metatiles and ${MAX_TILES_PER_SEGMENT} tiles; your ${sheet.blocks.length} metatiles were split into ${segments.length} segments (${totalTiles} unique subtiles total). Segment boundaries fall in sheet order, so segment N+1 continues where segment N stopped.`,
    );
    notes.push(
      `- Metatile ids continue across segments: segment 1 starts at metatile id ${segments[1]?.startBlock ?? 0} of the full project.`,
    );
  } else {
    notes.push(
      `- Identical 8×8 subtiles (including all-blank quadrants) are deduplicated: tiles.png holds ${artifacts[0]!.uniqueTiles} unique tiles, and \`metatiles.bin\` references them by index. Expect tiles.png to be shorter than "one row per metatile".`,
    );
  }
  notes.push('- Palette index 0 is the transparent slot (magenta 255,0,255 in tiles.png).');
  notes.push(
    '- Metatile labels become `<TILESET>_<LABEL>` constants via `metatile_labels.json` (per segment, ids are segment-relative).',
  );
  notes.push(
    '- Re-import this ZIP into GBA Tileset Studio to continue editing: `studio_meta.json` restores the full unsegmented project pixel-perfectly.',
  );
  if (multiPalette) {
    notes.push('');
    notes.push('## Multi-palette export (colour groups)');
    notes.push('');
    notes.push(
      `- This sheet uses ${groups.length} colour groups: every metatile's 8×8 subtiles reference one GBA palette slot via the palette bits (12-15) of its \`metatiles.bin\` ref words.`,
    );
    notes.push(
      '- `palettes.json` slot i holds colour group i\'s 16-color palette (slots without a group mirror slot 0); tiles.png draws each tile with its own slot\'s colours.',
    );
    notes.push(
      '- Identical pixel patterns in different palette slots are exported as separate hardware tiles (they resolve to different colours on hardware).',
    );
  }
  if (extra?.hasPrefabs) {
    notes.push(
      '- `prefabs.json` documents reusable multi-metatile structures; every metatile stamped from a prefab keeps its `<PREFAB>_<row>_<col>` label constant in `metatile_labels.json`.',
    );
  }

  const porymapStep = segmented
    ? '5. In Porymap, each segment appears as its own tileset after rebuilding (`make`); assign metatile behaviors/labels as usual.'
    : '5. In Porymap, the tileset appears after rebuilding (`make`); assign metatile behaviors/labels as usual.';

  const installSteps = segmented
    ? segments
        .map((seg, i) => {
          const segName = `${name}_${String(i).padStart(2, '0')}`;
          const tileRows = Math.max(1, Math.ceil(artifacts[i]!.uniqueTiles / SUBTILE_COLUMNS));
          return [
            `### Segment ${i} — \`${segName}\` (${seg.blocks.length} metatiles, ${artifacts[i]!.uniqueTiles} tiles)`,
            '',
            `1. Create the folder \`data/tilesets/primary/general/${segName}/\` (or secondary/... as appropriate).`,
            `2. Copy everything from \`segments/${segName}/\` into it.`,
            tilesetJsonGuidance(segName, seg.blocks.length, tileRows),
            `4. Register a tileset header (e.g. \`gTileset_${segName}\`) in \`src/data/tilesets/headers.h\` and \`headers.c\`.`,
            '',
          ].join('\n');
        })
        .join('\n')
    : (() => {
        const tileRows = Math.max(1, Math.ceil(artifacts[0]!.uniqueTiles / SUBTILE_COLUMNS));
        return `1. Create the folder \`data/tilesets/primary/general/${name}/\` (or secondary/... as appropriate).
2. Copy \`tiles.png\`, \`palettes.json\`, \`metatiles.bin\`, \`metatile_attributes.bin\` into it.
${tilesetJsonGuidance(name, sheet.blocks.length, tileRows)}
4. Update \`src/data/tilesets/headers.h\` (or the expansion equivalent) with the tileset header if adding a brand-new tileset, then add it to \`src/data/tilesets/headers.c\`.`;
      })();

  return `# ${name} — Porymap tileset export (pokeemerald / pokeemerald-expansion)

Generated by GBA Tileset Studio (16×16 editing model).

## Contents
${contents.join('\n')}

## How to install into pokeemerald
${installSteps}
${porymapStep}

## Notes
${notes.join('\n')}
`;
}

/**
 * README for the groupSplit layout: one self-contained single-palette tileset
 * folder per colour group, with the original ↔ re-based metatile id mapping.
 */
function buildGroupedReadme(name: string, sheet: Tilesheet, infos: GroupFolderInfo[], hasPrefabs: boolean): string {
  const totalSegments = infos.reduce((s, g) => s + g.segments, 0);

  const contents: string[] = [];
  contents.push(
    '- ' +
      infos.map((g) => `\`groups/${g.folderName}/\``).join(', ') +
      ` — one self-contained single-palette Porymap tileset per colour group (${infos.length} groups, ${totalSegments} tileset${totalSegments === 1 ? '' : 's'} total)`,
  );
  contents.push(
    '- Each group folder holds its own `tiles.png`, `palettes.json` (slot 0 = that group\'s palette; slots 1-15 mirror it), `palettes/00.pal…15.pal`, `metatiles.bin`, `metatile_attributes.bin`, `metatile_labels.json`',
  );
  contents.push(
    `- Groups exceeding pokeemerald's ${MAX_METATILES_PER_SEGMENT}-metatile / ${MAX_TILES_PER_SEGMENT}-tile caps are further split into \`_00\`, \`_01\`… subfolders inside the group folder — one tileset each`,
  );
  if (hasPrefabs) {
    contents.push(
      '- `prefabs.json` — prefab definitions; metatiles stamped from a prefab are labeled `<NAME>_<row>_<col>` in `metatile_labels.json`',
    );
  }
  contents.push(
    '- `studio_meta.json` — the COMPLETE unsplit GBA Tileset Studio v2 project (all metatiles incl. every colour group; re-import the ZIP to keep editing everything as one multi-palette project)',
  );

  const installSteps = infos
    .map((g) => {
      const tileRows = Math.max(1, Math.ceil(g.tiles / SUBTILE_COLUMNS));
      const lines = [
        `### \`groups/${g.folderName}/\` — “${g.groupName}” (${g.metatiles} metatiles, ${g.tiles} tiles${g.segments > 1 ? `, ${g.segments} segments` : ''})`,
        '',
        `1. Create the folder \`data/tilesets/primary/general/${g.folderName}/\` (or secondary/... as appropriate).`,
        `2. Copy everything from \`groups/${g.folderName}/\` into it.`,
      ];
      if (g.segments > 1) {
        lines.push(
          `   - This group exceeded the ${MAX_METATILES_PER_SEGMENT}-metatile / ${MAX_TILES_PER_SEGMENT}-tile caps and was split into \`${g.folderName}_00\`…\`${g.folderName}_${String(g.segments - 1).padStart(2, '0')}\` — copy each \`_00\`-style subfolder as its own tileset (metatile ids continue across subfolders).`,
        );
      }
      lines.push(
        `3. In \`tileset.json\`: \`"tilesImage"\` → \`.../${g.folderName}/tiles.png\`, \`"numMetatiles"\` = ${g.metatiles}, \`"numTiles"\` = 16 × ${tileRows} = ${SUBTILE_COLUMNS * tileRows}, \`"numPalettes"\` = 16, and point \`"metatilesFile"\` / \`"metatileAttributesFile"\` at the .bin files.`,
        `4. Register a tileset header (e.g. \`gTileset_${g.folderName}\`) in \`src/data/tilesets/headers.h\` and \`headers.c\`.`,
        `- Original → re-based metatile ids: original ids ${formatIdRanges(g.originalIds)} map to re-based ids 0…${g.metatiles - 1} in sheet order (\`metatile_labels.json\` is prefixed with \`${g.folderName.toUpperCase()}_\`).`,
        '',
      );
      return lines.join('\n');
    })
    .join('\n');

  const notes: string[] = [];
  notes.push(
    `- The source sheet uses ${sheet.groups?.length ?? infos.length} colour groups; each folder flattens ONE group into a conventional single-palette tileset: every \`metatiles.bin\` ref word uses palette slot 0, and slot 0 is that group's optimised 16-colour palette.`,
  );
  notes.push(
    '- Metatile ids are re-based per folder (0…n-1, group-member order); the mapping back to the original project ids is listed per group above.',
  );
  notes.push(
    '- Metatiles whose palette slot is 0/undefined (the primary palette) are exported only when colour group 0 claims them; other ungrouped metatiles are not part of any group folder.',
  );
  if (hasPrefabs) {
    notes.push(
      '- `prefabs.json` documents reusable multi-metatile structures; every metatile stamped from a prefab keeps its `<PREFAB>_<row>_<col>` label constant in `metatile_labels.json`.',
    );
  }
  notes.push(
    '- Re-import this ZIP into GBA Tileset Studio: `studio_meta.json` restores the full unsplit multi-palette project pixel-perfectly.',
  );

  return `# ${name} — Porymap tileset export, split by colour group (pokeemerald / pokeemerald-expansion)

Generated by GBA Tileset Studio (16×16 editing model).

## Contents
${contents.join('\n')}

## How to install into pokeemerald
${installSteps}
In Porymap, each group folder appears as its own tileset after rebuilding (\`make\`); assign metatile behaviors/labels as usual.

## Colour groups / multi-palette notes
${notes.join('\n')}
`;
}

/* ------------------------------------------------------------------ */
/* ZIP assembly                                                        */
/* ------------------------------------------------------------------ */

export interface ExportResult {
  blob: Blob;
  fileName: string;
  /** Number of Porymap tileset segments written (1 = flat layout; groupSplit
   *  exports count every per-group tileset folder incl. intra-group segments). */
  segments: number;
  /** Number of colour-group folders written (groupSplit exports only). */
  groups?: number;
  /** Explicit GBA-slot mapping notes. Empty = the export kept every colour
   *  bit-exact. The studio state is never altered by these remaps. */
  warnings: string[];
  /** True when the exported files represent every pixel at its exact colour. */
  lossless: boolean;
}

/** Optional multi-palette / prefab switches for buildPorymapZip. */
export interface PorymapExportOptions {
  /** Export one self-contained single-palette tileset folder per colour group
   *  under `groups/` (needs sheet.groups with >1 group; falls back to the
   *  standard layout otherwise). */
  groupSplit?: boolean;
  /** Non-empty → a root-level `prefabs.json` documents prefab → metatile
   *  label mapping. */
  prefabs?: Prefab[];
}

/** Build the Porymap-ready ZIP entirely client-side. */
export async function buildPorymapZip(
  name: string,
  sheet: Tilesheet,
  opts?: PorymapExportOptions,
): Promise<ExportResult> {
  const clean = sanitizeTilesetName(name);
  const zip = new JSZip();
  const hasPrefabs = !!opts?.prefabs && opts.prefabs.length > 0;
  const prefabsJson = hasPrefabs ? buildPrefabsJson(opts!.prefabs!) : null;

  /* ---- groupSplit layout: one single-palette tileset folder per colour group ---- */
  if (opts?.groupSplit && (sheet.groups?.length ?? 0) > 1) {
    const { plans, warnings: groupWarnings } = planGroupFolders(sheet);
    if (plans.length > 0) {
      const groupsRoot = zip.folder('groups');
      if (!groupsRoot) throw new Error('JSZip could not create the groups/ folder.');
      const infos: GroupFolderInfo[] = [];
      for (const plan of plans) infos.push(await writeGroupFolder(groupsRoot, plan));
      zip.file('studio_meta.json', JSON.stringify({ version: 2, name: clean, sheet }, null, 2));
      if (prefabsJson) zip.file('prefabs.json', prefabsJson);
      zip.file('README.md', buildGroupedReadme(clean, sheet, infos, hasPrefabs));
      const blob = await zip.generateAsync({ type: 'blob', compression: 'DEFLATE' });
      return {
        blob,
        fileName: `${clean}_porymap.zip`,
        segments: infos.reduce((s, g) => s + g.segments, 0),
        groups: infos.length,
        warnings: groupWarnings,
        lossless: groupWarnings.length === 0,
      };
    }
    // every group empty → fall through to the standard layout
  }

  /* ---- standard layout: flat root (single segment) or segments/ folders ---- */
  // Honest slot planning: exact groups → 16 physical slots with explicit,
  // per-group warnings when the GBA format forces a colour decision.
  const plan = planSlotMapping(sheet);
  const slots = plan.slots;
  const exportSheet: Tilesheet = { ...sheet, blocks: plan.blocks };
  const segments = computeSegments(exportSheet);
  const artifacts: SegmentArtifacts[] = [];
  for (let i = 0; i < segments.length; i++) {
    const segName = `${clean}_${String(i).padStart(2, '0')}`;
    artifacts.push(await buildSegmentArtifacts(segName, segments[i]!.blocks, slots));
  }

  if (segments.length === 1) {
    /* flat layout — identical to a non-segmented export (round-trip safe) */
    zip.file('tiles.png', artifacts[0]!.tilesPng);

    // 16 palette slots (Porymap expects 16); group palettes live in their own slots.
    zip.file('palettes.json', buildPalettesJsonSlots(slots));

    const palFolder = zip.folder('palettes');
    for (let i = 0; i < 16; i++) {
      palFolder?.file(`${i.toString().padStart(2, '0')}.pal`, jascPal(slots[i] ?? slots[0]!));
    }

    zip.file('metatiles.bin', artifacts[0]!.metatilesBin);
    zip.file('metatile_attributes.bin', artifacts[0]!.attributesBin);
    zip.file('metatile_labels.json', artifacts[0]!.labelsJson);
  } else {
    /* segmented layout — one self-contained tileset folder per segment */
    const segRoot = zip.folder('segments');
    segments.forEach((_seg, i) => {
      const segName = `${clean}_${String(i).padStart(2, '0')}`;
      const folder = segRoot?.folder(segName);
      if (folder) writeSegmentFiles(folder, artifacts[i]!, slots);
    });
  }

  if (prefabsJson) zip.file('prefabs.json', prefabsJson);
  zip.file('studio_meta.json', JSON.stringify({ version: 2, name: clean, sheet }, null, 2));
  zip.file('README.md', buildReadme(clean, sheet, segments, artifacts, { hasPrefabs }));

  const blob = await zip.generateAsync({ type: 'blob', compression: 'DEFLATE' });
  return { blob, fileName: `${clean}_porymap.zip`, segments: segments.length, warnings: plan.warnings, lossless: plan.lossless };
}

/** Quick stats for the export dialog. */
export function exportStats(sheet: Tilesheet): string[] {
  const segments = computeSegments(sheet);
  const usedColors = new Set<number>();
  for (const block of sheet.blocks) {
    for (const layer of LAYERS) for (const p of block[layer]) usedColors.add(p);
  }
  const bgrValues = new Set(sheet.palette.map((c) => '0x' + bgr15(c).toString(16).toUpperCase()));
  const lines = [
    `${sheet.columns}×${sheet.rows} tiles (${sheet.blocks.length} metatiles)`,
    `${segments.length === 1 ? segments[0]!.uniqueTiles : segments.reduce((s, seg) => s + seg.uniqueTiles, 0)} unique 8×8 subtiles (${sheet.blocks.length * 8} quadrant refs)`,
    `${usedColors.size} palette indices used`,
    `${bgrValues.size} unique 15-bit colors`,
  ];
  lines.push(
    segments.length > 1
      ? `⚠ ${segments.length} Porymap segments (max ${MAX_METATILES_PER_SEGMENT} metatiles/tileset)`
      : `${sheet.blocks.length}/${MAX_METATILES_PER_SEGMENT} of the Porymap metatile limit used`,
  );
  if ((sheet.groups?.length ?? 0) > 0) {
    const g = sheet.groups!;
    const hiColor = g.filter((gr) => opaqueCount(gr.palette) > 15);
    const overSlots = g.length > 16;
    lines.push(
      `${g.length} exact colour group${g.length === 1 ? '' : 's'} — ${hiColor.length > 0 ? `${hiColor.length} hi-colour (kept verbatim in-studio)` : 'all GBA-palette sized'}`,
    );
    if (overSlots || hiColor.length > 0) {
      const plan = planSlotMapping(sheet);
      lines.push(
        plan.lossless
          ? '✓ slot mapping keeps every colour bit-exact'
          : `⚠ GBA slot mapping shifts colours — ${plan.warnings.length} explicit note${plan.warnings.length === 1 ? '' : 's'} (per-group split export stays lossless)`,
      );
    } else {
      lines.push(`✓ fits the 16 GBA palette slots 1:1 — lossless export`);
    }
  }
  return lines;
}
