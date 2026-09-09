// Porymap ZIP import — the inverse of export.ts (round-trip).
// Parses a ZIP produced by buildPorymapZip (or an equivalent Porymap tileset
// bundle) back into a full editable project: sheet (with 16×16 blocks) + name.
//
// Path 1 — `studio_meta.json` v2 (written by our own exporter): validated and
//          restored verbatim, pixel-perfect (embeds the full Tilesheet,
//          including colour groups and per-block palette slots).
// Path 2 — `studio_meta.json` v1 (legacy 8×8 sheet + metatiles[]): converted —
//          each old metatile becomes a Block whose layers are assembled from
//          the four referenced 8×8 tiles (flips applied via flipIndices).
// Path 3 — raw Porymap files: tiles.png (must be 128px wide → 16 subtile
//          columns) + palettes.json + metatiles.bin + metatile_attributes.bin
//          (+ optional metatile_labels.json) are decoded and bit-unpacked
//          exactly per export.ts / pokeemerald spec. All 16 palette slots are
//          parsed, and each metatile's majority ref-word palette slot is
//          restored as Block.palette + colour groups (multi-palette round-trip).
import JSZip from 'jszip';
import type { Block, BlockLayer, ColorGroup, GbaColor, Tilesheet } from './types';
import { BLOCK_COLUMNS, BLOCK_LAYERS, BLOCK_PX, QUAD_OFFSETS, SUBTILE_PX } from './types';
import { bgr15, gbaToRgb8, isTransparentPixel, rgb8ToGba, TRANSPARENT_COLOR } from './color';
import { asObject, isFiniteInt, readBool, readString } from './guards';
import { METATILE_BEHAVIORS } from './behaviors';
import { fileToImageData } from './image';
import { flipIndices } from './render';
import { sanitizeTilesetName } from './export';

/** Thrown for corrupt/invalid ZIPs — message is shown verbatim in a toast. */
export class PorymapZipError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'PorymapZipError';
  }
}

/** What parsePorymapZip hands to the store. */
export interface ImportedProject {
  name: string;
  sheet: Tilesheet;
  /** 'studio_meta' = verbatim v2 restore; 'porymap' = reconstructed from bin/png/json files (incl. converted v1 meta) */
  source: 'studio_meta' | 'porymap';
}

export const TILESET_COLUMNS = 16; // 128px tiles.png → 16 hardware 8×8 subtile columns

/* ------------------------------------------------------------------ */
/* JSON file shapes                                                    */
/* ------------------------------------------------------------------ */

interface PaletteSlotJson {
  palette?: unknown;
}

/* ------------------------------------------------------------------ */
/* Small typed helpers (no `any`) — shared predicates live in guards.ts */
/* ------------------------------------------------------------------ */

function readJson(text: string, what: string): unknown {
  try {
    return JSON.parse(text) as unknown;
  } catch {
    throw new PorymapZipError(`${what} is not valid JSON — the ZIP looks corrupt.`);
  }
}

/** Reverse lookup: numeric behavior value → human-readable MB_* key (first name wins). */
const BEHAVIOR_KEY_BY_VALUE: ReadonlyMap<number, string> = (() => {
  const map = new Map<number, string>();
  for (const b of METATILE_BEHAVIORS) if (!map.has(b.value)) map.set(b.value, b.name);
  return map;
})();

/** Custom behaviors stay as numeric strings; the block editor resolves them via resolveBehavior(). */
function behaviorKey(value: number): string {
  return BEHAVIOR_KEY_BY_VALUE.get(value) ?? `0x${value.toString(16).toUpperCase()}`;
}

function deriveNameFromZip(fileName: string): string {
  const base = fileName.replace(/\\/g, '/').split('/').pop() ?? '';
  let name = sanitizeTilesetName(base.replace(/\.[^.]+$/, ''));
  // our exporter names ZIPs `<name>_porymap.zip` — strip the suffix to restore the original name
  if (name.endsWith('_porymap')) name = name.slice(0, -'_porymap'.length).replace(/_+$/, '');
  return name.length ? name : 'custom_tileset';
}

/* ------------------------------------------------------------------ */
/* palettes.json → GbaColor[16] (slot 0) + full 16-slot parse           */
/* ------------------------------------------------------------------ */

/** Parse ONE slot's "palette" color array into a 16-entry GbaColor palette. */
function parseSlotColors(colors: unknown, what: string): GbaColor[] {
  if (!Array.isArray(colors) || colors.length === 0) {
    throw new PorymapZipError(`${what} is missing its "palette" color array.`);
  }
  const palette: GbaColor[] = Array.from({ length: 16 }, () => ({ ...TRANSPARENT_COLOR }));
  for (let i = 0; i < Math.min(16, colors.length); i++) {
    const c = colors[i];
    if (!Array.isArray(c) || c.length < 3 || !c.every(isFiniteInt)) {
      throw new PorymapZipError(`${what} color ${i} is not an [r,g,b] triplet.`);
    }
    const [r, g, b] = c as [number, number, number];
    if (r < 0 || r > 255 || g < 0 || g > 255 || b < 0 || b > 255) {
      throw new PorymapZipError(`${what} color ${i} has out-of-range 8-bit channels.`);
    }
    palette[i] = rgb8ToGba(r, g, b);
  }
  return palette;
}

/**
 * Parse ALL palette slots of a Porymap `palettes.json`. Slot 0 is strictly
 * validated (authoritative); any later slot that is absent/incomplete/corrupt
 * falls back to slot 0's colors (exactly what single-palette exports write).
 * Always returns 16 slots.
 */
export function parsePalettesJsonSlots(raw: unknown): GbaColor[][] {
  if (!Array.isArray(raw) || raw.length === 0) {
    throw new PorymapZipError('palettes.json must be an array of palette slots.');
  }
  const slot0Obj = asObject(raw[0]) as PaletteSlotJson | null;
  const slot0 = parseSlotColors(slot0Obj ? slot0Obj['palette'] : undefined, 'palettes.json slot 0');
  const slots: GbaColor[][] = Array.from({ length: 16 }, () => slot0.map((c) => ({ ...c })));
  for (let s = 1; s < 16 && s < raw.length; s++) {
    const o = asObject(raw[s]) as PaletteSlotJson | null;
    const colors = o ? o['palette'] : undefined;
    if (!Array.isArray(colors) || colors.length === 0) continue; // absent slot → mirror slot 0
    try {
      slots[s] = parseSlotColors(colors, `palettes.json slot ${s}`);
    } catch {
      // corrupt/incomplete slot → keep slot 0's colors
    }
  }
  return slots;
}

/* ------------------------------------------------------------------ */
/* metatiles.bin word unpacking                                        */
/* ------------------------------------------------------------------ */

/** One unpacked u16 metatiles.bin ref: tile(10b) | flipX<<10 | flipY<<11 | palette<<12. */
export interface TileRef {
  tile: number;
  xflip: boolean;
  yflip: boolean;
  palette: number;
}

/** u16 LE ref word: tile(10b) | flipX(1b)<<10 | flipY(1b)<<11 | palette(4b)<<12. */
export function unpackLayerTile(word: number): TileRef {
  return {
    tile: word & 0x3ff,
    xflip: (word & (1 << 10)) !== 0,
    yflip: (word & (1 << 11)) !== 0,
    palette: (word >> 12) & 0xf,
  };
}

/** u16 LE attribute word: behavior(9b) | layerType<<9 (2b) | encounter<<11 (1b) | terrain<<12 (3b). */
export function unpackAttributes(word: number): {
  behavior: string;
  layerType: 0 | 1 | 2;
  encounter: boolean;
  terrain: number;
} {
  return {
    behavior: behaviorKey(word & 0x1ff),
    layerType: (((word >> 9) & 3) === 3 ? 2 : ((word >> 9) & 3)) as 0 | 1 | 2,
    encounter: (word & (1 << 11)) !== 0,
    terrain: (word >> 12) & 7,
  };
}

/* ------------------------------------------------------------------ */
/* metatile_labels.json                                                */
/* ------------------------------------------------------------------ */

/** Attach labels by block id; strips the exported `<NAME>_` constant prefix when it matches. */
export function applyLabels(blocks: Block[], raw: unknown, projectName: string): void {
  const obj = asObject(raw);
  if (!obj) return;
  const prefix = `${projectName.toUpperCase()}_`;
  for (const [key, entry] of Object.entries(obj)) {
    const e = asObject(entry);
    const id = e?.['id'];
    if (!e || !isFiniteInt(id) || id < 0) continue;
    const block = blocks.find((b) => b.id === id);
    if (!block) continue;
    const label = key.startsWith(prefix) ? key.slice(prefix.length) : key;
    if (label) block.label = label;
  }
}

/* ------------------------------------------------------------------ */
/* tiles.png decode + pixel → palette-index mapping                    */
/* ------------------------------------------------------------------ */

/**
 * Map RGBA pixels to palette indices: exact 15-bit BGR match wins, then
 * nearest color (luma-weighted), transparent alpha / magenta → index 0.
 */
export function mapPixelsToIndices(img: ImageData, palette: GbaColor[]): number[] {
  const exact = new Map<number, number>();
  palette.forEach((c, i) => {
    const k = bgr15(c);
    if (!exact.has(k)) exact.set(k, i);
  });
  const rgb8 = palette.map((c) => gbaToRgb8(c));
  const nearest = (r: number, g: number, b: number): number => {
    let best = palette.length > 1 ? 1 : 0; // index 0 is the transparent slot
    let bestD = Infinity;
    for (let i = best; i < palette.length; i++) {
      const [pr, pg, pb] = rgb8[i];
      const dr = r - pr;
      const dg = g - pg;
      const db = b - pb;
      const d = dr * dr * 30 + dg * dg * 59 + db * db * 11;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  };

  const px = img.data;
  const out = new Array<number>(img.width * img.height).fill(0);
  const cache = new Map<number, number>(); // 8-bit rgb key → index for non-exact colors
  for (let i = 0, p = 0; i < px.length; i += 4, p++) {
    const r = px[i];
    const g = px[i + 1];
    const b = px[i + 2];
    const a = px[i + 3];
    if (isTransparentPixel(r, g, b, a)) {
      out[p] = 0;
      continue;
    }
    const k = bgr15(rgb8ToGba(r, g, b));
    const hit = exact.get(k);
    if (hit !== undefined) {
      out[p] = hit;
      continue;
    }
    const cacheKey = (r << 16) | (g << 8) | b;
    const cached = cache.get(cacheKey);
    out[p] = cached ?? nearest(r, g, b);
    if (cached === undefined) cache.set(cacheKey, out[p]);
  }
  return out;
}

/* ------------------------------------------------------------------ */
/* Shared block/sheet assembly helpers                                 */
/* ------------------------------------------------------------------ */

function blankLayer(): number[] {
  return new Array<number>(BLOCK_PX * BLOCK_PX).fill(0);
}

function blankBlock(id: number): Block {
  return {
    id,
    label: `BLOCK_${id}`,
    behavior: 'MB_NORMAL',
    layerType: 0,
    encounter: false,
    terrain: 0,
    priority: false,
    background: false,
    bottom: blankLayer(),
    top: blankLayer(),
  };
}

/** Reconstructed/converted projects always fill a whole 8-column grid. */
function padBlocksToGrid(blocks: Block[]): Block[] {
  const out = [...blocks];
  const rows = Math.max(1, Math.ceil(out.length / BLOCK_COLUMNS));
  while (out.length < rows * BLOCK_COLUMNS) out.push(blankBlock(out.length));
  return out;
}

/** Place one 8×8 patch (optionally flipped) into a 256-entry layer quadrant.
 *  Shared with the store's v1 persist migration — same hardware quadrant
 *  order, one implementation. */
export function placeQuad(layer: number[], patch: number[], quad: number, xflip: boolean, yflip: boolean): void {
  const flipped = flipIndices(patch, SUBTILE_PX * SUBTILE_PX, xflip, yflip);
  const [ox, oy] = QUAD_OFFSETS[quad];
  for (let y = 0; y < SUBTILE_PX; y++) {
    for (let x = 0; x < SUBTILE_PX; x++) {
      layer[(oy + y) * BLOCK_PX + (ox + x)] = flipped[y * SUBTILE_PX + x] ?? 0;
    }
  }
}

/* ------------------------------------------------------------------ */
/* studio_meta.json v2 validation (verbatim restore path)              */
/* ------------------------------------------------------------------ */

function validatePalette(raw: unknown, what: string): GbaColor[] {
  if (!Array.isArray(raw) || raw.length !== 16) {
    throw new PorymapZipError(`${what} palette must have exactly 16 entries.`);
  }
  return raw.map((c, i) => parseGba(c, `${what} palette entry ${i}`));
}

/** One 5-bit GBA colour ({r,g,b} each 0..31). */
function parseGba(raw: unknown, what: string): GbaColor {
  const o = asObject(raw);
  const r = o?.['r'];
  const g = o?.['g'];
  const b = o?.['b'];
  if (!isFiniteInt(r) || !isFiniteInt(g) || !isFiniteInt(b) || r < 0 || r > 31 || g < 0 || g > 31 || b < 0 || b > 31) {
    throw new PorymapZipError(`${what} is not a 5-bit GBA color.`);
  }
  return { r, g, b };
}

function validateBlock(raw: unknown, what: string): Block {
  const o = asObject(raw);
  if (!o) throw new PorymapZipError(`studio_meta.json: ${what} is not an object.`);
  const id = o['id'];
  const layerType = o['layerType'];
  const terrain = o['terrain'];
  if (!isFiniteInt(id) || id < 0) throw new PorymapZipError(`studio_meta.json: ${what} has an invalid id.`);
  if (layerType !== 0 && layerType !== 1 && layerType !== 2) {
    throw new PorymapZipError(`studio_meta.json: ${what} has an invalid layerType.`);
  }
  if (!isFiniteInt(terrain) || terrain < 0 || terrain > 7) {
    throw new PorymapZipError(`studio_meta.json: ${what} has an invalid terrain.`);
  }
  const readLayer = (key: string): number[] => {
    const pixels = o[key];
    if (
      !Array.isArray(pixels) ||
      pixels.length !== BLOCK_PX * BLOCK_PX ||
      // 0..255: hi-colour group palettes index past 15 (lossless engine)
      !pixels.every((p) => isFiniteInt(p) && p >= 0 && p <= 255)
    ) {
      throw new PorymapZipError(`studio_meta.json: ${what}.${key} has invalid pixels (need 256 indices 0-255).`);
    }
    return [...pixels];
  };
  // optional GBA palette slot (multi-palette mode); extra/unknown fields are ignored
  const paletteSlot = o['palette'];
  return {
    id,
    label: readString(o['label']),
    behavior: readString(o['behavior']) || 'MB_NORMAL',
    layerType,
    encounter: readBool(o['encounter']),
    terrain,
    priority: readBool(o['priority']),
    background: readBool(o['background']),
    bottom: readLayer('bottom'),
    top: readLayer('top'),
    ...(isFiniteInt(paletteSlot) && paletteSlot >= 0 && paletteSlot <= 255 ? { palette: paletteSlot } : {}),
  };
}

/** studio_meta.json v2 colour group (multi-palette mode). */
function validateColorGroup(raw: unknown, what: string): ColorGroup {
  const o = asObject(raw);
  if (!o) throw new PorymapZipError(`studio_meta.json: ${what} is not an object.`);
  const id = o['id'];
  // ids reach 255: the exact engine can produce more than 16 groups (slot
  // mapping happens at export time)
  if (!isFiniteInt(id) || id < 0 || id > 255) {
    throw new PorymapZipError(`studio_meta.json: ${what} has an invalid palette-slot id (0-255).`);
  }
  // Group palettes are EXACT and variable-length (1..256 entries — hi-colour
  // groups keep every colour verbatim); pad short tails to the 16-slot shape.
  const paletteRaw = o['palette'];
  if (!Array.isArray(paletteRaw) || paletteRaw.length < 1 || paletteRaw.length > 256) {
    throw new PorymapZipError(`studio_meta.json: ${what} palette must have 1..256 entries.`);
  }
  const parsed = paletteRaw.map((c, i) => parseGba(c, `${what}[${i}]`));
  const palette: GbaColor[] = Array.from({ length: Math.max(16, parsed.length) }, (_v, i) =>
    i < parsed.length ? parsed[i]! : { ...TRANSPARENT_COLOR },
  );
  const blockIdsRaw = o['blockIds'];
  if (!Array.isArray(blockIdsRaw) || !blockIdsRaw.every((v) => isFiniteInt(v) && v >= 0)) {
    throw new PorymapZipError(`studio_meta.json: ${what} has an invalid blockIds array.`);
  }
  return { id, name: readString(o['name']), palette, blockIds: [...blockIdsRaw] };
}

function validateSheetV2(sheetRaw: Record<string, unknown>, fallbackName: string): Tilesheet {
  const columns = sheetRaw['columns'];
  const rows = sheetRaw['rows'];
  if (!isFiniteInt(columns) || columns <= 0 || !isFiniteInt(rows) || rows <= 0) {
    throw new PorymapZipError('studio_meta.json sheet has invalid columns/rows.');
  }
  const palette = validatePalette(sheetRaw['palette'], 'studio_meta.json sheet');
  const blocksRaw = sheetRaw['blocks'];
  if (!Array.isArray(blocksRaw) || blocksRaw.length !== columns * rows) {
    throw new PorymapZipError(
      `studio_meta.json sheet blocks count (${Array.isArray(blocksRaw) ? blocksRaw.length : 'none'}) does not match ${columns}×${rows}.`,
    );
  }
  const blocks = blocksRaw.map((b, i) => validateBlock(b, `block ${i}`));
  const name = readString(sheetRaw['name']) || fallbackName;
  // colour groups (multi-palette mode) — absent/undefined is fine, corrupt is not
  const groupsRaw = sheetRaw['groups'];
  if (groupsRaw !== undefined && groupsRaw !== null) {
    if (!Array.isArray(groupsRaw)) {
      throw new PorymapZipError('studio_meta.json sheet groups must be an array.');
    }
    const groups = groupsRaw.map((g, i) => validateColorGroup(g, `colour group ${i}`));
    return { name, columns, rows, palette, blocks, groups };
  }
  return { name, columns, rows, palette, blocks };
}

/* ------------------------------------------------------------------ */
/* studio_meta.json v1 → v2 conversion (legacy 8×8 model)              */
/* ------------------------------------------------------------------ */

const LAYERS = BLOCK_LAYERS;

function readQuadRefs(v: unknown, what: string): Array<TileRef | null> {
  if (!Array.isArray(v) || v.length !== 4) {
    throw new PorymapZipError(`studio_meta.json: ${what} must have exactly 4 quadrants.`);
  }
  return v.map((q) => {
    const o = asObject(q);
    if (!o) throw new PorymapZipError(`studio_meta.json: ${what} quadrant is not an object.`);
    if (o['empty'] === true) return null; // intentionally blank quadrant → transparent pixels
    const tile = o['tile'];
    if (!isFiniteInt(tile) || tile < 0 || tile > 0x3ff) return null;
    const palette = o['palette'];
    return {
      tile,
      xflip: readBool(o['xflip']),
      yflip: readBool(o['yflip']),
      palette: isFiniteInt(palette) && palette >= 0 && palette <= 15 ? palette : 0,
    };
  });
}

function v1LayerToPixels(quadsRaw: unknown, oldTiles: number[][], what: string): number[] {
  const layer = blankLayer();
  readQuadRefs(quadsRaw, what).forEach((ref, quad) => {
    if (!ref) return;
    const src = oldTiles[ref.tile];
    if (!src) return;
    placeQuad(layer, src, quad, ref.xflip, ref.yflip);
  });
  return layer;
}

/**
 * Convert a legacy (v1) studio_meta project — 8×8 sheet.tiles + metatiles[] of
 * quadrant refs — into the 16×16 block model. Pixel-exact: each block layer is
 * assembled from its four referenced tiles with flips applied.
 */
export function convertV1StudioMeta(root: Record<string, unknown>, fallbackName: string): ImportedProject {
  const sheetRaw = asObject(root['sheet']);
  const metatilesRaw = root['metatiles'];
  if (!sheetRaw || !Array.isArray(metatilesRaw)) {
    throw new PorymapZipError('studio_meta.json is missing the legacy sheet/metatiles data.');
  }
  const palette = validatePalette(sheetRaw['palette'], 'studio_meta.json sheet');
  const tilesRaw = sheetRaw['tiles'];
  if (!Array.isArray(tilesRaw)) {
    throw new PorymapZipError('studio_meta.json is missing the legacy sheet tiles.');
  }
  const oldTiles: number[][] = tilesRaw.map((t, i) => {
    const o = asObject(t);
    const pixels = o?.['pixels'];
    if (!o || !Array.isArray(pixels) || !pixels.every((p) => isFiniteInt(p) && p >= 0 && p <= 15)) {
      throw new PorymapZipError(`studio_meta.json legacy tile ${i} has invalid pixels (need 64 indices 0-15).`);
    }
    return [...pixels];
  });

  const blocks: Block[] = metatilesRaw.map((m, i) => {
    const o = asObject(m);
    if (!o) throw new PorymapZipError(`studio_meta.json metatile ${i} is not an object.`);
    const id = o['id'];
    const layerType = o['layerType'];
    const terrain = o['terrain'];
    const lt = layerType === 1 || layerType === 2 ? layerType : 0;
    return {
      id: isFiniteInt(id) && id >= 0 ? id : i,
      label: readString(o['label']),
      behavior: readString(o['behavior']) || 'MB_NORMAL',
      layerType: lt,
      encounter: readBool(o['encounter']),
      terrain: isFiniteInt(terrain) && terrain >= 0 && terrain <= 7 ? terrain : 0,
      priority: readBool(o['priority']),
      background: readBool(o['background']),
      bottom: v1LayerToPixels(o['bottom'], oldTiles, `metatile ${i}.bottom`),
      top: v1LayerToPixels(o['top'], oldTiles, `metatile ${i}.top`),
    };
  });

  const name = readString(root['name']) || fallbackName;
  const sheet: Tilesheet = {
    name,
    columns: BLOCK_COLUMNS,
    rows: Math.max(1, Math.ceil(blocks.length / BLOCK_COLUMNS)),
    palette,
    blocks: padBlocksToGrid(blocks),
  };
  return { name, sheet, source: 'porymap' };
}

/* ------------------------------------------------------------------ */
/* Raw Porymap path: tiles.png + bin files → blocks                    */
/* ------------------------------------------------------------------ */

/** Slice tiles.png into 8×8 subtile patches (row-major, 16 columns). */
function subtilesFromTilesPng(img: ImageData, palette: GbaColor[]): number[][] {
  if (img.width !== TILESET_COLUMNS * SUBTILE_PX) {
    throw new PorymapZipError(
      `tiles.png must be ${TILESET_COLUMNS * SUBTILE_PX}px wide (16 subtile columns) — got ${img.width}px.`,
    );
  }
  if (img.height < SUBTILE_PX || img.height % SUBTILE_PX !== 0) {
    throw new PorymapZipError(
      `tiles.png height must be a multiple of ${SUBTILE_PX}px — got ${img.height}px.`,
    );
  }
  const indices = mapPixelsToIndices(img, palette);
  const subtileRows = img.height / SUBTILE_PX;
  const patches: number[][] = [];
  for (let p = 0; p < TILESET_COLUMNS * subtileRows; p++) {
    const tx = (p % TILESET_COLUMNS) * SUBTILE_PX;
    const ty = Math.floor(p / TILESET_COLUMNS) * SUBTILE_PX;
    const patch = new Array<number>(SUBTILE_PX * SUBTILE_PX).fill(0);
    for (let y = 0; y < SUBTILE_PX; y++) {
      for (let x = 0; x < SUBTILE_PX; x++) {
        patch[y * SUBTILE_PX + x] = indices[(ty + y) * img.width + (tx + x)] ?? 0;
      }
    }
    patches.push(patch);
  }
  return patches;
}

function blocksFromBins(
  metatilesBuf: ArrayBuffer,
  attributesBuf: ArrayBuffer,
  mtCount: number,
  subtiles: number[][],
): Block[] {
  const meta = new DataView(metatilesBuf);
  const attrs = new DataView(attributesBuf);
  const blocks: Block[] = [];
  for (let i = 0; i < mtCount; i++) {
    const layers: Record<BlockLayer, number[]> = { bottom: blankLayer(), top: blankLayer() };
    const slotCounts = new Map<number, number>(); // ref-word palette slot → occurrences
    LAYERS.forEach((layer, li) => {
      for (let q = 0; q < 4; q++) {
        const ref = unpackLayerTile(meta.getUint16(i * 16 + li * 8 + q * 2, true));
        const patch = subtiles[ref.tile];
        if (!patch) {
          throw new PorymapZipError(
            `metatiles.bin references tile ${ref.tile} but tiles.png only contains ${subtiles.length} subtiles.`,
          );
        }
        slotCounts.set(ref.palette, (slotCounts.get(ref.palette) ?? 0) + 1);
        placeQuad(layers[layer], patch, q, ref.xflip, ref.yflip);
      }
    });
    // Majority palette of the 8 ref words (uniform in practice) = the metatile's
    // GBA palette slot; slot 0 blocks stay palette-less (primary palette).
    let majSlot = 0;
    let majCount = -1;
    for (const [slot, count] of slotCounts) {
      if (count > majCount || (count === majCount && slot < majSlot)) {
        majSlot = slot;
        majCount = count;
      }
    }
    const a = unpackAttributes(attrs.getUint16(i * 2, true));
    const block: Block = {
      id: i,
      label: `METATILE_${i}`,
      behavior: a.behavior,
      layerType: a.layerType,
      encounter: a.encounter,
      terrain: a.terrain,
      // priority/background are studio-only flags (studio_meta.json sidecar); not in attribute bits
      priority: false,
      background: false,
      bottom: layers.bottom,
      top: layers.top,
    };
    if (majSlot > 0) block.palette = majSlot;
    blocks.push(block);
  }
  return blocks;
}

/* ------------------------------------------------------------------ */
/* Main entry point                                                    */
/* ------------------------------------------------------------------ */

/**
 * Parse a Porymap ZIP (as produced by buildPorymapZip) into a full project.
 * Throws PorymapZipError (or Error) with a UI-friendly message on invalid input.
 */
export async function parsePorymapZip(fileName: string, data: ArrayBuffer): Promise<ImportedProject> {
  let zip: JSZip;
  try {
    zip = await JSZip.loadAsync(data);
  } catch {
    throw new PorymapZipError('This file is not a readable ZIP archive.');
  }

  // ---- Preferred: studio_meta.json (v2 exact restore, or v1 conversion) ----
  // Checked FIRST: segmented exports (>512 metatiles, `segments/` layout) ship
  // only README + studio_meta.json at the root — the flat-file requirement
  // below does not apply to them.
  const fallbackName = deriveNameFromZip(fileName);
  const metaFile = zip.file('studio_meta.json');
  if (metaFile) {
    try {
      const root = asObject(readJson(await metaFile.async('string'), 'studio_meta.json'));
      if (root) {
        const sheetRaw = asObject(root['sheet']);
        const isV2 = root['version'] === 2 || (sheetRaw !== null && Array.isArray(sheetRaw?.['blocks']));
        if (isV2 && sheetRaw) {
          const name = readString(root['name']) || fallbackName;
          const sheet = validateSheetV2(sheetRaw, name);
          return { name, sheet, source: 'studio_meta' };
        }
        const isV1 = sheetRaw !== null && Array.isArray(sheetRaw?.['tiles']) && Array.isArray(root['metatiles']);
        if (isV1 && sheetRaw) {
          return convertV1StudioMeta(root, fallbackName); // source: 'porymap' (converted)
        }
      }
    } catch (err) {
      // present but unusable → fall through to the Porymap file reconstruction
      // below; log so silent data-degradation round-trips are diagnosable.
      console.warn(
        '[studio-meta] restore failed, falling back to raw Porymap files:',
        err instanceof Error ? err.message : err,
      );
    }
  }

  // ---- Fallback: reconstruct from the Porymap files ----

  // Required files (presence check — content is validated below). Only the
  // flat/legacy layout needs these; segmented exports always take the
  // studio_meta.json path above.
  const required = ['tiles.png', 'palettes.json', 'metatiles.bin', 'metatile_attributes.bin'] as const;
  const missing = required.filter((path) => !zip.file(path));
  if (missing.length) {
    throw new PorymapZipError(`Missing required file(s) in ZIP: ${missing.join(', ')}.`);
  }

  // palettes.json → all 16 GBA palette slots (slot 0 authoritative; later slots fall back to slot 0)
  const slots = parsePalettesJsonSlots(readJson(await zip.file('palettes.json')!.async('string'), 'palettes.json'));
  const palette = slots[0]!;

  // metatiles.bin: 16 bytes per metatile — must be a non-empty multiple of 16
  const metatilesBuf = await zip.file('metatiles.bin')!.async('arraybuffer');
  if (metatilesBuf.byteLength === 0) {
    throw new PorymapZipError('metatiles.bin is empty — a tileset needs at least one metatile.');
  }
  if (metatilesBuf.byteLength % 16 !== 0) {
    throw new PorymapZipError(
      `metatiles.bin is corrupt: ${metatilesBuf.byteLength} bytes is not a multiple of 16.`,
    );
  }
  const mtCount = metatilesBuf.byteLength / 16;

  // metatile_attributes.bin: exactly 2 bytes per metatile
  const attributesBuf = await zip.file('metatile_attributes.bin')!.async('arraybuffer');
  if (attributesBuf.byteLength !== mtCount * 2) {
    throw new PorymapZipError(
      `metatile_attributes.bin has ${attributesBuf.byteLength / 2} entries but metatiles.bin has ${mtCount} — counts must match.`,
    );
  }

  // tiles.png → subtile patches
  let img: ImageData;
  try {
    img = await fileToImageData(await zip.file('tiles.png')!.async('blob'));
  } catch (err) {
    if (err instanceof PorymapZipError) throw err;
    throw new PorymapZipError('tiles.png could not be decoded as an image — the ZIP looks corrupt.');
  }
  const subtiles = subtilesFromTilesPng(img, palette);

  const blocks = blocksFromBins(metatilesBuf, attributesBuf, mtCount, subtiles);

  // Multi-palette round-trip: build colour groups from the distinct non-zero
  // palette slots the metatiles reference. Slot 0 blocks stay palette-less.
  const usedSlots = [...new Set(blocks.map((b) => b.palette ?? 0))].filter((s) => s > 0).sort((a, b) => a - b);
  const groups: ColorGroup[] | undefined =
    usedSlots.length > 0
      ? usedSlots.map((s) => ({
          id: s,
          name: `Palette ${s + 1}`,
          palette: slots[s] ?? palette,
          blockIds: blocks.filter((b) => (b.palette ?? 0) === s).map((b) => b.id),
        }))
      : undefined;

  const sheet: Tilesheet = {
    name: fallbackName,
    columns: BLOCK_COLUMNS,
    rows: Math.max(1, Math.ceil(blocks.length / BLOCK_COLUMNS)),
    palette,
    blocks: padBlocksToGrid(blocks),
    ...(groups ? { groups } : {}),
  };

  // Optional labels (by block id at export time). Corrupt/absent labels are non-fatal.
  const labelsFile = zip.file('metatile_labels.json');
  if (labelsFile) {
    try {
      applyLabels(sheet.blocks, readJson(await labelsFile.async('string'), 'metatile_labels.json'), fallbackName);
    } catch {
      // ignore unreadable labels — the rest of the project is still valid
    }
  }

  // palettes/*.pal (optional JASC copies for legacy tooling) carry no extra
  // information beyond palettes.json, so they are intentionally not parsed.

  return { name: fallbackName, sheet, source: 'porymap' };
}
