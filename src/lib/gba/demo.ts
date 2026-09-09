// Procedural demo tilesheet so the studio is usable (and QA-able) instantly.
// 16×16 block model: the 19 hand-designed 8×8 subtile motifs from the legacy
// demo are composed 2×2 (flips allowed) into 32 blocks (8 columns × 4 rows).
// Palette and art vibe (emerald/amber) are unchanged from the 8×8 demo.
import { flipIndices } from './render';
import {
  BLOCK_COLUMNS,
  BLOCK_PX,
  QUAD_OFFSETS,
  SUBTILE_PX,
  type Block,
  type GbaColor,
  type Tilesheet,
} from './types';

function mulberry(seed: number): () => number {
  let s = seed >>> 0;
  return () => {
    s = (s + 0x6d2b79f5) >>> 0;
    let t = s;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const P = (r: number, g: number, b: number): GbaColor => ({ r, g, b });

export const DEMO_PALETTE: GbaColor[] = [
  P(31, 0, 31), // 0 transparent (magenta)
  P(3, 4, 5), //    1 outline
  P(3, 12, 7), //   2 grass dark
  P(6, 18, 10), //  3 grass mid
  P(10, 23, 14), // 4 grass light
  P(18, 27, 19), // 5 grass pale
  P(9, 6, 3), //    6 soil dark
  P(15, 11, 5), //  7 soil mid
  P(21, 16, 9), //  8 soil light
  P(2, 7, 14), //   9 water dark
  P(4, 12, 21), // 10 water mid
  P(9, 19, 27), // 11 water light
  P(8, 8, 10), //  12 rock dark
  P(14, 14, 16), // 13 rock mid
  P(21, 21, 23), // 14 rock light
  P(29, 29, 27), // 15 white
];

const T = (fn: (x: number, y: number, rnd: () => number) => number, seed: number): number[] =>
  Array.from({ length: 64 }, (_, i) => fn(i % 8, (i / 8) | 0, mulberry(seed + i)));

// Legacy 8×8 subtile motif generators (composed into blocks below).
const SUBTILE_FNS: Array<(x: number, y: number, rnd: () => number) => number> = [
  () => 0, // 0 blank transparent
  (_x, _y, rnd) => (rnd() > 0.93 ? 5 : rnd() > 0.82 ? 4 : 3), // 1 grass
  (x, y, rnd) => {
    const base = rnd() > 0.9 ? 4 : 3;
    const tuft = y === 3 && (x === 1 || x === 2) ? 2 : y === 4 && x === 2 ? 2 : base;
    const tuft2 = y === 6 && (x === 5 || x === 6) ? 2 : tuft;
    return tuft2;
  },
  (x, y, rnd) => {
    const base = rnd() > 0.9 ? 4 : 3;
    if ((x === 2 && y === 2) || (x === 6 && y === 5)) return 15;
    if ((x === 2 && y === 3) || (x === 6 && y === 6) || (x === 3 && y === 2) || (x === 5 && y === 5))
      return 8;
    return base;
  },
  (x, y, rnd) => {
    // tall grass blades
    const up = (y * 2 + x) % 5 === 0;
    if (y <= 1) return up ? 2 : rnd() > 0.8 ? 4 : 3;
    if ((x + y) % 3 === 0 || (x + y) % 4 === 1) return 2;
    return rnd() > 0.85 ? 4 : 3;
  },
  (_x, _y, rnd) => (rnd() > 0.9 ? 6 : rnd() > 0.78 ? 8 : 7), // 5 soil
  (x, y, rnd) => {
    if ((x === 2 && y === 2) || (x === 5 && y === 4) || (x === 3 && y === 6)) return rnd() > 0.5 ? 12 : 13;
    if ((x === 6 && y === 1) || (x === 1 && y === 5)) return 14;
    return rnd() > 0.88 ? 6 : rnd() > 0.7 ? 8 : 7;
  },
  // 7 canopyTL: dark mass + light leaf specks, rounded outer corner (top-left)
  (x, y) => {
    if (x === 0 && y === 0) return 0;
    if (x === 0 && y === 1) return y === 1 ? 0 : 0;
    if (x <= 1 && y === 1) return 0;
    if (x === 0 && y <= 2) return 0;
    const edge = x === 2 && y === 2 ? 1 : x === 1 && y === 3 ? 1 : x === 2 && y === 1 ? 1 : 0;
    if (edge) return 1;
    if ((x * 3 + y * 5) % 7 === 0) return 4;
    if ((x * 5 + y * 3) % 5 === 0) return 2;
    return 3;
  },
  // 8 canopyTR (mirror corner top-right)
  (x, y) => {
    if (x === 7 || (x === 6 && y === 1) || (x >= 5 && y === 0)) return 0;
    const edge = (x === 5 && y === 1) || (x === 6 && y === 2) || (x === 5 && y === 2) ? 1 : 0;
    if (edge) return 1;
    if ((x * 7 + y * 3) % 7 === 0) return 4;
    if ((x * 3 + y * 5) % 5 === 0) return 2;
    return 3;
  },
  // 9 canopyBL (bottom-left corner)
  (x, y) => {
    if (x === 0 || (x === 1 && y === 7) || (x === 0 && y === 6)) return 0;
    const edge = (x === 1 && y === 6) || (x === 2 && y === 7) || (x === 1 && y === 5) ? 1 : 0;
    if (edge) return 1;
    if ((x * 5 + y * 7) % 6 === 0) return 4;
    if ((x * 7 + y * 5) % 5 === 0) return 2;
    return 3;
  },
  // 10 canopyBR (bottom-right corner)
  (x, y) => {
    if (x === 7 || (x === 6 && y === 7) || (x === 7 && y === 6)) return 0;
    const edge = (x === 6 && y === 6) || (x === 5 && y === 7) || (x === 6 && y === 5) ? 1 : 0;
    if (edge) return 1;
    if ((x * 3 + y * 7) % 6 === 0) return 4;
    if ((x * 5 + y * 3) % 5 === 0) return 2;
    return 3;
  },
  // 11 trunk
  (x, y) => {
    if (x < 2 || x > 5) return 0;
    if (x === 2 || x === 5) return 1;
    if ((x * 7 + y * 11) % 9 === 0) return 8;
    if ((x * 5 + y) % 6 === 0) return 6;
    return 7;
  },
  // 12 rock boulder
  (x, y) => {
    if (x === 0 || x === 7 || y === 0 || y === 7) return y === 7 ? 2 : 0;
    const dx = x - 3.5;
    const dy = y - 3.5;
    const d = dx * dx + dy * dy * 1.3;
    if (d > 14) return 2;
    if (d > 11) return 1;
    if (x + y < 7) return 14;
    if (x + y < 10) return 13;
    return 12;
  },
  (_x, y, rnd) => (y === 2 && rnd() > 0.4 ? 11 : y === 6 && rnd() > 0.6 ? 11 : rnd() > 0.9 ? 11 : 10), // 13 water
  (x, y) => {
    if (y === 3 || y === 4) return (x + y) % 8 < 3 ? 11 : 10;
    if (y === 6) return x % 5 === 2 ? 9 : 10;
    return 10;
  },
  // 15 waterEdge: shore at top
  (x, y) => {
    if (y === 0) return x % 4 === 1 ? 8 : 7;
    if (y === 1) return x % 4 === 3 ? 7 : 8;
    if (y === 2) return 1;
    if (y === 3) return 11;
    return y % 3 === 0 && x % 4 === 2 ? 11 : 10;
  },
  (_x, _y, rnd) => (rnd() > 0.91 ? 6 : rnd() > 0.8 ? 7 : 8), // 16 path
  // 17 signpost on grass
  (x, y, rnd) => {
    const base = rnd() > 0.9 ? 4 : 3;
    if (x >= 1 && x <= 6 && y >= 1 && y <= 4) {
      if (y === 1 || y === 4 || x === 1 || x === 6) return 6;
      return (x + y) % 3 === 0 ? 8 : 7;
    }
    if (x >= 3 && x <= 4 && y >= 5 && y <= 6) return 6;
    if (x >= 3 && x <= 4 && y === 7) return 6;
    return base;
  },
  (x, y, rnd) => {
    const base = rnd() > 0.9 ? 4 : 3;
    if ((x === 1 && y === 1) || (x === 6 && y === 2)) return 11;
    if ((x === 1 && y === 2) || (x === 6 && y === 3) || (x === 2 && y === 1) || (x === 5 && y === 2))
      return 10;
    return base;
  },
];

/** Legacy motif ids (indices into SUBTILE_FNS) — handy for tests/QA. */
export const DEMO_SUBTILE = {
  blank: 0,
  grass: 1,
  tufts: 2,
  flowers: 3,
  tallgrass: 4,
  soil: 5,
  pebbles: 6,
  canopyTL: 7,
  canopyTR: 8,
  canopyBL: 9,
  canopyBR: 10,
  trunk: 11,
  rock: 12,
  water: 13,
  waves: 14,
  waterEdge: 15,
  path: 16,
  sign: 17,
  flowersAlt: 18,
} as const;

/** Evaluate one 8×8 subtile motif (cached), optionally flipped. */
const subtileCache = new Map<number, number[]>();
function subtile(index: number, hflip = false, vflip = false): number[] {
  let base = subtileCache.get(index);
  if (!base) {
    const fn = SUBTILE_FNS[index] ?? (() => 0);
    base = T(fn, 1000 + index * 77);
    subtileCache.set(index, base);
  }
  return flipIndices(base, 64, hflip, vflip);
}

/** One subtile spec inside a block quadrant: [motifId, hflip?, vflip?]. */
type Sub = readonly [tile: number, hflip?: boolean, vflip?: boolean];

/** Compose TL,TR,BL,BR subtiles into a 256-entry 16×16 layer (row-major). */
function composeLayer(...quads: readonly Sub[]): number[] {
  const out = new Array<number>(BLOCK_PX * BLOCK_PX).fill(0);
  quads.forEach(([t, hf, vf], q) => {
    const [ox, oy] = QUAD_OFFSETS[q];
    const patch = subtile(t, hf ?? false, vf ?? false);
    for (let y = 0; y < SUBTILE_PX; y++) {
      for (let x = 0; x < SUBTILE_PX; x++) {
        out[(oy + y) * BLOCK_PX + (ox + x)] = patch[y * SUBTILE_PX + x] ?? 0;
      }
    }
  });
  return out;
}

interface BlockSpec {
  label: string;
  behavior: string;
  layerType?: 0 | 1 | 2;
  encounter?: boolean;
  terrain?: number;
  priority?: boolean;
  bottom: readonly Sub[]; // TL,TR,BL,BR
  top?: readonly Sub[]; // TL,TR,BL,BR (defaults to all-transparent)
}

const G: Sub = [DEMO_SUBTILE.grass];

/** The 32 demo blocks, in id order (8 columns × 4 rows). */
const SPECS: BlockSpec[] = [
  // row 0 — grass & tall grass
  { label: 'GRASS', behavior: 'MB_NORMAL', bottom: [G, G, G, G] },
  { label: 'GRASS_TUFTS', behavior: 'MB_NORMAL', bottom: [[2], G, G, [2]] },
  { label: 'GRASS_FLOWERS', behavior: 'MB_NORMAL', bottom: [[3], G, G, [18]] },
  { label: 'GRASS_FLOWERS_ALT', behavior: 'MB_NORMAL', bottom: [[18, true], G, G, [3, true]] },
  { label: 'GRASS_TUFTS_DENSE', behavior: 'MB_NORMAL', bottom: [[2], [2], [2], [2]] },
  { label: 'TALL_GRASS', behavior: 'MB_TALL_GRASS', encounter: true, terrain: 1, bottom: [[4], [4], [4], [4]] },
  { label: 'TALL_GRASS_EDGE_N', behavior: 'MB_TALL_GRASS', encounter: true, terrain: 1, bottom: [[4], [4], G, G] },
  { label: 'TALL_GRASS_EDGE_S', behavior: 'MB_TALL_GRASS', encounter: true, terrain: 1, bottom: [G, G, [4], [4]] },
  // row 1 — path & soil
  { label: 'PATH', behavior: 'MB_NORMAL', bottom: [[16], [16], [16], [16]] },
  { label: 'PATH_EDGE_N', behavior: 'MB_NORMAL', bottom: [G, G, [16], [16]] },
  { label: 'PATH_EDGE_S', behavior: 'MB_NORMAL', bottom: [[16], [16], G, G] },
  { label: 'PATH_EDGE_W', behavior: 'MB_NORMAL', bottom: [G, [16], G, [16]] },
  { label: 'PATH_EDGE_E', behavior: 'MB_NORMAL', bottom: [[16], G, [16], G] },
  { label: 'PATH_CORNER_NW', behavior: 'MB_NORMAL', bottom: [G, G, G, [16]] },
  { label: 'SOIL', behavior: 'MB_NORMAL', bottom: [[5], [5], [5], [5]] },
  { label: 'SOIL_PEBBLES', behavior: 'MB_NORMAL', bottom: [[6], [5], [5], [6]] },
  // row 2 — water
  { label: 'WATER', behavior: 'MB_POND_WATER', bottom: [[13], [13], [13], [13]] },
  { label: 'WATER_ANIM_A', behavior: 'MB_POND_WATER', bottom: [[14], [13], [13], [14]] },
  { label: 'WATER_ANIM_B', behavior: 'MB_POND_WATER', bottom: [[13], [14], [14], [13]] },
  { label: 'SHORE_TOP', behavior: 'MB_POND_WATER', bottom: [[15], [15], [13], [13]] },
  { label: 'SHORE_TOP_ANIM', behavior: 'MB_POND_WATER', bottom: [[15], [15], [14], [13]] },
  { label: 'SHORE_BOTTOM', behavior: 'MB_POND_WATER', bottom: [[13], [13], [15, false, true], [15, false, true]] },
  { label: 'PUDDLE', behavior: 'MB_PUDDLE', bottom: [[5], [14], [13], [5]] },
  { label: 'WATER_CALM', behavior: 'MB_POND_WATER', bottom: [[13, false, true], [13], [13, true], [13, false, true]] },
  // row 3 — trees, sign, rock, ledges
  {
    label: 'TREE',
    behavior: 'MB_IMPASSABLE_NORTH',
    layerType: 2,
    priority: true,
    bottom: [[11], [11], [11], [11]],
    top: [[7], [8], [9], [10]],
  },
  { label: 'TREE_CANOPY', behavior: 'MB_NORMAL', layerType: 2, bottom: [G, G, G, G], top: [[7], [8], [9], [10]] },
  {
    label: 'TREE_EDGE_W',
    behavior: 'MB_IMPASSABLE_WEST',
    layerType: 2,
    bottom: [G, G, G, G],
    top: [[7], [0], [9], [0]],
  },
  {
    label: 'TREE_EDGE_E',
    behavior: 'MB_IMPASSABLE_EAST',
    layerType: 2,
    bottom: [G, G, G, G],
    top: [[0], [8], [0], [10]],
  },
  { label: 'SIGN', behavior: 'MB_SIGNPOST', layerType: 1, bottom: [G, G, G, G], top: [[17], [0], [0], [0]] },
  { label: 'ROCK', behavior: 'MB_IMPASSABLE_NORTH', layerType: 2, bottom: [G, G, G, G], top: [[12], [12], [12], [12]] },
  { label: 'LEDGE_S', behavior: 'MB_JUMP_SOUTH', bottom: [G, G, [5], [5]] },
  { label: 'LEDGE_S_ROCKY', behavior: 'MB_JUMP_SOUTH', bottom: [G, G, [6], [5]] },
];

function buildBlock(spec: BlockSpec, id: number): Block {
  return {
    id,
    label: spec.label,
    behavior: spec.behavior,
    layerType: spec.layerType ?? 0,
    encounter: spec.encounter ?? false,
    terrain: spec.terrain ?? 0,
    priority: spec.priority ?? false,
    background: false,
    bottom: composeLayer(...spec.bottom),
    top: spec.top ? composeLayer(...spec.top) : new Array<number>(BLOCK_PX * BLOCK_PX).fill(0),
  };
}

/** 8 columns × 4 rows = 32 blocks of hand-composed 16×16 demo art. */
export function buildDemoSheet(): Tilesheet {
  const blocks = SPECS.map((spec, id) => buildBlock(spec, id));
  return {
    name: 'demo_outdoor',
    columns: BLOCK_COLUMNS,
    rows: Math.ceil(blocks.length / BLOCK_COLUMNS),
    palette: DEMO_PALETTE.map((c) => ({ ...c })),
    blocks,
  };
}

/** A fresh all-transparent 16×16 block with sequential id. */
export function newBlankBlock(id: number): Block {
  return {
    id,
    label: `BLOCK_${id}`,
    behavior: 'MB_NORMAL',
    layerType: 0,
    encounter: false,
    terrain: 0,
    priority: false,
    background: false,
    bottom: new Array<number>(BLOCK_PX * BLOCK_PX).fill(0),
    top: new Array<number>(BLOCK_PX * BLOCK_PX).fill(0),
  };
}
