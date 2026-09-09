// Index-aware GBA color quantization: RGBA -> 16-color indexed palette (15-bit snapped).
// Perf model: 15-bit BGR keys fit in 0..32767, so the hot paths use typed-array
// LUTs (Int32Array histogram, Int16Array palette-index cache) instead of Maps —
// O(1) with zero hashing for multi-megapixel imports.
import type { GbaColor } from './types';
import { rgb8ToGba, gbaToRgb8, TRANSPARENT_COLOR, isTransparentPixel } from './color';

export interface QuantizeOptions {
  /** Reserve index 0 for transparency (alpha<128 or pure magenta). Default true. */
  reserveTransparent?: boolean;
  /** Usable opaque colors: 15 with transparency reserved, else 16. */
  maxColors?: number;
}

export interface QuantizeResult {
  palette: GbaColor[]; // always 16 entries
  indexed: Uint8Array; // one palette index (0..15) per source pixel
  width: number;
  height: number;
  transparentCount: number;
}

interface Bucket {
  colors: GbaColor[];
  weights: number[];
}

/**
 * Longest-channel median cut over a weighted 15-bit color histogram.
 * `weights` runs PARALLEL to `keys` (weight[i] belongs to keys[i]/colors[i]).
 */
function medianCut(keys: number[], colors: GbaColor[], weights: ReadonlyArray<number>, n: number): GbaColor[] {
  if (colors.length === 0) return [];
  let boxes: Bucket[] = [{ colors, weights: keys.map((_k, i) => sanitizeWeight(weights[i])) }];

  const split = (box: Bucket): [Bucket, Bucket] | null => {
    if (box.colors.length < 2) return null;
    // longest channel by weighted spread
    let channel: 'r' | 'g' | 'b' = 'r';
    let bestSpread = -1;
    for (const ch of ['r', 'g', 'b'] as const) {
      let min = 32;
      let max = -1;
      for (const c of box.colors) {
        if (c[ch] < min) min = c[ch];
        if (c[ch] > max) max = c[ch];
      }
      const spread = (max - min) * (ch === 'r' ? 30 : ch === 'g' ? 59 : 11); // luma-ish weight
      if (spread > bestSpread) {
        bestSpread = spread;
        channel = ch;
      }
    }
    if (bestSpread <= 0) return null;
    const paired = box.colors
      .map((c, i) => ({ c, w: box.weights[i] ?? 0 }))
      .sort((a, b) => a.c[channel] - b.c[channel]);
    const total = paired.reduce((s, p) => s + p.w, 0);
    let acc = 0;
    let cut = 0;
    for (let i = 0; i < paired.length; i++) {
      acc += paired[i].w;
      if (acc >= total / 2) {
        cut = Math.min(Math.max(i + 1, 1), paired.length - 1);
        break;
      }
    }
    const mk = (slice: typeof paired): Bucket => ({
      colors: slice.map((p) => p.c),
      weights: slice.map((p) => p.w),
    });
    return [mk(paired.slice(0, cut)), mk(paired.slice(cut))];
  };

  while (boxes.length < n) {
    // expand the box with the largest weighted count that can still split
    boxes.sort((a, b) => {
      const sa = a.weights.reduce((x, y) => x + y, 0);
      const sb = b.weights.reduce((x, y) => x + y, 0);
      return sb - sa;
    });
    let didSplit = false;
    for (let i = 0; i < boxes.length; i++) {
      const parts = split(boxes[i]);
      if (parts) {
        boxes.splice(i, 1, parts[0], parts[1]);
        didSplit = true;
        break;
      }
    }
    if (!didSplit) break;
  }

  // empty boxes (NaN-weight degenerate splits) must never reach the palette —
  // they used to come out as TRANSPARENT_COLOR and flood tiles with magenta
  return boxes
    .filter((box) => box.colors.length > 0)
    .map((box) => {
      let tr = 0;
      let tg = 0;
      let tb = 0;
      let tw = 0;
      for (let i = 0; i < box.colors.length; i++) {
        const w = sanitizeWeight(box.weights[i]);
        tr += box.colors[i]!.r * w;
        tg += box.colors[i]!.g * w;
        tb += box.colors[i]!.b * w;
        tw += w;
      }
      if (tw === 0) {
        // no weight information — fall back to the box mean
        for (const c of box.colors) {
          tr += c.r;
          tg += c.g;
          tb += c.b;
        }
        const n2 = box.colors.length;
        return { r: Math.round(tr / n2), g: Math.round(tg / n2), b: Math.round(tb / n2) };
      }
      return {
        r: Math.round(tr / tw),
        g: Math.round(tg / tw),
        b: Math.round(tb / tw),
      };
    });
}

/** Non-finite/undefined weights would poison every sum downstream (NaN split
 *  points → empty boxes → magenta palette slots). Clamp them up front. */
function sanitizeWeight(w: number | undefined): number {
  return typeof w === 'number' && Number.isFinite(w) ? w : 0;
}

interface PaletteLut {
  /** Precomputed rgb8 per palette entry (from `from` up to `limit`). */
  rgb: Uint8Array; // 3 bytes per entry
  from: number;
  /** Exclusive upper bound — entries past the real colors are magenta
   *  fillers and must never win a nearest-color search (they'd turn opaque
   *  pixels transparent). */
  limit: number;
}

function makePaletteLut(palette: GbaColor[], from: number, limit: number): PaletteLut {
  const rgb = new Uint8Array(palette.length * 3);
  const end = Math.max(from, Math.min(limit, palette.length));
  for (let i = from; i < end; i++) {
    const [r, g, b] = gbaToRgb8(palette[i]!);
    rgb[i * 3] = r;
    rgb[i * 3 + 1] = g;
    rgb[i * 3 + 2] = b;
  }
  return { rgb, from, limit: end };
}

/** Nearest palette index by weighted rgb distance (luma-weighted squared). */
function nearestIndex(lut: PaletteLut, r: number, g: number, b: number): number {
  let best = lut.from;
  let bestD = Infinity;
  for (let i = lut.from; i < lut.limit; i++) {
    const dr = r - lut.rgb[i * 3]!;
    const dg = g - lut.rgb[i * 3 + 1]!;
    const db = b - lut.rgb[i * 3 + 2]!;
    const d = dr * dr * 30 + dg * dg * 59 + db * db * 11;
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  }
  return best;
}

/** Fast 15-bit key — bit-exact with bgr15(rgb8ToGba(r,g,b)) (rounds, not shifts). */
function key15(r: number, g: number, b: number): number {
  return (
    Math.round((r / 255) * 31) |
    (Math.round((g / 255) * 31) << 5) |
    (Math.round((b / 255) * 31) << 10)
  );
}

/**
 * Build an optimised GBA palette from a weighted 15-bit histogram: exact
 * frequency ordering when it fits, weighted median cut otherwise. Used by the
 * smart-indexing engine (grouping.ts) to give each colour group its own
 * 16-colour palette.
 * @param counts pixel counts PARALLEL to `keys` (counts[i] belongs to
 *               keys[i]) — pass `keys.map((k) => histogram[k])` when your
 *               counts are key-indexed.
 * @returns up to `maxOpaque` opaque colours (caller adds the transparent slot).
 */
export function buildPaletteFromHistogram(
  keys: readonly number[],
  counts: ReadonlyArray<number>,
  maxOpaque: number,
): GbaColor[] {
  if (keys.length === 0) return [];
  if (keys.length <= maxOpaque) {
    return keys
      .map((k, i) => ({ k, n: sanitizeWeight(counts[i]) }))
      .sort((a, b) => b.n - a.n)
      .map((p) => fromKey15(p.k));
  }
  return medianCut([...keys], keys.map((k) => fromKey15(k)), counts, maxOpaque);
}

/** Inverse of key15 (bit-exact): 15-bit BGR key → GbaColor. */
export function fromKey15(key: number): GbaColor {
  return { r: key & 31, g: (key >> 5) & 31, b: (key >> 10) & 31 };
}

/**
 * Quantize RGBA ImageData into a 16-entry GBA palette + index map.
 * Index-aware: exact 15-bit matches always win; transparency is preserved at index 0.
 */
export function quantizeToGba(img: ImageData, opts: QuantizeOptions = {}): QuantizeResult {
  const reserveTransparent = opts.reserveTransparent ?? true;
  const maxOpaque = opts.maxColors ?? (reserveTransparent ? 15 : 16);
  const px = img.data;
  const total = img.width * img.height;

  // pass 1: histogram of opaque 15-bit colors (typed-array LUT, no hashing)
  const counts = new Int32Array(32768);
  const slots = new Int32Array(32768).fill(-1);
  const colors: GbaColor[] = [];
  const keys: number[] = [];
  const indexed = new Uint8Array(total);
  const isTrans = new Uint8Array(total);
  let transparentCount = 0;

  for (let i = 0, p = 0; i < px.length; i += 4, p++) {
    const r = px[i]!;
    const g = px[i + 1]!;
    const b = px[i + 2]!;
    const a = px[i + 3]!;
    if (reserveTransparent && isTransparentPixel(r, g, b, a)) {
      isTrans[p] = 1;
      transparentCount++;
      continue;
    }
    const k = key15(r, g, b);
    let s = slots[k];
    if (s < 0) {
      s = colors.length;
      slots[k] = s;
      keys.push(k);
      colors.push(rgb8ToGba(r, g, b));
      counts[k] = 1;
    } else {
      counts[k]++;
    }
  }

  // exact path keeps every 15-bit color verbatim, sorted by frequency (≤15 colors)
  let opaqueColors: GbaColor[];
  const overPalette = colors.length > maxOpaque;
  if (!overPalette) {
    const order = colors
      .map((c, i) => ({ c, n: counts[keys[i]!] }))
      .sort((a, b) => b.n - a.n);
    opaqueColors = order.map((p) => p.c);
  } else {
    opaqueColors = medianCut(keys, colors, keys.map((k) => counts[k] ?? 0), maxOpaque);
  }

  const palette: GbaColor[] = new Array(16).fill(null).map(() => ({ ...TRANSPARENT_COLOR }));
  if (reserveTransparent) palette[0] = { ...TRANSPARENT_COLOR };
  for (let i = 0; i < Math.min(maxOpaque, opaqueColors.length); i++) {
    palette[reserveTransparent ? i + 1 : i] = opaqueColors[i]!;
  }

  // pass 2: map pixels through a 15-bit-key -> palette-index LUT (only REAL
  // palette entries are searchable — magenta filler slots stay out of range)
  const searchFrom = reserveTransparent ? 1 : 0;
  const lut = new Int16Array(32768).fill(-1);
  const palLut = makePaletteLut(palette, searchFrom, searchFrom + opaqueColors.length);

  if (!overPalette) {
    // exact-match mode: every histogram color resolves to its nearest palette entry
    for (let ci = 0; ci < colors.length; ci++) {
      const [r, g, b] = gbaToRgb8(colors[ci]!);
      lut[keys[ci]!] = nearestIndex(palLut, r, g, b);
    }
  }

  for (let i = 0, p = 0; i < px.length; i += 4, p++) {
    if (reserveTransparent && isTrans[p]) {
      indexed[p] = 0;
      continue;
    }
    const r = px[i]!;
    const g = px[i + 1]!;
    const b = px[i + 2]!;
    const k = key15(r, g, b);
    let idx = lut[k];
    if (idx < 0) {
      // miss path (≤ once per unique color): exact semantics via gbaToRgb8
      const [r8, g8, b8] = gbaToRgb8(rgb8ToGba(r, g, b));
      idx = nearestIndex(palLut, r8, g8, b8);
      lut[k] = idx;
    }
    indexed[p] = idx;
  }

  return {
    palette,
    indexed,
    width: img.width,
    height: img.height,
    transparentCount,
  };
}
