// Canvas rendering for tilesheets, blocks and block layers (16×16 block model).
// A block is drawn from its two 256-entry index layers; 8×8 hardware subtiles
// only matter at export/import time (see export.ts / import-zip.ts).
//
// Perf model: the full-sheet raster is built ONCE as 1:1 ImageData through a
// Uint32 palette LUT (no per-pixel fillRect / fillStyle strings), then upscaled
// with imageSmoothingEnabled=false — a GPU blit. This keeps large sheets (1000+
// metatiles) interactive.
import type { Block, GbaColor, Tilesheet, TransparentMode } from './types';
import { BLOCK_PX, SUBTILE_PX } from './types';
import { gbaToRgb8, TRANSPARENT_COLOR } from './color';
import { makeImageData, newCanvas } from './image';

/** Apply optional H/V flips to a square index array. `size` is the ENTRY COUNT
 *  (64 for 8×8 subtiles, 256 for 16×16 blocks); the edge is derived from it. */
export function flipIndices(pixels: number[], size: number, hflip: boolean, vflip: boolean): number[] {
  const edge = Math.sqrt(size);
  if (!Number.isInteger(edge) || edge < 1) return pixels.slice();
  const out = new Array<number>(size);
  for (let y = 0; y < edge; y++) {
    for (let x = 0; x < edge; x++) {
      const sx = hflip ? edge - 1 - x : x;
      const sy = vflip ? edge - 1 - y : y;
      out[y * edge + x] = pixels[sy * edge + sx] ?? 0;
    }
  }
  return out;
}

export interface BlockDrawOpts {
  /** composite = bottom then non-zero top; bottom/top = only that layer. */
  layerMode?: 'composite' | 'bottom' | 'top';
  /** checkerboard under index 0 (default true); false paints palette[0] literally (magenta/export mode). */
  checker?: boolean;
  /** in single-layer modes, ghost the inactive layer's non-zero pixels at alpha 0.35. */
  ghostInactive?: boolean;
}

export interface SheetDrawOpts {
  /** checker = UI checkerboard under index 0; magenta = literal palette color (export). */
  transparent?: TransparentMode;
  /** thin subtile grid + stronger block-edge grid (drawn at zoom >= 4). */
  gridOverlay?: boolean;
}

/* Little-endian RGBA words: 0xAABBGGRR */
const CHECKER_DARK = 0x59808080; // rgba(128,128,128,0.35)
const CHECKER_LIGHT = 0x59bebebe; // rgba(190,190,190,0.35)
/** Literal magenta word — drawn ONLY when a pixel's palette index falls OUTSIDE
 *  its palette (a corruption marker; lossless-by-construction data never hits
 *  this). It must never be reachable through index WRAPPING. */
const MAGENTA_WORD = 0xffff00ff;

function paletteWords(palette: GbaColor[]): Uint32Array {
  // Hi-colour groups carry up to 256 entries — the LUT MUST cover the real
  // palette length. A fixed 16-entry LUT wrapped every index ≥ 16 back onto
  // slots 0..15 (slot 0 = the magenta transparent slot), which scattered
  // "random magenta pixels" over large tilesets after smart indexing.
  const n = Math.max(16, palette.length);
  const lut = new Uint32Array(n);
  for (let i = 0; i < n; i++) {
    const c = palette[i] ?? TRANSPARENT_COLOR;
    // defensive: a non-finite channel (corrupt palette) would shift to 0 →
    // black — clamp to 0 explicitly and keep the rest of the sheet rendering
    const r = Number.isFinite(c.r) ? c.r : 0;
    const g = Number.isFinite(c.g) ? c.g : 0;
    const b = Number.isFinite(c.b) ? c.b : 0;
    const [r8, g8, b8] = gbaToRgb8({ r, g, b });
    lut[i] = (0xff000000 | (b8 << 16) | (g8 << 8) | r8) >>> 0;
  }
  return lut;
}

/** Composite index (top non-zero wins) of one block layer pair at pixel p. */
function compositeAt(block: Block, p: number): number {
  const t = block.top[p] ?? 0;
  return t !== 0 ? t : block.bottom[p] ?? 0;
}

/** Paint one index at block-local (px, py); index 0 uses checker or palette[0]. */
function fillIndex(
  ctx: CanvasRenderingContext2D,
  idx: number,
  px: number,
  py: number,
  dx: number,
  dy: number,
  scale: number,
  palette: GbaColor[],
  checker: boolean,
): void {
  if (idx === 0 && checker) {
    const dark = ((px + py) & 1) === 0;
    ctx.fillStyle = dark ? 'rgba(128,128,128,0.35)' : 'rgba(190,190,190,0.35)';
  } else {
    const c = palette[idx] ?? TRANSPARENT_COLOR;
    const [r, g, b] = gbaToRgb8(c);
    ctx.fillStyle = `rgb(${r},${g},${b})`;
  }
  ctx.fillRect(dx + px * scale, dy + py * scale, scale, scale);
}

/** Draw one 256-entry layer of a block at per-pixel scale. */
function drawLayer(
  ctx: CanvasRenderingContext2D,
  pixels: number[],
  palette: GbaColor[],
  dx: number,
  dy: number,
  scale: number,
  checker: boolean,
  skipZero: boolean,
): void {
  for (let y = 0; y < BLOCK_PX; y++) {
    for (let x = 0; x < BLOCK_PX; x++) {
      const idx = pixels[y * BLOCK_PX + x] ?? 0;
      if (skipZero && idx === 0) continue;
      fillIndex(ctx, idx, x, y, dx, dy, scale, palette, checker);
    }
  }
}

/** Draw one 16×16 block into ctx at pixel scale. */
export function drawBlock(
  ctx: CanvasRenderingContext2D,
  block: Block,
  dstX: number,
  dstY: number,
  scale: number,
  palette: GbaColor[],
  opts: BlockDrawOpts = {},
): void {
  const mode = opts.layerMode ?? 'composite';
  const checker = opts.checker ?? true;
  const prevAlpha = ctx.globalAlpha;
  if (mode === 'composite') {
    drawLayer(ctx, block.bottom, palette, dstX, dstY, scale, checker, false);
    drawLayer(ctx, block.top, palette, dstX, dstY, scale, checker, true);
  } else {
    const active = mode === 'bottom' ? block.bottom : block.top;
    const inactive = mode === 'bottom' ? block.top : block.bottom;
    drawLayer(ctx, active, palette, dstX, dstY, scale, checker, false);
    if (opts.ghostInactive) {
      ctx.globalAlpha = 0.35 * prevAlpha;
      drawLayer(ctx, inactive, palette, dstX, dstY, scale, false, true);
      ctx.globalAlpha = prevAlpha;
    }
  }
}

/**
 * Render one 16×16 block composite to a 1:1 ImageData (fast preview path —
 * pair with `image-rendering: pixelated` CSS upscale; no PNG encode, no
 * per-pixel fillRect). Index 0 uses the checkerboard unless `checker: false`.
 */
export function renderBlockImageData(
  block: Block,
  palette: GbaColor[],
  opts: { checker?: boolean } = {},
): ImageData {
  const img = makeImageData(BLOCK_PX, BLOCK_PX);
  const u32 = new Uint32Array(img.data.buffer);
  const lut = paletteWords(palette);
  const checker = opts.checker ?? true;
  for (let y = 0; y < BLOCK_PX; y++) {
    for (let x = 0; x < BLOCK_PX; x++) {
      const idx = compositeAt(block, y * BLOCK_PX + x);
      u32[y * BLOCK_PX + x] =
        idx === 0 && checker
          ? ((x + y) & 1) === 0
            ? CHECKER_DARK
            : CHECKER_LIGHT
          : idx < lut.length
            ? lut[idx]!
            : MAGENTA_WORD;
    }
  }
  return img;
}

/** Render a full tilesheet (grid of 16×16 blocks) to a canvas at per-block-pixel zoom. */
export function renderTilesheetCanvas(
  sheet: Tilesheet,
  zoom: number,
  opts: SheetDrawOpts = {},
): HTMLCanvasElement {
  const w1 = sheet.columns * BLOCK_PX;
  const h1 = sheet.rows * BLOCK_PX;
  const checker = (opts.transparent ?? 'checker') !== 'magenta';

  // 1) 1:1 index raster via Uint32 palette LUTs (one per palette slot —
  //    multi-palette sheets render each block with its group's colours)
  const img = makeImageData(w1, h1);
  const u32 = new Uint32Array(img.data.buffer);
  const primaryLut = paletteWords(sheet.palette);
  const groupLuts = new Map<number, Uint32Array>();
  const lutFor = (block: Block | undefined): Uint32Array => {
    const slot = block?.palette ?? 0;
    if (slot === 0 || !sheet.groups) return primaryLut;
    let lut = groupLuts.get(slot);
    if (!lut) {
      const g = sheet.groups.find((gr) => gr.id === slot);
      lut = g ? paletteWords(g.palette) : primaryLut;
      groupLuts.set(slot, lut);
    }
    return lut;
  };
  const total = sheet.columns * sheet.rows;
  for (let bi = 0; bi < total; bi++) {
    const block = sheet.blocks[bi];
    const bx = (bi % sheet.columns) * BLOCK_PX;
    const by = ((bi / sheet.columns) | 0) * BLOCK_PX;
    const lut = lutFor(block);
    for (let y = 0; y < BLOCK_PX; y++) {
      const rowOff = (by + y) * w1 + bx;
      for (let x = 0; x < BLOCK_PX; x++) {
        const idx = block ? compositeAt(block, y * BLOCK_PX + x) : 0;
        u32[rowOff + x] =
          idx === 0 && checker
            ? ((bx + x + by + y) & 1) === 0
              ? CHECKER_DARK
              : CHECKER_LIGHT
            : idx < lut.length
              ? lut[idx]!
              : MAGENTA_WORD;
      }
    }
  }

  // 2) crisp GPU upscale to zoom
  const canvas = newCanvas(w1 * zoom, h1 * zoom);
  const ctx = canvas.getContext('2d');
  if (!ctx) return canvas;
  const tmp = newCanvas(w1, h1);
  const tctx = tmp.getContext('2d');
  if (!tctx) return canvas;
  tctx.putImageData(img, 0, 0);
  ctx.imageSmoothingEnabled = false;
  ctx.drawImage(tmp, 0, 0, canvas.width, canvas.height);

  if (opts.gridOverlay && zoom >= 4) drawGridOverlay(ctx, sheet, zoom);
  return canvas;
}

/** Thin lines between 8×8 subtiles + stronger lines between 16×16 blocks. */
function drawGridOverlay(ctx: CanvasRenderingContext2D, sheet: Tilesheet, zoom: number): void {
  const w = sheet.columns * BLOCK_PX * zoom;
  const h = sheet.rows * BLOCK_PX * zoom;
  const vline = (x: number) => {
    ctx.beginPath();
    ctx.moveTo(x + 0.5, 0);
    ctx.lineTo(x + 0.5, h);
    ctx.stroke();
  };
  const hline = (y: number) => {
    ctx.beginPath();
    ctx.moveTo(0, y + 0.5);
    ctx.lineTo(w, y + 0.5);
    ctx.stroke();
  };
  ctx.lineWidth = 1;
  // subtile boundaries (16 subtiles per 128px sheet row)
  ctx.strokeStyle = 'rgba(0,0,0,0.12)';
  for (let x = 0; x <= sheet.columns * (BLOCK_PX / SUBTILE_PX); x++) vline(x * SUBTILE_PX * zoom);
  for (let y = 0; y <= sheet.rows * (BLOCK_PX / SUBTILE_PX); y++) hline(y * SUBTILE_PX * zoom);
  // block boundaries
  ctx.strokeStyle = 'rgba(0,0,0,0.25)';
  for (let x = 0; x <= sheet.columns; x++) vline(x * BLOCK_PX * zoom);
  for (let y = 0; y <= sheet.rows; y++) hline(y * BLOCK_PX * zoom);
}
