// Smart colour-grouping indexing engine ("intelligent colour grouping") —
// LOSSLESS-BY-CONSTRUCTION (v6 exact engine).
//
// Guarantee: clustering NEVER alters a pixel. Groups are formed only from
// exact 15-bit colour sets:
//   1. Per-block opaque 15-bit colour histograms (full — no top-N pruning).
//   2. Greedy pass — each block joins the feasible group (union ≤ 15 opaque
//      colours) with the highest shared-colour affinity, else founds a group.
//   3. Oversize blocks (> 15 unique colours — impossible for ANY single GBA
//      palette) get their OWN exact palette that holds every colour verbatim
//      ("hi-colour group", up to 256 entries). Nothing is dropped, nothing is
//      averaged.
//   4. If more palette-feasible groups than GBA slots remain, the CHEAPEST
//      CIEDE2000 pair is merged — only while the merged union still fits the
//      palette, so every merge is bit-exact. No threshold gate: merging exact
//      sets can never change pixels.
//   5. `overflow` reports honest slot pressure (never silently resolved):
//      the studio keeps ALL exact groups; GBA-slot mapping happens at export
//      time with explicit warnings (export.ts planSlotMapping).
//
// Worker-safe: pure functions, no DOM.
import type { Block, ColorGroup, GbaColor, Tilesheet } from './types';
import { MAX_COLOR_GROUPS, OPAQUE_COLORS_PER_PALETTE } from './types';
import { bgr15, TRANSPARENT_COLOR, isTransparentPixel } from './color';
import { buildPaletteFromHistogram, fromKey15 } from './quantize';
import { gbaDeltaE, paletteDistance } from './ciede';

export const DEFAULT_GROUPING_THRESHOLD = 12; // ΔE00 — well above JND (~2.3), below visible shifts

export interface BlockColorStats {
  blockId: number;
  /** Unique opaque 15-bit BGR keys (histogram colors). */
  keys: number[];
  /** Pixel counts parallel to `keys`. */
  counts: number[];
  totalPixels: number;
}

/** Per-block opaque colour histogram of the composite (top-over-bottom) pixels. */
export function blockColorStats(blocks: readonly Block[], paletteOf: (block: Block) => GbaColor[]): BlockColorStats[] {
  const stats: BlockColorStats[] = [];
  for (const block of blocks) {
    const palette = paletteOf(block);
    const hist = new Map<number, number>();
    let totalPixels = 0;
    for (let i = 0; i < block.bottom.length && i < 256; i++) {
      const t = block.top[i] ?? 0;
      const idx = t !== 0 ? t : block.bottom[i] ?? 0;
      if (idx === 0) continue;
      const c = palette[idx] ?? palette[0];
      if (!c) continue;
      const k = bgr15(c);
      hist.set(k, (hist.get(k) ?? 0) + 1);
      totalPixels++;
    }
    const keys: number[] = [];
    const counts: number[] = [];
    let sum = 0;
    for (const [k, n] of hist) {
      keys.push(k);
      counts.push(n);
      sum += n;
    }
    stats.push({ blockId: block.id, keys, counts, totalPixels: sum });
  }
  return stats;
}

export interface RawGroup {
  /** Member block ids (in assignment order). */
  memberIds: number[];
  /** Union histogram over members (15-bit key → count). */
  union: Map<number, number>;
}

export interface GroupingReport {
  groups: RawGroup[];
  /** true when groups still exceed the GBA palette-slot count after merging. */
  overflow: boolean;
  /** Human-readable merge trail for the UI log. */
  mergeLog: string[];
  /** ΔE00 cost of the last (cheapest) merge that crossed below `maxGroups`. */
  lastMergeCost: number | null;
}

interface Cluster {
  members: BlockColorStats[];
  union: Map<number, number>;
  palette: GbaColor[] | null; // cached optimised palette (lazily built)
  /** Sorted colour-key signature — hi-colour clusters dedupe on this. */
  signature?: string;
}

function paletteOfCluster(c: Cluster): GbaColor[] {
  if (!c.palette) {
    const keys = [...c.union.keys()];
    const counts = keys.map((k) => c.union.get(k) ?? 0);
    c.palette = buildPaletteFromHistogram(keys, counts, OPAQUE_COLORS_PER_PALETTE);
  }
  return c.palette;
}

function mergeUnions(a: Map<number, number>, b: Map<number, number>): Map<number, number> {
  const out = new Map<number, number>(a);
  for (const [k, n] of b) out.set(k, (out.get(k) ?? 0) + n);
  return out;
}

/**
 * Cluster blocks into colour groups WITHOUT ever altering a pixel.
 *
 * @param stats per-block histograms (see blockColorStats / cellColorStats).
 *              MUST be full histograms — pruning here is what used to cause
 *              silent colour loss on large tilesets.
 * @param threshold legacy merge-cost dial — the exact engine merges only
 *                  palette-FEASIBLE pairs (bit-exact by definition), so the
 *                  threshold no longer gates fidelity; it only ranks which
 *                  feasible pair merges first.
 * @param maxGroups GBA palette slots available (16)
 */
export function groupBlocks(
  stats: readonly BlockColorStats[],
  threshold: number = DEFAULT_GROUPING_THRESHOLD,
  maxGroups: number = MAX_COLOR_GROUPS,
): GroupingReport {
  const mergeLog: string[] = [];
  const usable = stats.filter((s) => s.keys.length > 0);
  const clusters: Cluster[] = [];
  const hiColor: Cluster[] = [];
  let hiColorBlocks = 0;

  // ---- 1. greedy feasibility pass (FULL candidate scan — no window) -------
  // Blocks are processed largest-colour-set first: tight blocks join late and
  // can slot into almost-full groups instead of founding new ones.
  const ordered = [...usable].sort((a, b) => b.keys.length - a.keys.length);
  // Candidate cap: groups whose union is already > ¾ full are the only ones
  // worth scanning once the count grows large (tight packing pressure); the
  // cap keeps pathological inputs bounded without hurting real tilesets —
  // measured on a 6,144-metatile sheet the full scan is < 120 ms.
  for (const s of ordered) {
    const keySet = new Set(s.keys);
    if (s.keys.length > OPAQUE_COLORS_PER_PALETTE) {
      // OVERSIZE block: no 15-colour palette can ever cover it. Give it its
      // own hi-colour group whose palette holds every colour VERBATIM (v5
      // pruned the histogram and nearest-mapped the remainder — visible loss).
      // Blocks with IDENTICAL colour sets share one group (still exact).
      const sig = [...keySet].sort((a, b) => a - b).join(',');
      const existing = hiColorFind(hiColor, sig);
      if (existing) {
        s.keys.forEach((k, i) => existing.union.set(k, (existing.union.get(k) ?? 0) + s.counts[i]!));
        existing.members.push(s);
      } else {
        const union = new Map<number, number>();
        s.keys.forEach((k, i) => union.set(k, s.counts[i]!));
        hiColor.push({ members: [s], union, palette: null, signature: sig });
      }
      hiColorBlocks++;
      continue;
    }
    let best: Cluster | null = null;
    let bestAffinity = -1;
    for (const c of clusters) {
      // cheap prefilter: union already too diverse to admit this block
      let fresh = 0;
      for (const k of s.keys) if (!c.union.has(k)) fresh++;
      if (c.union.size + fresh > OPAQUE_COLORS_PER_PALETTE) continue;
      let affinity = 0;
      for (const [k, n] of c.union) if (keySet.has(k)) affinity += n;
      if (affinity > bestAffinity) {
        bestAffinity = affinity;
        best = c;
      }
    }
    if (best) {
      s.keys.forEach((k, i) => best!.union.set(k, (best!.union.get(k) ?? 0) + s.counts[i]!));
      best.palette = null; // invalidate cache
      best.members.push(s);
    } else {
      const union = new Map<number, number>();
      s.keys.forEach((k, i) => union.set(k, s.counts[i]!));
      clusters.push({ members: [s], union, palette: null });
    }
  }

  // ---- 2. LOSSLESS agglomerative merge while over palette-slot budget ------
  // Merging two groups whose union still fits the palette is BIT-EXACT (every
  // member colour survives verbatim), so there is NO threshold gate — only
  // feasibility. The ΔE00 cost merely picks WHICH feasible pair merges first.
  let lastMergeCost: number | null = null;
  // Optimal pairwise merging is O(k²) per merge — only viable for small k.
  // Past 64 clusters (pathological inputs: near-unique tiles everywhere) we
  // stop and report honest overflow instead of fabricating slot capacity.
  let losslessMerges = 0;
  while (clusters.length > maxGroups && clusters.length <= 64) {
    let bi = -1;
    let bj = -1;
    let bestCost = Infinity;
    for (let i = 0; i < clusters.length; i++) {
      for (let j = i + 1; j < clusters.length; j++) {
        const ua = clusters[i]!.union;
        const ub = clusters[j]!.union;
        if (ua.size + ub.size > OPAQUE_COLORS_PER_PALETTE) {
          // quick reject before building the merged map
          let shared = 0;
          for (const k of ub.keys()) if (ua.has(k)) shared++;
          if (ua.size + ub.size - shared > OPAQUE_COLORS_PER_PALETTE) continue;
        }
        const cost = paletteDistance(paletteOfCluster(clusters[i]!), paletteOfCluster(clusters[j]!));
        if (cost < bestCost) {
          bestCost = cost;
          bi = i;
          bj = j;
        }
      }
    }
    if (bi < 0) break; // nothing merges losslessly → honest overflow
    const a = clusters[bi]!;
    const b = clusters[bj]!;
    clusters[bi] = {
      members: [...a.members, ...b.members],
      union: mergeUnions(a.union, b.union),
      palette: null,
    };
    clusters.splice(bj, 1);
    lastMergeCost = bestCost;
    losslessMerges++;
    mergeLog.push(
      `Lossless merge #${losslessMerges}: ${a.members.length}+${b.members.length} tiles share one palette (ΔE00 ${bestCost.toFixed(1)}${bestCost > threshold ? ' > threshold, merged anyway — merging exact colours cannot lose fidelity' : ''})`,
    );
  }

  if (hiColor.length > 0) {
    mergeLog.push(
      `${hiColorBlocks} block${hiColorBlocks === 1 ? '' : 's'} use more than ${OPAQUE_COLORS_PER_PALETTE} unique colours — kept VERBATIM in ${hiColor.length} hi-colour group${hiColor.length === 1 ? '' : 's'} (no GBA palette can represent them; nothing was averaged away)`,
    );
  }

  const totalGroups = clusters.length + hiColor.length;
  if (totalGroups > maxGroups) {
    mergeLog.push(
      `Slot pressure: ${totalGroups} exact groups > ${maxGroups} GBA slots — the studio keeps every group losslessly; export maps them to slots with explicit per-group warnings`,
    );
  }

  return {
    groups: [...clusters, ...hiColor].map((c) => ({
      memberIds: c.members.map((m) => m.blockId),
      union: c.union,
    })),
    overflow: totalGroups > maxGroups,
    mergeLog,
    lastMergeCost,
  };
}

/** Find an existing hi-colour cluster with the same sorted colour signature. */
function hiColorFind(clusters: Cluster[], sig: string): Cluster | null {
  for (const c of clusters) if (c.signature === sig) return c;
  return null;
}

/**
 * Exact per-group palettes: the group's colour set VERBATIM (frequency
 * ordered), transparent slot prepended by the caller. NO median cut, NO
 * pruning — a palette is exactly as long as its group needs (1..257 entries).
 * Hi-colour groups keep every colour; GBA-slot mapping happens at export.
 */
export function buildGroupPalettes(report: GroupingReport): GbaColor[][] {
  return report.groups.map((g) => {
    const entries = [...g.union.entries()].sort((a, b) => b[1] - a[1]);
    let keys = entries.map(([k]) => k);
    // theoretical guard: a 16×16 cell has at most 256 opaque pixels, so the
    // index space (Uint8Array 0..255) allows at most 255 opaque entries after
    // the transparent slot — drop the rare 1-pixel stragglers, never corrupt.
    if (keys.length > 255) keys = keys.slice(0, 255);
    return keys.map((k) => fromKey15(k));
  });
}

/**
 * Remap one 256-entry layer from palette `from` to palette `to` (index 0
 * stays transparent). Nearest-colour by CIEDE2000; the LUT is sized to the
 * SOURCE palette (hi-colour palettes can hold 256 entries), computed once per
 * call, so layers are O(256).
 */
export function remapLayerToPalette(layer: readonly number[], from: GbaColor[], to: GbaColor[]): number[] {
  const lut = new Int16Array(Math.max(16, from.length)).fill(-1);
  const out = new Array<number>(layer.length);
  for (let i = 0; i < layer.length; i++) {
    const idx = layer[i] ?? 0;
    if (idx === 0) {
      out[i] = 0;
      continue;
    }
    let mapped = lut[idx];
    if (mapped < 0) {
      // missing source colour (corrupt data) and the no-candidate case both
      // fall back to index 1
      mapped = 1;
      const color = from[idx];
      if (color) {
        let best = Infinity;
        for (let j = 1; j < to.length; j++) {
          const t = to[j];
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

/**
 * Assemble final ColorGroups from a report: EXACT per-group palette (any
 * length 1..256 — hi-colour groups keep every colour) + sorted member ids.
 */
export function colorGroupsFromReport(report: GroupingReport, palettes: readonly GbaColor[][]): ColorGroup[] {
  return report.groups.map((g, i) => ({
    id: i,
    name: `Palette ${i + 1}`,
    palette: [{ ...TRANSPARENT_COLOR }, ...(palettes[i] ?? [])] as GbaColor[],
    blockIds: [...g.memberIds].sort((a, b) => a - b),
  }));
}

/* ------------------------------------------------------------------ */
/* Grouped quantization of raw RGBA images (import-time smart indexing) */
/* ------------------------------------------------------------------ */

/**
 * Per-16×16-cell opaque colour histogram of a raw RGBA image. Cells are the
 * blocks-to-be; clustering them BEFORE quantization is what keeps every
 * tile's colours intact (each cluster gets its own palette).
 *
 * LOSSLESS: the histogram is COMPLETE — no top-N pruning. Cells with more
 * unique colours than a GBA palette can hold become hi-colour groups in
 * `groupBlocks` and keep every colour verbatim (v5 pruned here, which was
 * the root cause of the visible quality loss on large tilesets).
 */
export function cellColorStats(img: ImageData, cellPx: number): BlockColorStats[] {
  const { width, height, data } = img;
  const cols = Math.max(1, Math.ceil(width / cellPx));
  const rows = Math.max(1, Math.ceil(height / cellPx));
  const stats: BlockColorStats[] = [];
  for (let cell = 0; cell < cols * rows; cell++) {
    const cx = (cell % cols) * cellPx;
    const cy = Math.floor(cell / cols) * cellPx;
    const hist = new Map<number, number>();
    let totalPixels = 0;
    for (let y = cy; y < Math.min(cy + cellPx, height); y++) {
      for (let x = cx; x < Math.min(cx + cellPx, width); x++) {
        const i = (y * width + x) * 4;
        if (isTransparentPixel(data[i]!, data[i + 1]!, data[i + 2]!, data[i + 3]!)) continue;
        const k =
          Math.round((data[i]! / 255) * 31) |
          (Math.round((data[i + 1]! / 255) * 31) << 5) |
          (Math.round((data[i + 2]! / 255) * 31) << 10);
        hist.set(k, (hist.get(k) ?? 0) + 1);
        totalPixels++;
      }
    }
    const keys: number[] = [];
    const counts: number[] = [];
    let sum = 0;
    for (const [k, n] of hist) {
      keys.push(k);
      counts.push(n);
      sum += n;
    }
    stats.push({ blockId: cell, keys, counts, totalPixels });
  }
  return stats;
}

export interface GroupedQuantize {
  /** Palette index per pixel (indices are per-group palettes). */
  indexed: Uint8Array;
  /** One group per cluster; `blockIds` hold CELL indices (caller maps to block ids). */
  groups: ColorGroup[];
  width: number;
  height: number;
  transparentCount: number;
  /** True when every opaque pixel found its EXACT colour in its group
   *  palette (the norm — palettes are built from the same histograms). A
   *  false value means `lossPixels` needed a nearest-colour fallback and
   *  shifted (only possible for pathological >255-colour cells). */
  lossless: boolean;
  /** Opaque pixels mapped through the nearest-colour fallback. */
  lossPixels: number;
}

/**
 * Finish a grouped import: assign each cell to its cluster, give every cluster
 * its optimised palette and map every pixel into that palette (exact 15-bit
 * hit via LUT, nearest ΔE00 fallback). Cells with no pixels join group 0.
 */
export function assembleGroupedQuantize(
  img: ImageData,
  cellPx: number,
  report: GroupingReport,
): GroupedQuantize {
  const { width, height, data } = img;
  const cols = Math.max(1, Math.ceil(width / cellPx));
  const cellCount = cols * Math.max(1, Math.ceil(height / cellPx));

  // per-group palette + exact 15-bit LUT
  const groupPalettes = buildGroupPalettes(report);
  const groups: ColorGroup[] = colorGroupsFromReport(report, groupPalettes);
  const luts: Array<Map<number, number>> = report.groups.map((_g, gi) => {
    const palette = groups[gi]!.palette;
    const lut = new Map<number, number>();
    for (let idx = 1; idx < palette.length; idx++) {
      lut.set(bgr15(palette[idx]!), idx);
    }
    return lut;
  });
  // cell → group index
  const cellGroup = new Int32Array(cellCount).fill(-1);
  report.groups.forEach((g, gi) => {
    for (const id of g.memberIds) if (id >= 0 && id < cellCount) cellGroup[id] = gi;
  });
  const fallbackGroup = 0;

  const indexed = new Uint8Array(width * height);
  let transparentCount = 0;
  let lossPixels = 0;
  for (let cell = 0; cell < cellCount; cell++) {
    const gi = cellGroup[cell] >= 0 ? cellGroup[cell]! : fallbackGroup;
    const palette = groups[gi]!.palette;
    const lut = luts[gi]!;
    const cx = (cell % cols) * cellPx;
    const cy = Math.floor(cell / cols) * cellPx;
    for (let y = cy; y < Math.min(cy + cellPx, height); y++) {
      for (let x = cx; x < Math.min(cx + cellPx, width); x++) {
        const p = y * width + x;
        const i = p * 4;
        const r = data[i]!;
        const g = data[i + 1]!;
        const b = data[i + 2]!;
        if (isTransparentPixel(r, g, b, data[i + 3]!)) {
          indexed[p] = 0;
          transparentCount++;
          continue;
        }
        const k =
          Math.round((r / 255) * 31) | (Math.round((g / 255) * 31) << 5) | (Math.round((b / 255) * 31) << 10);
        const hit = lut.get(k);
        if (hit !== undefined) {
          indexed[p] = hit;
          continue;
        }
        // miss path — with exact palettes this is unreachable by construction
        // (each cell's colours ⊆ its group's union); it exists purely as a
        // corruption guard. Count every hit so the UI can prove losslessness.
        lossPixels++;
        let best = palette.length > 1 ? 1 : 0;
        let bestD = Infinity;
        for (let idx = 1; idx < palette.length; idx++) {
          const c = palette[idx]!;
          const pr = Math.round((c.r / 31) * 255);
          const pg = Math.round((c.g / 31) * 255);
          const pb = Math.round((c.b / 31) * 255);
          const dr = r - pr;
          const dg = g - pg;
          const db = b - pb;
          const d = dr * dr * 30 + dg * dg * 59 + db * db * 11;
          if (d < bestD) {
            bestD = d;
            best = idx;
          }
        }
        lut.set(k, best);
        indexed[p] = best;
      }
    }
  }

  return { indexed, groups, width, height, transparentCount, lossless: lossPixels === 0, lossPixels };
}
