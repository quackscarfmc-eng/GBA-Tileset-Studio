// Central studio state (zustand). Exposed on window.__studio for QA/testing.
//
// 16×16 block model (engine contract): a Tilesheet is a grid of Blocks
// (8 columns standard); each Block holds two 256-entry index layers
// (bottom/top) plus Porymap metatile attributes. All mutations clone → set;
// undoable mutations push a { sheet } snapshot BEFORE the change.
//
// Perf contract: every mutation is copy-on-write, so history snapshots are
// SHALLOW (no structuredClone) and persistence goes through a debounced
// storage adapter — a large sheet never pays a deep clone + multi-MB
// localStorage JSON.stringify on every action.
import { create } from 'zustand';
import { persist } from 'zustand/middleware';
import type { PersistStorage } from 'zustand/middleware';
import type {
  Block,
  BlockLayer,
  ColorGroup,
  GbaColor,
  Selection,
  Tilesheet,
  Tool,
} from '@/lib/gba/types';
import { BLOCK_COLUMNS, BLOCK_PX, OPAQUE_COLORS_PER_PALETTE, SUBTILE_PX } from '@/lib/gba/types';
import { quantizeToGba } from '@/lib/gba/quantize';
import { mapPixelsToIndices, parsePorymapZip, placeQuad } from '@/lib/gba/import-zip';
import { buildDemoSheet, newBlankBlock } from '@/lib/gba/demo';
import { resizeCells, type ResizeMethod } from '@/lib/gba/rescale';
import { makeImageData, padToMultiple } from '@/lib/gba/image';
import { flipIndices } from '@/lib/gba/render';
import { gbaToRgb8, TRANSPARENT_COLOR } from '@/lib/gba/color';
import { gbaDeltaE } from '@/lib/gba/ciede';
import { effectivePalette, isMagenta, opaqueCount } from '@/lib/gba/palette';
import { isInt, isRecord, readBool, readIntIn } from '@/lib/gba/guards';
import { buildSubtileTable } from '@/lib/gba/export';
import { remapLayerToPalette } from '@/lib/gba/grouping';
import { removeEmptyBlocks } from '@/lib/gba/cleanup';
import { planPrefabStamp, type Prefab } from '@/lib/gba/prefabs';
import { parseProject, serializeProject } from '@/lib/gba/project';
import { quantizeAsync } from '@/lib/gba/worker-client';
import { quantizeImageGrouped } from '@/lib/gba/grouping-run';

interface Snapshot {
  sheet: Tilesheet;
}

export const ZOOM_STEPS = [1, 2, 3, 4, 6, 8];

export interface ImportImageOptions {
  reserveTransparent?: boolean;
  /** Source tile-grid size of the image (e.g. 32). null = import at native 16px cells. */
  sourceTileSize?: number | null;
  method?: ResizeMethod;
  /** Smart indexing: cluster cells into ≤16 colour groups, one optimised
   *  palette each (ΔE00 merge threshold). null/undefined = single palette. */
  groupThreshold?: number | null;
  /** Drop metatiles that are entirely transparent (auto-cleanup). Default false. */
  removeEmpty?: boolean;
}

export interface ImportImageResult {
  /** 16×16 blocks created. */
  blocks: number;
  /** Source tile cells that went in (at sourceTileSize, or 8×8 subtiles when native). */
  sourceTiles: number;
  paletteSize: number;
  /** Ids of auto-removed empty metatiles (ascending; empty when disabled). */
  removedEmpty: number[];
  /** Number of colour groups produced (1 = single palette). */
  groups: number;
  /** Smart-indexing mode: true when every opaque pixel kept its EXACT colour
   *  (the exact engine's norm). false ⇒ `lossPixels` pixels were nearest-
   *  mapped (only possible for pathological >255-colour cells). */
  lossless?: boolean;
  /** Opaque pixels that needed the nearest-colour fallback (0 = lossless). */
  lossPixels?: number;
  /** Groups whose palette holds MORE than 15 opaque colours (hi-colour —
   *  kept verbatim in-studio, cannot map 1:1 to a GBA palette slot). */
  hiColorGroups?: number;
}

/** Result of importPorymapZip — ok:false carries a UI-friendly error message. */
export interface ImportZipResult {
  ok: boolean;
  tiles: number; // unique 8×8 subtiles in the imported sheet
  metatiles: number; // 16×16 blocks
  removedEmpty?: number[];
  groups?: number;
  error?: string;
}

export interface RescaleResult {
  ok: boolean;
  error?: string;
}

interface StudioState {
  name: string;
  sheet: Tilesheet | null;
  /** Source file of the last import (PNG/ZIP name) — shown in the project panel. */
  sourceFile: string | null;
  /** Session revision counter — bumped by every undoable mutation.
   *  Dirty vs. the last explicit project save = `rev !== lastSavedRev`. */
  rev: number;
  lastSavedRev: number;
  // ---- UI state ----
  tool: Tool;
  activeColor: number; // index into the ACTIVE block's effective palette (0..255 — hi-colour groups hold >15 opaque colours)
  activeLayer: BlockLayer;
  zoom: number; // px per block-pixel on the sheet canvas (2× → 32px blocks)
  selectedBlock: number; // block ARRAY INDEX (sheet position)
  selection: Selection | null; // inclusive block-index range
  activeBlockId: number | null; // block ID (survives splices)
  clipboard: { cols: number; blocks: { bottom: number[]; top: number[] }[] } | null;
  showGrid: boolean;
  // ---- history ----
  past: Snapshot[];
  future: Snapshot[];
  // ---- actions: project ----
  loadDemo: () => void;
  resetProject: () => void;
  setName: (name: string) => void;
  importImageData: (
    fileName: string,
    img: ImageData,
    opts: ImportImageOptions,
  ) => Promise<ImportImageResult>;
  importPorymapZip: (
    fileName: string,
    data: ArrayBuffer,
    opts?: { removeEmpty?: boolean },
  ) => Promise<ImportZipResult>;
  rescaleSheet: (sourceTileSize: number, method?: ResizeMethod) => RescaleResult;
  // ---- palette ----
  setPaletteColor: (index: number, color: GbaColor) => void;
  setActiveColor: (index: number) => void;
  // ---- tools / view ----
  setTool: (tool: Tool) => void;
  setActiveLayer: (layer: BlockLayer) => void;
  setZoom: (zoom: number) => void;
  zoomIn: () => void;
  zoomOut: () => void;
  setShowGrid: (show: boolean) => void;
  // ---- selection ----
  selectBlock: (i: number) => void;
  setSelectionRange: (start: number, end: number) => void;
  getSelectionIndices: () => number[];
  // ---- painting (16×16 block coords, on activeLayer) ----
  paintBlockPixel: (blockIndex: number, px: number, py: number) => void;
  fillBlock: (blockIndex: number, colorIndex?: number) => void;
  clearBlock: (blockIndex: number, layer?: BlockLayer) => void;
  // ---- block clipboard ops ----
  copySelection: () => number;
  cutSelection: () => number;
  pasteAt: (blockIndex: number, flip?: { h: boolean; v: boolean }) => number;
  deleteSelection: () => void;
  /** Remove the selected metatiles (or the active block) from the sheet entirely. Returns how many were removed. */
  deleteSelectedBlocks: () => number;
  flipSelection: (h: boolean, v: boolean) => void;
  // ---- colour groups (smart indexing) ----
  /** Apply a full grouping plan (from the grouping dialog): assigns palette
   *  slots, remaps block indices into their group palettes. Undoable. */
  applyGroups: (groups: ColorGroup[]) => number;
  /** Manual override: move one block into another colour group. Undoable. */
  setBlockGroup: (blockId: number, groupId: number) => boolean;
  /** Collapse back to the single primary palette. Undoable. */
  clearGroups: () => void;
  /** Cosmetic group rename (not undoable). */
  renameGroup: (groupId: number, name: string) => void;
  // ---- prefabs ----
  /** Append a prefab's metatiles to the sheet (labels generated). Undoable.
   *  Returns how many blocks were added. */
  stampPrefab: (prefab: Prefab) => number;
  // ---- project files ----
  /** Serialize the full state to a .tilesetproj payload and mark saved. */
  saveProject: (prefabs: readonly Prefab[]) => string;
  /** Parse + load a .tilesetproj payload. Never throws. Returns parsed
   *  prefabs for the caller to merge into the library. */
  openProject: (
    json: unknown,
  ) => { ok: boolean; error?: string; prefabs: Prefab[]; name?: string };
  // ---- blocks ----
  addBlankBlocks: (count: number) => void;
  addBlock: () => number;
  duplicateBlock: (id: number) => number;
  updateBlock: (
    id: number,
    patch: Partial<
      Pick<Block, 'label' | 'behavior' | 'layerType' | 'encounter' | 'terrain' | 'priority' | 'background'>
    >,
  ) => void;
  setBlockLabel: (id: number, label: string) => void;
  // ---- history ----
  undo: () => void;
  redo: () => void;
}

/** Keys persisted to localStorage (v2). */
type StudioPersisted = Pick<
  StudioState,
  'name' | 'sheet' | 'activeColor' | 'selectedBlock' | 'sourceFile'
>;

const clone = <T,>(v: T): T => structuredClone(v);

function blankLayer(): number[] {
  return new Array<number>(BLOCK_PX * BLOCK_PX).fill(0);
}

/** Sheet height in blocks for a populated grid — mirrors the layout rule of
 *  blocksFromIndexed/import so every splice site agrees on `rows`. */
const rowsFor = (count: number, columns: number): number => Math.max(1, Math.ceil(count / columns));

/** Next free metatile id (ids never renumber, so it is max+1 or 0). */
const nextBlockId = (blocks: readonly Block[]): number =>
  blocks.length ? Math.max(...blocks.map((b) => b.id)) + 1 : 0;

function deriveSheetName(fileName: string): string {
  const base = fileName.replace(/\.[^.]+$/, '').toLowerCase().replace(/[^a-z0-9_]+/g, '_');
  return base || 'imported';
}

/** The sheet's primary palette is ALWAYS 16 entries; grouped imports produce
 *  variable-length group palettes, so pad the tail with the transparent slot. */
function padPalette16(p?: GbaColor[]): GbaColor[] {
  const base = p ?? [];
  return Array.from({ length: 16 }, (_v, i) => (base[i] ? { ...base[i]! } : { ...TRANSPARENT_COLOR }));
}

/**
 * Group palettes stay EXACT: shorter palettes are padded up to the 16-entry
 * hardware shape with transparent fillers, hi-colour palettes (> 16 entries)
 * are preserved verbatim — padding never truncates a colour.
 */
function normalizeGroupPalette(p: GbaColor[]): GbaColor[] {
  const out = p.map((c) => ({ ...c }));
  while (out.length < 16) out.push({ ...TRANSPARENT_COLOR });
  return out;
}

/* ------------------------------------------------------------------ */
/* Debounced persist storage                                            */
/* ------------------------------------------------------------------ */

const PERSIST_DEBOUNCE_MS = 600;

/**
 * localStorage adapter that coalesces persist writes: zustand calls setItem on
 * EVERY state change, and JSON.stringify of a multi-thousand-block sheet is
 * expensive enough to make painting stutter. The LAST pending value wins and
 * is written once per burst (600ms trailing). Pending state is flushed on
 * pagehide/visibility-hidden so closing the tab never loses edits.
 */
function createDebouncedLocalStorage(): PersistStorage<StudioPersisted> {
  if (typeof window === 'undefined' || typeof localStorage === 'undefined') {
    // SSR / test fallback: in-memory no-op storage
    const mem = new Map<string, string>();
    return {
      getItem: (name) => {
        const raw = mem.get(name);
        return raw ? (JSON.parse(raw) as { state: StudioPersisted; version?: number }) : null;
      },
      setItem: (name, value) => {
        mem.set(name, JSON.stringify(value));
      },
      removeItem: (name) => {
        mem.delete(name);
      },
    };
  }

  let timer: ReturnType<typeof setTimeout> | null = null;
  let pending: { name: string; value: { state: StudioPersisted; version?: number } } | null = null;

  const flush = (): void => {
    if (timer !== null) {
      clearTimeout(timer);
      timer = null;
    }
    if (!pending) return;
    const { name, value } = pending;
    pending = null;
    try {
      localStorage.setItem(name, JSON.stringify(value));
    } catch {
      /* quota exceeded / private mode — drop silently like before */
    }
  };

  window.addEventListener('pagehide', flush);
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') flush();
  });

  return {
    getItem: (name) => {
      try {
        const raw = localStorage.getItem(name);
        return raw ? (JSON.parse(raw) as { state: StudioPersisted; version?: number }) : null;
      } catch {
        return null;
      }
    },
    setItem: (name, value) => {
      pending = { name, value };
      if (timer !== null) clearTimeout(timer);
      timer = setTimeout(flush, PERSIST_DEBOUNCE_MS);
    },
    removeItem: (name) => {
      flush();
      try {
        localStorage.removeItem(name);
      } catch {
        /* ignore */
      }
    },
  };
}

/** Composite (top non-zero over bottom) of a block's two layers → flat indices. */
function compositePixels(block: Block): number[] {
  const out = new Array<number>(BLOCK_PX * BLOCK_PX);
  for (let i = 0; i < BLOCK_PX * BLOCK_PX; i++) {
    const t = block.top[i] ?? 0;
    out[i] = t !== 0 ? t : block.bottom[i] ?? 0;
  }
  return out;
}

/**
 * Flatten the sheet into RGBA ImageData using its palette (index 0 → literal
 * palette color, i.e. magenta). Used by rescaleSheet to round-trip pixels and
 * by the rescale dialog for its "after" preview.
 */
export function sheetToImageData(sheet: Tilesheet): ImageData {
  const w = sheet.columns * BLOCK_PX;
  const h = sheet.rows * BLOCK_PX;
  const img = makeImageData(w, h);
  const rgb = sheet.palette.map((c) => gbaToRgb8(c));
  const data = img.data;
  for (let b = 0; b < sheet.blocks.length; b++) {
    const bx = (b % sheet.columns) * BLOCK_PX;
    const by = Math.floor(b / sheet.columns) * BLOCK_PX;
    const block = sheet.blocks[b];
    const pixels = block ? compositePixels(block) : blankLayer();
    for (let y = 0; y < BLOCK_PX; y++) {
      for (let x = 0; x < BLOCK_PX; x++) {
        const c = rgb[pixels[y * BLOCK_PX + x] ?? 0] ?? [255, 0, 255];
        const di = ((by + y) * w + bx + x) * 4;
        data[di] = c[0];
        data[di + 1] = c[1];
        data[di + 2] = c[2];
        data[di + 3] = 255;
      }
    }
  }
  return img;
}

/** Slice an indexed pixel map into 16×16 bottom layers (+ empty top layers).
 *  Image blocks (imgCols per image row) are packed row-major into sheet rows of
 *  `columns` blocks — narrower images get a narrower sheet (no fabricated blank
 *  columns), wider ones wrap at 8 like v1.
 *  `cellPalettes` (optional) maps IMAGE-cell → GBA palette slot for grouped
 *  imports; each produced block carries its cell's slot in `palette`. */
function blocksFromIndexed(
  indexed: ArrayLike<number>,
  width: number,
  height: number,
  imgCols: number,
  columns: number,
  cellPalettes?: Int32Array | null,
): Block[] {
  const imgRows = Math.max(1, Math.ceil(height / BLOCK_PX));
  const totalImgBlocks = imgCols * imgRows;
  const sheetRows = Math.ceil(totalImgBlocks / columns);
  const blocks: Block[] = [];
  for (let s = 0; s < sheetRows * columns; s++) {
    const icol = s % imgCols;
    const irow = Math.floor(s / imgCols);
    const bx = icol * BLOCK_PX;
    const by = irow * BLOCK_PX;
    const bottom = blankLayer();
    for (let y = 0; y < BLOCK_PX; y++) {
      const sy = by + y;
      if (sy >= height) break;
      for (let x = 0; x < BLOCK_PX; x++) {
        const sx = bx + x;
        if (sx >= width) break;
        bottom[y * BLOCK_PX + x] = indexed[sy * width + sx] ?? 0;
      }
    }
    blocks.push({
      id: s,
      label: '',
      behavior: 'MB_NORMAL',
      layerType: 0,
      encounter: false,
      terrain: 0,
      priority: false,
      background: false,
      bottom,
      top: blankLayer(),
      ...(cellPalettes ? { palette: cellPalettes[irow * imgCols + icol] ?? 0 } : {}),
    });
  }
  return blocks;
}

/* ------------------------------------------------------------------ */
/* v1 (8×8 tiles + metatiles) → v2 (16×16 blocks) persist migration    */
/* ------------------------------------------------------------------ */

/** Assemble one 256-entry block layer from v1 quadrant refs (flips applied).
 *  Tolerant policy: malformed quadrants/refs contribute transparent pixels
 *  (the ZIP-import path is the strict counterpart of the same format). */
function v1LayerToPixels(raw: unknown, oldTiles: number[][]): number[] {
  const layer = blankLayer();
  if (!Array.isArray(raw)) return layer;
  raw.forEach((quad, q) => {
    if (q > 3) return;
    const o = isRecord(quad) ? quad : {};
    if (o['empty'] === true) return;
    const tile = o['tile'];
    if (!isInt(tile) || tile < 0) return;
    const src = oldTiles[tile];
    if (!src || src.length !== SUBTILE_PX * SUBTILE_PX) return;
    placeQuad(layer, src, q, o['xflip'] === true, o['yflip'] === true);
  });
  return layer;
}

/**
 * Best-effort conversion of a v1 persisted project (8×8 sheet.tiles +
 * metatiles with quadrant refs) into v2 { name, sheet, activeColor,
 * selectedBlock }. Returns null when the payload doesn't look like v1 data —
 * callers fall back to the demo project.
 */
function convertV1Persisted(p: Record<string, unknown>): StudioPersisted | null {
  try {
    const sheetRaw = p['sheet'];
    const metatilesRaw = p['metatiles'];
    if (!isRecord(sheetRaw) || !Array.isArray(metatilesRaw) || metatilesRaw.length === 0) return null;
    const paletteRaw = sheetRaw['palette'];
    const tilesRaw = sheetRaw['tiles'];
    if (!Array.isArray(paletteRaw) || paletteRaw.length !== 16 || !Array.isArray(tilesRaw) || tilesRaw.length === 0) {
      return null;
    }
    const palette: GbaColor[] = paletteRaw.map((c) => {
      const o = isRecord(c) ? c : {};
      return {
        r: readIntIn(o['r'], 0, 31, 0),
        g: readIntIn(o['g'], 0, 31, 0),
        b: readIntIn(o['b'], 0, 31, 0),
      };
    });
    const oldTiles: number[][] = tilesRaw.map((t) => {
      const o = isRecord(t) ? t : {};
      const pixels = o['pixels'];
      if (!Array.isArray(pixels) || pixels.length !== SUBTILE_PX * SUBTILE_PX) return [];
      return pixels.map((px) => (isInt(px) && px >= 0 && px <= 15 ? px : 0));
    });

    const blocks: Block[] = metatilesRaw.map((m, i) => {
      const o = isRecord(m) ? m : {};
      const layerType = o['layerType'];
      return {
        id: readIntIn(o['id'], 0, Infinity, i),
        label: typeof o['label'] === 'string' ? o['label'] : '',
        behavior: typeof o['behavior'] === 'string' && o['behavior'] ? o['behavior'] : 'MB_NORMAL',
        layerType: layerType === 1 || layerType === 2 ? layerType : 0,
        encounter: readBool(o['encounter']),
        terrain: readIntIn(o['terrain'], 0, 7, 0),
        priority: readBool(o['priority']),
        background: readBool(o['background']),
        bottom: v1LayerToPixels(o['bottom'], oldTiles),
        top: v1LayerToPixels(o['top'], oldTiles),
      };
    });

    const rows = rowsFor(blocks.length, BLOCK_COLUMNS);
    while (blocks.length < rows * BLOCK_COLUMNS) blocks.push(newBlankBlock(blocks.length));
    const name = typeof p['name'] === 'string' && p['name'] ? p['name'] : 'imported_v1';
    const sheet: Tilesheet = {
      name,
      columns: BLOCK_COLUMNS,
      rows,
      palette,
      blocks,
    };
    return {
      name,
      sheet,
      activeColor: readIntIn(p['activeColor'], 0, 255, 1),
      selectedBlock: 0,
      sourceFile: null,
    };
  } catch {
    return null;
  }
}

/* ------------------------------------------------------------------ */
/* Store                                                               */
/* ------------------------------------------------------------------ */

export const useStudio = create<StudioState>()(
  persist(
    (set, get) => {
      // History keeps SHALLOW sheet references — every mutation is
      // copy-on-write (new blocks array + new layer arrays), so snapshots are
      // immutable for free. No structuredClone per action.
      const pushHistory = () => {
        const { sheet, past, rev } = get();
        if (!sheet) return;
        set({
          past: [...past.slice(-49), { sheet }],
          future: [],
          rev: rev + 1,
        });
      };

      const setBlockLayer = (
        sheet: Tilesheet,
        blockIndex: number,
        layer: BlockLayer,
        pixels: number[],
      ) => {
        const blocks = [...sheet.blocks];
        blocks[blockIndex] = { ...blocks[blockIndex]!, [layer]: pixels };
        set({ sheet: { ...sheet, blocks } });
      };

      /** Map a colour index from the SELECTED block's effective palette into
       *  `targetPalette` (nearest ΔE00). activeColor indexes the selected
       *  block's palette — when the painted block's palette is shorter (a
       *  hi-colour pick onto a plain block, say) writing the raw index would
       *  corrupt it (out-of-range renders as magenta). Shared by
       *  paintBlockPixel and fillBlock so both remap identically. */
      const remapIntoBlockPalette = (
        sheet: Tilesheet,
        colorIndex: number,
        targetPalette: GbaColor[],
      ): number => {
        if (colorIndex < targetPalette.length) return colorIndex;
        const selBlock = sheet.blocks[get().selectedBlock];
        const srcColor = effectivePalette(sheet, selBlock)[colorIndex];
        let best = 1;
        let bestD = Infinity;
        for (let j = 1; j < targetPalette.length; j++) {
          const t = targetPalette[j];
          if (!t || !srcColor) continue;
          const d = gbaDeltaE(srcColor, t);
          if (d < bestD) {
            bestD = d;
            best = j;
          }
        }
        return targetPalette.length > 1 ? best : 0;
      };

      return {
        name: 'demo_outdoor',
        sheet: null,
        sourceFile: null,
        rev: 0,
        lastSavedRev: 0,
        tool: 'pencil',
        activeColor: 1,
        activeLayer: 'bottom',
        zoom: 2,
        selectedBlock: 0,
        selection: null,
        activeBlockId: null,
        clipboard: null,
        showGrid: true,
        past: [],
        future: [],

        // ---------- project ----------
        loadDemo: () => {
          const sheet = buildDemoSheet();
          set({
            sheet,
            name: sheet.name,
            sourceFile: null,
            selectedBlock: 1,
            selection: null,
            activeBlockId: sheet.blocks[1]?.id ?? null,
            clipboard: null,
            past: [],
            future: [],
            rev: 0,
            lastSavedRev: 0,
          });
        },

        resetProject: () => {
          set({
            sheet: null,
            sourceFile: null,
            selectedBlock: 0,
            selection: null,
            activeBlockId: null,
            clipboard: null,
            past: [],
            future: [],
            rev: 0,
            lastSavedRev: 0,
          });
        },

        setName: (name) => {
          const sheet = get().sheet;
          set({ name, rev: get().rev + 1, ...(sheet ? { sheet: { ...sheet, name } } : {}) });
        },

        /**
         * Import a PNG: optional source-cell resize (resizeCells) → pad to
         * 16px → quantize (worker-accelerated) → slice into 16×16 blocks.
         *
         * Two indexing modes:
         * - single palette: one 16-color quantization of the whole image;
         * - smart grouping (groupThreshold set): per-cell colour stats are
         *   clustered into ≤16 palette-feasible groups (CIEDE2000) and each
         *   group gets its own median-cut palette before mapping — no
         *   perceptible colour loss even when the image far exceeds 16 colours.
         *
         * Empty-metatile cleanup (removeEmpty) drops fully transparent
         * blocks and re-indexes the survivors.
         */
        importImageData: async (fileName, img, opts) => {
          const reserveTransparent = opts.reserveTransparent ?? true;
          const sourceTileSize = opts.sourceTileSize ?? null;
          const method: ResizeMethod = opts.method ?? 'auto';
          const groupThreshold = opts.groupThreshold ?? null;
          const removeEmpty = opts.removeEmpty ?? false;

          let work = img;
          if (sourceTileSize !== null && sourceTileSize !== BLOCK_PX) {
            work = resizeCells(work, sourceTileSize, BLOCK_PX, method);
          }
          work = padToMultiple(work, BLOCK_PX);

          const imgCols = Math.max(1, Math.ceil(work.width / BLOCK_PX));
          const columns = Math.min(imgCols, BLOCK_COLUMNS);
          let blocks: Block[];
          let palette: GbaColor[];
          let groups: ColorGroup[] | undefined;
          let paletteSize: number;
          let lossless: boolean | undefined;
          let lossPixels: number | undefined;
          let hiColorGroups: number | undefined;

          if (groupThreshold !== null) {
            // ---- smart grouped indexing (EXACT engine — pixels never rewritten) ----
            const grouped = await quantizeImageGrouped(work, BLOCK_PX, groupThreshold);
            // GBA slot 0 = the sheet's PRIMARY palette (always 16 entries). A
            // hi-colour group must never sit on slot 0 (its indices > 15 would
            // overflow the primary) — rebase every group id +1 in that case so
            // slot 0 stays an unused transparent filler.
            const engineShift = opaqueCount(grouped.groups[0]?.palette ?? []) > OPAQUE_COLORS_PER_PALETTE ? 1 : 0;
            const cellPalettes = new Int32Array(
              Math.max(1, Math.ceil(grouped.width / BLOCK_PX)) * Math.max(1, Math.ceil(grouped.height / BLOCK_PX)),
            );
            for (const g of grouped.groups) {
              const slot = g.id + engineShift;
              for (const cell of g.blockIds) if (cell >= 0 && cell < cellPalettes.length) cellPalettes[cell] = slot;
            }
            blocks = blocksFromIndexed(grouped.indexed, grouped.width, grouped.height, imgCols, columns, cellPalettes);
            groups = grouped.groups.map((g) => ({
              ...g,
              id: g.id + engineShift,
              palette: normalizeGroupPalette(g.palette),
              // membership derived from the blocks themselves (robust for any
              // image-cell → sheet-block wrapping, incl. padding rows)
              blockIds: blocks.filter((b) => (b.palette ?? 0) === g.id + engineShift).map((b) => b.id),
            }));
            if (engineShift === 1) {
              groups.unshift({ id: 0, name: 'Primary', palette: padPalette16(), blockIds: [] });
            }
            palette = padPalette16(groups[0]?.palette);
            hiColorGroups = groups.filter((g) => opaqueCount(g.palette) > OPAQUE_COLORS_PER_PALETTE).length;
            lossless = grouped.lossless;
            lossPixels = grouped.lossPixels;
            paletteSize = palette.filter((c) => !isMagenta(c)).length;
          } else {
            // ---- single-palette path (worker quantize, sync fallback) ----
            const q =
              (await quantizeAsync(work, reserveTransparent)) ??
              quantizeToGba(work, { reserveTransparent });
            blocks = blocksFromIndexed(q.indexed, q.width, q.height, imgCols, columns);
            palette = q.palette;
            paletteSize = q.palette.filter((c, i) => i > 0 || !reserveTransparent).length;
          }

          // optional empty-metatile cleanup (log ids → toast + project panel)
          let removedEmpty: number[] = [];
          if (removeEmpty) {
            const cleanup = removeEmptyBlocks(blocks);
            removedEmpty = cleanup.removedIds;
            blocks = cleanup.blocks;
          }

          const sheet: Tilesheet = {
            name: deriveSheetName(fileName),
            columns,
            rows: rowsFor(blocks.length, columns),
            palette,
            ...(groups && groups.length > 1 ? { groups } : {}),
            blocks,
          };
          pushHistory();
          set({
            sheet,
            name: sheet.name,
            sourceFile: fileName,
            selectedBlock: 0,
            selection: null,
            activeBlockId: blocks[0]?.id ?? null,
            clipboard: null,
          });

          const sourceTiles =
            sourceTileSize !== null && sourceTileSize > 0
              ? Math.max(1, Math.floor(img.width / sourceTileSize)) *
                Math.max(1, Math.floor(img.height / sourceTileSize))
              : Math.max(1, Math.floor(work.width / SUBTILE_PX) * Math.floor(work.height / SUBTILE_PX));
          return {
            blocks: blocks.length,
            sourceTiles,
            paletteSize,
            removedEmpty,
            groups: groups?.length ?? 1,
            lossless,
            lossPixels,
            hiColorGroups,
          };
        },

        /**
         * Import a Porymap ZIP (round-trip of buildPorymapZip). Never throws:
         * on failure returns { ok:false, error } WITHOUT mutating any state;
         * on success replaces sheet+name and clears selection, clipboard and
         * undo history (like a fresh import).
         */
        importPorymapZip: async (fileName, data, opts) => {
          try {
            const project = await parsePorymapZip(fileName, data);
            let sheet = project.sheet;
            let removedEmpty: number[] = [];
            if (opts?.removeEmpty) {
              const cleanup = removeEmptyBlocks(sheet.blocks);
              removedEmpty = cleanup.removedIds;
              sheet = { ...sheet, blocks: cleanup.blocks, rows: rowsFor(cleanup.blocks.length, sheet.columns) };
            }
            set({
              sheet,
              name: project.name,
              sourceFile: fileName,
              selectedBlock: 0,
              selection: null,
              clipboard: null,
              activeBlockId: sheet.blocks[0]?.id ?? null,
              past: [],
              future: [],
              rev: 0,
              lastSavedRev: 0,
            });
            return {
              ok: true,
              tiles: buildSubtileTable(sheet).patches.length,
              metatiles: sheet.blocks.length,
              removedEmpty,
              groups: sheet.groups?.length ?? 1,
            };
          } catch (err) {
            return {
              ok: false,
              tiles: 0,
              metatiles: 0,
              error: err instanceof Error ? err.message : String(err),
            };
          }
        },

        /**
         * THE standalone resize: rebuild ImageData from the current sheet's
         * composite pixels, resizeCells(sourceTileSize → 16), remap against
         * the SAME palette (exact 15-bit matches), rebuild blocks (attributes
         * reset). Undoable — history is pushed before the mutation.
         */
        rescaleSheet: (sourceTileSize, method = 'auto') => {
          const sheet = get().sheet;
          if (!sheet) return { ok: false, error: 'No tilesheet loaded.' };
          if (!Number.isInteger(sourceTileSize) || sourceTileSize < 1) {
            return { ok: false, error: `Invalid tile size: ${sourceTileSize}.` };
          }
          try {
            const img = sheetToImageData(sheet);
            const resized = sourceTileSize === BLOCK_PX ? img : resizeCells(img, sourceTileSize, BLOCK_PX, method);
            const indexed = mapPixelsToIndices(resized, sheet.palette);
            const imgCols = Math.max(1, Math.ceil(resized.width / BLOCK_PX));
            const columns = Math.min(imgCols, BLOCK_COLUMNS);
            const blocks = blocksFromIndexed(indexed, resized.width, resized.height, imgCols, columns);
            pushHistory();
            set({
              sheet: { ...sheet, columns, rows: rowsFor(blocks.length, columns), blocks },
              selectedBlock: 0,
              selection: null,
              activeBlockId: blocks[0]?.id ?? null,
            });
            return { ok: true };
          } catch (err) {
            return { ok: false, error: err instanceof Error ? err.message : String(err) };
          }
        },

        // ---------- palette ----------
        setPaletteColor: (index, color) => {
          const sheet = get().sheet;
          if (!sheet || index < 0) return;
          // Edit the ACTIVE BLOCK's effective palette — the group palette when
          // the selected block is grouped (that is what the swatch + sliders
          // display), else the sheet primary. Editing the primary while a
          // hi-colour group is on screen would silently change nothing visible.
          const block = sheet.blocks[get().selectedBlock];
          const gid = block?.palette ?? 0;
          if (gid > 0 && sheet.groups) {
            const g = sheet.groups.find((gr) => gr.id === gid);
            if (!g || index >= g.palette.length) return; // out of this group's range — never corrupt the primary
            pushHistory();
            const groups = sheet.groups.map((gr) =>
              gr.id === gid
                ? { ...gr, palette: gr.palette.map((c, i) => (i === index ? { ...color } : c)) }
                : gr,
            );
            set({ sheet: { ...sheet, groups } });
            return;
          }
          if (index > 15) return;
          pushHistory();
          const palette = sheet.palette.map((c, i) => (i === index ? { ...color } : c));
          set({ sheet: { ...sheet, palette } });
        },
        setActiveColor: (index) => {
          // hi-colour groups expose up to 255 opaque entries — accept them all
          if (index < 0 || index > 255) return;
          set({ activeColor: index });
        },

        // ---------- tools / view ----------
        setTool: (tool) => set({ tool }),
        setActiveLayer: (layer) => set({ activeLayer: layer }),
        setZoom: (zoom) => set({ zoom: Math.max(1, Math.min(8, zoom)) }),
        zoomIn: () => {
          const { zoom } = get();
          const i = ZOOM_STEPS.findIndex((z) => z >= zoom);
          set({ zoom: ZOOM_STEPS[Math.min(ZOOM_STEPS.length - 1, i + 1)] });
        },
        zoomOut: () => {
          const { zoom } = get();
          const i = ZOOM_STEPS.findIndex((z) => z >= zoom);
          set({ zoom: ZOOM_STEPS[Math.max(0, i - 1)] });
        },
        setShowGrid: (show) => set({ showGrid: show }),

        // ---------- selection ----------
        selectBlock: (i) => {
          const sheet = get().sheet;
          if (!sheet || sheet.blocks.length === 0) return;
          const idx = Math.max(0, Math.min(sheet.blocks.length - 1, i));
          set({
            selectedBlock: idx,
            selection: null,
            activeBlockId: sheet.blocks[idx]?.id ?? null,
          });
        },

        setSelectionRange: (start, end) => {
          const sheet = get().sheet;
          if (!sheet || sheet.blocks.length === 0) return;
          const clamp = (v: number) => Math.max(0, Math.min(sheet.blocks.length - 1, v));
          const e = clamp(end);
          set({
            selection: { start: clamp(start), end: e },
            activeBlockId: sheet.blocks[e]?.id ?? null,
          });
        },

        getSelectionIndices: () => {
          const { selection, selectedBlock, sheet } = get();
          if (!sheet) return [];
          if (!selection) return [selectedBlock];
          const a = Math.min(selection.start, selection.end);
          const b = Math.max(selection.start, selection.end);
          const cols = sheet.columns;
          const r1 = Math.floor(a / cols);
          const c1 = a % cols;
          const r2 = Math.floor(b / cols);
          const c2 = b % cols;
          const out: number[] = [];
          for (let r = Math.min(r1, r2); r <= Math.max(r1, r2); r++) {
            for (let c = Math.min(c1, c2); c <= Math.max(c1, c2); c++) out.push(r * cols + c);
          }
          return out;
        },

        // ---------- painting ----------
        paintBlockPixel: (blockIndex, px, py) => {
          const { sheet, tool, activeColor, activeLayer } = get();
          if (!sheet) return;
          const block = sheet.blocks[blockIndex];
          if (!block) return;
          if (px < 0 || px > BLOCK_PX - 1 || py < 0 || py > BLOCK_PX - 1) return;
          const i = py * BLOCK_PX + px;
          const layer = block[activeLayer];

          // activeColor indexes the SELECTED block's effective palette (what
          // the swatch shows) — remap it into THIS block's palette first.
          const targetPalette = effectivePalette(sheet, block);
          const writeColor = remapIntoBlockPalette(sheet, activeColor, targetPalette);

          if (tool === 'pencil') {
            if (layer[i] === writeColor) return;
            pushHistory();
            const pixels = [...layer];
            pixels[i] = writeColor;
            setBlockLayer(sheet, blockIndex, activeLayer, pixels);
          } else if (tool === 'eraser') {
            if (layer[i] === 0) return;
            pushHistory();
            const pixels = [...layer];
            pixels[i] = 0;
            setBlockLayer(sheet, blockIndex, activeLayer, pixels);
          } else if (tool === 'picker') {
            // composite pick: top non-zero wins
            const topPx = block.top[i] ?? 0;
            set({ activeColor: topPx !== 0 ? topPx : block.bottom[i] ?? 0 });
          } else if (tool === 'fill') {
            const target = layer[i];
            if (target === writeColor) return;
            pushHistory();
            const pixels = [...layer];
            const stack: number[] = [i];
            const seen = new Set<number>();
            while (stack.length) {
              const cur = stack.pop()!;
              if (seen.has(cur)) continue;
              seen.add(cur);
              if (pixels[cur] !== target) continue;
              pixels[cur] = writeColor;
              const x = cur % BLOCK_PX;
              const y = (cur / BLOCK_PX) | 0;
              if (x > 0) stack.push(cur - 1);
              if (x < BLOCK_PX - 1) stack.push(cur + 1);
              if (y > 0) stack.push(cur - BLOCK_PX);
              if (y < BLOCK_PX - 1) stack.push(cur + BLOCK_PX);
            }
            setBlockLayer(sheet, blockIndex, activeLayer, pixels);
          }
        },

        fillBlock: (blockIndex, colorIndex) => {
          const sheet = get().sheet;
          const block = sheet?.blocks[blockIndex];
          if (!sheet || !block) return;
          // Same out-of-range guard as paintBlockPixel: remap a hi-colour pick
          // into this block's palette instead of writing a corrupting index.
          const colorIndexRaw = colorIndex ?? get().activeColor;
          const color = remapIntoBlockPalette(sheet, colorIndexRaw, effectivePalette(sheet, block));
          pushHistory();
          setBlockLayer(sheet, blockIndex, get().activeLayer, blankLayer().fill(color));
        },

        clearBlock: (blockIndex, layer) => {
          const sheet = get().sheet;
          if (!sheet || !sheet.blocks[blockIndex]) return;
          const target = layer ?? get().activeLayer;
          pushHistory();
          setBlockLayer(sheet, blockIndex, target, blankLayer());
        },

        // ---------- clipboard ----------
        copySelection: () => {
          const { sheet } = get();
          if (!sheet || sheet.blocks.length === 0) return 0;
          const indices = get().getSelectionIndices();
          const cols = sheet.columns;
          const rowsOf = (i: number) => Math.floor(i / cols);
          const colsOf = (i: number) => i % cols;
          const r1 = Math.min(...indices.map(rowsOf));
          const r2 = Math.max(...indices.map(rowsOf));
          const c1 = Math.min(...indices.map(colsOf));
          const c2 = Math.max(...indices.map(colsOf));
          const clip: { bottom: number[]; top: number[] }[] = [];
          for (let r = r1; r <= r2; r++) {
            for (let c = c1; c <= c2; c++) {
              const b = sheet.blocks[r * cols + c];
              clip.push(
                b
                  ? { bottom: [...b.bottom], top: [...b.top] }
                  : { bottom: blankLayer(), top: blankLayer() },
              );
            }
          }
          set({ clipboard: { cols: c2 - c1 + 1, blocks: clip } });
          return clip.length;
        },

        cutSelection: () => {
          const n = get().copySelection();
          if (n > 0) get().deleteSelection();
          return n;
        },

        /** Paste clip pixels row-major starting at blockIndex; target blocks keep their attributes. */
        pasteAt: (blockIndex, flip) => {
          const { sheet, clipboard } = get();
          if (!sheet || !clipboard || clipboard.blocks.length === 0) return 0;
          pushHistory();
          const blocks = [...sheet.blocks];
          const rows = Math.ceil(clipboard.blocks.length / clipboard.cols);
          const startR = Math.floor(blockIndex / sheet.columns);
          const startC = blockIndex % sheet.columns;
          let pasted = 0;
          for (let r = 0; r < rows; r++) {
            for (let c = 0; c < clipboard.cols; c++) {
              const src = clipboard.blocks[r * clipboard.cols + c];
              if (!src) continue;
              const tr = startR + r;
              const tc = startC + c;
              if (tr < 0 || tc < 0 || tc >= sheet.columns) continue;
              const dstIdx = tr * sheet.columns + tc;
              const dst = blocks[dstIdx];
              if (!dst) continue;
              blocks[dstIdx] = {
                ...dst,
                bottom: flipIndices(src.bottom, BLOCK_PX * BLOCK_PX, flip?.h ?? false, flip?.v ?? false),
                top: flipIndices(src.top, BLOCK_PX * BLOCK_PX, flip?.h ?? false, flip?.v ?? false),
              };
              pasted++;
            }
          }
          set({ sheet: { ...sheet, blocks } });
          return pasted;
        },

        /** Zero BOTH pixel layers of the selection; attributes/labels are kept. */
        deleteSelection: () => {
          const { sheet } = get();
          if (!sheet) return;
          const indices = get().getSelectionIndices();
          pushHistory();
          const blocks = [...sheet.blocks];
          for (const i of indices) {
            const b = blocks[i];
            if (!b) continue;
            blocks[i] = { ...b, bottom: blankLayer(), top: blankLayer() };
          }
          set({ sheet: { ...sheet, blocks } });
        },

        /**
         * Delete metatiles: removes every block in the current selection
         * (rect select via shift-drag / shift-arrows) — or the active block
         * when there is no rect selection — from the sheet entirely. Surviving
         * blocks keep their ids (no renumber, Porymap ids stay meaningful).
         * Undoable; selection resets to the first survivor.
         */
        deleteSelectedBlocks: () => {
          const { sheet } = get();
          if (!sheet || sheet.blocks.length === 0) return 0;
          const indices = [...new Set(get().getSelectionIndices())].filter(
            (i) => i >= 0 && i < sheet.blocks.length,
          );
          if (indices.length === 0) return 0;
          pushHistory();
          const dead = new Set(indices);
          const blocks = sheet.blocks.filter((_, i) => !dead.has(i));
          const first = indices.sort((a, b) => a - b)[0]!;
          const nextSel = Math.min(first, Math.max(0, blocks.length - 1));
          set({
            sheet: {
              ...sheet,
              rows: rowsFor(blocks.length, BLOCK_COLUMNS),
              blocks,
            },
            selectedBlock: nextSel,
            selection: null,
            activeBlockId: blocks[nextSel]?.id ?? null,
          });
          return indices.length;
        },

        flipSelection: (h, v) => {
          const { sheet } = get();
          if (!sheet || (!h && !v)) return;
          const indices = get().getSelectionIndices();
          pushHistory();
          const blocks = [...sheet.blocks];
          for (const i of indices) {
            const b = blocks[i];
            if (!b) continue;
            blocks[i] = {
              ...b,
              bottom: flipIndices(b.bottom, BLOCK_PX * BLOCK_PX, h, v),
              top: flipIndices(b.top, BLOCK_PX * BLOCK_PX, h, v),
            };
          }
          set({ sheet: { ...sheet, blocks } });
        },

        // ---------- colour groups (smart indexing) ----------
        applyGroups: (groups) => {
          const sheet = get().sheet;
          if (!sheet || groups.length === 0) return 0;
          pushHistory();
          const membership = new Map<number, ColorGroup>();
          for (const g of groups) for (const id of g.blockIds) membership.set(id, g);
          const blocks = sheet.blocks.map((b) => {
            const target = membership.get(b.id);
            const slot = target?.id ?? 0;
            const from = effectivePalette(sheet, b);
            const to = slot === 0 ? sheet.palette : target!.palette;
            if (slot === 0 && (b.palette ?? 0) === 0) return b; // already primary — keep exact pixels
            return {
              ...b,
              ...(slot > 0 ? { palette: slot } : { palette: undefined }),
              bottom: remapLayerToPalette(b.bottom, from, to),
              top: remapLayerToPalette(b.top, from, to),
            };
          });
          // single-cluster plans stay in single-palette mode (no groups array)
          set({ sheet: { ...sheet, blocks, ...(groups.length > 1 ? { groups } : { groups: undefined }) } });
          return blocks.filter((b) => (b.palette ?? 0) > 0).length;
        },

        setBlockGroup: (blockId, groupId) => {
          const sheet = get().sheet;
          if (!sheet) return false;
          const groups = sheet.groups ?? [];
          const target = groupId === 0 ? null : groups.find((g) => g.id === groupId);
          if (groupId > 0 && !target) return false;
          pushHistory();
          const blocks = sheet.blocks.map((b) => {
            if (b.id !== blockId) return b;
            const from = effectivePalette(sheet, b);
            const to = target ? target.palette : sheet.palette;
            return {
              ...b,
              ...(groupId > 0 ? { palette: groupId } : { palette: undefined }),
              bottom: remapLayerToPalette(b.bottom, from, to),
              top: remapLayerToPalette(b.top, from, to),
            };
          });
          const nextGroups = groups.map((g) => {
            const without = g.blockIds.filter((id) => id !== blockId);
            if (g.id === groupId) return { ...g, blockIds: [...without, blockId].sort((a, b) => a - b) };
            return { ...g, blockIds: without };
          });
          set({ sheet: { ...sheet, blocks, groups: nextGroups } });
          return true;
        },

        clearGroups: () => {
          const sheet = get().sheet;
          if (!sheet?.groups) return;
          pushHistory();
          const blocks = sheet.blocks.map((b) => {
            if ((b.palette ?? 0) === 0) return b;
            const from = effectivePalette(sheet, b);
            return {
              ...b,
              palette: undefined,
              bottom: remapLayerToPalette(b.bottom, from, sheet.palette),
              top: remapLayerToPalette(b.top, from, sheet.palette),
            };
          });
          set({ sheet: { ...sheet, blocks, groups: undefined } });
        },

        renameGroup: (groupId, name) => {
          const sheet = get().sheet;
          if (!sheet?.groups) return;
          set({
            sheet: {
              ...sheet,
              groups: sheet.groups.map((g) => (g.id === groupId ? { ...g, name } : g)),
            },
          });
        },

        // ---------- prefabs ----------
        stampPrefab: (prefab) => {
          const sheet = get().sheet;
          if (!sheet) return 0;
          const plan = planPrefabStamp(prefab, sheet.palette);
          if (plan.blocks.length === 0) return 0;
          pushHistory();
          const blocks = [...sheet.blocks];
          const startId = nextBlockId(blocks);
          plan.blocks.forEach((pair, i) => {
            blocks.push({
              id: startId + i,
              label: plan.labels[i]!,
              behavior: 'MB_NORMAL',
              layerType: 0,
              encounter: false,
              terrain: 0,
              priority: false,
              background: false,
              bottom: [...pair.bottom],
              top: [...pair.top],
            });
          });
          set({
            sheet: { ...sheet, rows: rowsFor(blocks.length, BLOCK_COLUMNS), blocks },
            activeBlockId: startId,
            selectedBlock: blocks.length - plan.blocks.length,
            selection: null,
          });
          return plan.blocks.length;
        },

        // ---------- project files ----------
        saveProject: (prefabs) => {
          const { name, sheet, sourceFile, rev } = get();
          const payload = serializeProject({
            name,
            sheet: sheet ?? { name, columns: 0, rows: 0, palette: [], blocks: [] },
            prefabs,
            ui: {
              zoom: get().zoom,
              showGrid: get().showGrid,
              activeColor: get().activeColor,
              activeLayer: get().activeLayer,
              tool: get().tool,
            },
            sourceFile,
          });
          set({ lastSavedRev: rev });
          return payload;
        },

        openProject: (json) => {
          try {
            const parsed = parseProject(json);
            set({
              sheet: parsed.sheet,
              name: parsed.name,
              sourceFile: parsed.sourceFile,
              selectedBlock: 0,
              selection: null,
              activeBlockId: parsed.sheet.blocks[0]?.id ?? null,
              clipboard: null,
              past: [],
              future: [],
              rev: 0,
              lastSavedRev: 0,
              ...(parsed.ui
                ? {
                    zoom: parsed.ui.zoom,
                    showGrid: parsed.ui.showGrid,
                    activeColor: parsed.ui.activeColor,
                    activeLayer: parsed.ui.activeLayer,
                    tool: parsed.ui.tool,
                  }
                : {}),
            });
            return { ok: true, prefabs: parsed.prefabs, name: parsed.name };
          } catch (err) {
            return { ok: false, prefabs: [], error: err instanceof Error ? err.message : String(err) };
          }
        },

        // ---------- blocks ----------
        addBlankBlocks: (count) => {
          const sheet = get().sheet;
          if (!sheet || count <= 0) return;
          pushHistory();
          const blocks = [...sheet.blocks];
          for (let i = 0; i < count * BLOCK_COLUMNS; i++) blocks.push(newBlankBlock(blocks.length));
          set({
            sheet: { ...sheet, rows: rowsFor(blocks.length, BLOCK_COLUMNS), blocks },
          });
        },

        addBlock: () => {
          const sheet = get().sheet;
          if (!sheet) return -1;
          pushHistory();
          const blocks = [...sheet.blocks];
          const id = nextBlockId(blocks);
          blocks.push(newBlankBlock(id));
          set({
            sheet: { ...sheet, rows: rowsFor(blocks.length, BLOCK_COLUMNS), blocks },
            activeBlockId: id,
            selectedBlock: blocks.length - 1,
            selection: null,
          });
          return id;
        },

        duplicateBlock: (id) => {
          const sheet = get().sheet;
          if (!sheet) return -1;
          const idx = sheet.blocks.findIndex((b) => b.id === id);
          if (idx < 0) return -1;
          pushHistory();
          const blocks = [...sheet.blocks];
          const src = blocks[idx]!;
          const newId = nextBlockId(blocks);
          const copy: Block = { ...clone(src), id: newId, label: `${src.label}_COPY` };
          blocks.splice(idx + 1, 0, copy);
          set({
            sheet: { ...sheet, rows: rowsFor(blocks.length, BLOCK_COLUMNS), blocks },
            activeBlockId: newId,
            selectedBlock: idx + 1,
            selection: null,
          });
          return newId;
        },

        updateBlock: (id, patch) => {
          const sheet = get().sheet;
          if (!sheet) return;
          if (!sheet.blocks.some((b) => b.id === id)) return;
          pushHistory();
          const blocks = sheet.blocks.map((b) => (b.id === id ? { ...b, ...patch } : b));
          set({ sheet: { ...sheet, blocks } });
        },

        setBlockLabel: (id, label) => {
          get().updateBlock(id, { label });
        },

        // ---------- history ----------
        undo: () => {
          const { past, future, sheet } = get();
          if (!past.length || !sheet) return;
          const prev = past[past.length - 1];
          set({
            sheet: prev.sheet,
            past: past.slice(0, -1),
            future: [...future.slice(-49), { sheet }],
          });
        },
        redo: () => {
          const { past, future, sheet } = get();
          if (!future.length || !sheet) return;
          const nxt = future[future.length - 1];
          set({
            sheet: nxt.sheet,
            future: future.slice(0, -1),
            past: [...past.slice(-49), { sheet }],
          });
        },
      };
    },
    {
      name: 'gba-tileset-studio',
      version: 2,
      storage: createDebouncedLocalStorage(),
      partialize: (s): StudioPersisted => ({
        name: s.name,
        sheet: s.sheet,
        activeColor: s.activeColor,
        selectedBlock: s.selectedBlock,
        sourceFile: s.sourceFile,
      }),
      migrate: (persisted) => {
        const p = isRecord(persisted) ? persisted : {};
        const converted = convertV1Persisted(p);
        if (converted) return converted;
        const sheet = buildDemoSheet();
        return {
          name: sheet.name,
          sheet,
          activeColor: 1,
          selectedBlock: 0,
          sourceFile: null,
        };
      },
    },
  ),
);

// QA/testing hook: window.__studio
if (typeof window !== 'undefined') {
  (window as unknown as Record<string, unknown>).__studio = useStudio;
}

export type { StudioState };
