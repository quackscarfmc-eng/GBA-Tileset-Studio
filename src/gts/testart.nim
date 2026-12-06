## Procedural test-art tilesheet — internal fixture used only by the
## self-test suite (a port of the reference engine's demo art). 19
## hand-designed 8×8 subtile motifs are composed 2×2 (flips allowed) into
## 32 blocks (8 columns × 4 rows). Palette and emerald/amber vibe unchanged.
import std/[math]
import types, sheet

type Rng = object
  s: uint32

proc mulberry32(seed: uint32): Rng =
  Rng(s: seed)

proc next(r: var Rng): float64 =
  ## mulberry32 — bit-exact with the JS implementation (wrapping u32 ops).
  r.s += 0x6d2b79f5'u32
  var t = r.s
  t = (t xor (t shr 15)) * (t or 1'u32)          # imul(t ^ t>>>15, t|1)
  t = t xor (t + ((t xor (t shr 7)) * (t or 61'u32)))
  float64(t xor (t shr 14)) / 4294967296.0

const TestPalette*: seq[GbaColor] = @[
  GbaColor(r: 31, g: 0, b: 31),  # 0 transparent (magenta)
  GbaColor(r: 3, g: 4, b: 5),    # 1 outline
  GbaColor(r: 3, g: 12, b: 7),   # 2 grass dark
  GbaColor(r: 6, g: 18, b: 10),  # 3 grass mid
  GbaColor(r: 10, g: 23, b: 14), # 4 grass light
  GbaColor(r: 18, g: 27, b: 19), # 5 grass pale
  GbaColor(r: 9, g: 6, b: 3),    # 6 soil dark
  GbaColor(r: 15, g: 11, b: 5),  # 7 soil mid
  GbaColor(r: 21, g: 16, b: 9),  # 8 soil light
  GbaColor(r: 2, g: 7, b: 14),   # 9 water dark
  GbaColor(r: 4, g: 12, b: 21),  # 10 water mid
  GbaColor(r: 9, g: 19, b: 27),  # 11 water light
  GbaColor(r: 8, g: 8, b: 10),   # 12 rock dark
  GbaColor(r: 14, g: 14, b: 16), # 13 rock mid
  GbaColor(r: 21, g: 21, b: 23), # 14 rock light
  GbaColor(r: 29, g: 29, b: 27), # 15 white
]

type SubtileFn = proc(x, y: int, rnd: var Rng): int

proc fBlank(x, y: int, rnd: var Rng): int = 0

proc fGrass(x, y: int, rnd: var Rng): int =
  # NOTE: the TS original draws a FRESH random per comparison
  if rnd.next() > 0.93: 5
  elif rnd.next() > 0.82: 4
  else: 3

proc fTufts(x, y: int, rnd: var Rng): int =
  let base = if rnd.next() > 0.9: 4 else: 3
  var tuft = base
  if y == 3 and (x == 1 or x == 2): tuft = 2
  elif y == 4 and x == 2: tuft = 2
  var tuft2 = tuft
  if y == 6 and (x == 5 or x == 6): tuft2 = 2
  else: tuft2 = tuft
  tuft2

proc fFlowers(x, y: int, rnd: var Rng): int =
  let base = if rnd.next() > 0.9: 4 else: 3
  if (x == 2 and y == 2) or (x == 6 and y == 5): return 15
  if (x == 2 and y == 3) or (x == 6 and y == 6) or (x == 3 and y == 2) or (x == 5 and y == 5):
    return 8
  base

proc fTallGrass(x, y: int, rnd: var Rng): int =
  let up = (y * 2 + x) mod 5 == 0
  if y <= 1:
    return if up: 2 else: (if rnd.next() > 0.8: 4 else: 3)
  if (x + y) mod 3 == 0 or (x + y) mod 4 == 1: return 2
  if rnd.next() > 0.85: 4 else: 3

proc fSoil(x, y: int, rnd: var Rng): int =
  if rnd.next() > 0.9: 6
  elif rnd.next() > 0.78: 8
  else: 7

proc fPebbles(x, y: int, rnd: var Rng): int =
  if (x == 2 and y == 2) or (x == 5 and y == 4) or (x == 3 and y == 6):
    return if rnd.next() > 0.5: 12 else: 13
  if (x == 6 and y == 1) or (x == 1 and y == 5): return 14
  if rnd.next() > 0.88: 6
  elif rnd.next() > 0.7: 8
  else: 7

proc fCanopyTL(x, y: int, rnd: var Rng): int =
  if x == 0 and y == 0: return 0
  if x == 0 and y == 1: return 0
  if x <= 1 and y == 1: return 0
  if x == 0 and y <= 2: return 0
  let edge = (x == 2 and y == 2) or (x == 1 and y == 3) or (x == 2 and y == 1)
  if edge: return 1
  if (x * 3 + y * 5) mod 7 == 0: return 4
  if (x * 5 + y * 3) mod 5 == 0: return 2
  3

proc fCanopyTR(x, y: int, rnd: var Rng): int =
  if x == 7 or (x == 6 and y == 1) or (x >= 5 and y == 0): return 0
  let edge = (x == 5 and y == 1) or (x == 6 and y == 2) or (x == 5 and y == 2)
  if edge: return 1
  if (x * 7 + y * 3) mod 7 == 0: return 4
  if (x * 3 + y * 5) mod 5 == 0: return 2
  3

proc fCanopyBL(x, y: int, rnd: var Rng): int =
  if x == 0 or (x == 1 and y == 7) or (x == 0 and y == 6): return 0
  let edge = (x == 1 and y == 6) or (x == 2 and y == 7) or (x == 1 and y == 5)
  if edge: return 1
  if (x * 5 + y * 7) mod 6 == 0: return 4
  if (x * 7 + y * 5) mod 5 == 0: return 2
  3

proc fCanopyBR(x, y: int, rnd: var Rng): int =
  if x == 7 or (x == 6 and y == 7) or (x == 7 and y == 6): return 0
  let edge = (x == 6 and y == 6) or (x == 5 and y == 7) or (x == 6 and y == 5)
  if edge: return 1
  if (x * 3 + y * 7) mod 6 == 0: return 4
  if (x * 5 + y * 3) mod 5 == 0: return 2
  3

proc fTrunk(x, y: int, rnd: var Rng): int =
  if x < 2 or x > 5: return 0
  if x == 2 or x == 5: return 1
  if (x * 7 + y * 11) mod 9 == 0: return 8
  if (x * 5 + y) mod 6 == 0: return 6
  7

proc fRock(x, y: int, rnd: var Rng): int =
  if x == 0 or x == 7 or y == 0 or y == 7:
    return if y == 7: 2 else: 0
  let dx = x.float64 - 3.5
  let dy = y.float64 - 3.5
  let d = dx * dx + dy * dy * 1.3
  if d > 14: return 2
  if d > 11: return 1
  if x + y < 7: return 14
  if x + y < 10: return 13
  12

proc fWater(x, y: int, rnd: var Rng): int =
  if y == 2 and rnd.next() > 0.4: return 11
  if y == 6 and rnd.next() > 0.6: return 11
  if rnd.next() > 0.9: return 11
  10

proc fWaves(x, y: int, rnd: var Rng): int =
  if y == 3 or y == 4:
    return if (x + y) mod 8 < 3: 11 else: 10
  if y == 6:
    return if x mod 5 == 2: 9 else: 10
  10

proc fWaterEdge(x, y: int, rnd: var Rng): int =
  if y == 0: return if x mod 4 == 1: 8 else: 7
  if y == 1: return if x mod 4 == 3: 7 else: 8
  if y == 2: return 1
  if y == 3: return 11
  if y mod 3 == 0 and x mod 4 == 2: 11 else: 10

proc fPath(x, y: int, rnd: var Rng): int =
  if rnd.next() > 0.91: 6
  elif rnd.next() > 0.8: 7
  else: 8

proc fSign(x, y: int, rnd: var Rng): int =
  let base = if rnd.next() > 0.9: 4 else: 3
  if x >= 1 and x <= 6 and y >= 1 and y <= 4:
    if y == 1 or y == 4 or x == 1 or x == 6: return 6
    return if (x + y) mod 3 == 0: 8 else: 7
  if x >= 3 and x <= 4 and y >= 5 and y <= 6: return 6
  if x >= 3 and x <= 4 and y == 7: return 6
  base

proc fFlowersAlt(x, y: int, rnd: var Rng): int =
  let base = if rnd.next() > 0.9: 4 else: 3
  if (x == 1 and y == 1) or (x == 6 and y == 2): return 11
  if (x == 1 and y == 2) or (x == 6 and y == 3) or (x == 2 and y == 1) or (x == 5 and y == 2):
    return 10
  base

# Legacy motif ids — handy for tests/QA.
const
  dsBlank* = 0
  dsGrass* = 1
  dsTufts* = 2
  dsFlowers* = 3
  dsTallGrass* = 4
  dsSoil* = 5
  dsPebbles* = 6
  dsCanopyTL* = 7
  dsCanopyTR* = 8
  dsCanopyBL* = 9
  dsCanopyBR* = 10
  dsTrunk* = 11
  dsRock* = 12
  dsWater* = 13
  dsWaves* = 14
  dsWaterEdge* = 15
  dsPath* = 16
  dsSign* = 17
  dsFlowersAlt* = 18

const SubtileFns: array[19, SubtileFn] = [
  SubtileFn(fBlank), SubtileFn(fGrass), SubtileFn(fTufts), SubtileFn(fFlowers), SubtileFn(fTallGrass), SubtileFn(fSoil), SubtileFn(fPebbles), SubtileFn(fCanopyTL), SubtileFn(fCanopyTR), SubtileFn(fCanopyBL), SubtileFn(fCanopyBR), SubtileFn(fTrunk), SubtileFn(fRock), SubtileFn(fWater), SubtileFn(fWaves), SubtileFn(fWaterEdge), SubtileFn(fPath), SubtileFn(fSign), SubtileFn(fFlowersAlt),
]

proc subtile*(index: int, hflip = false, vflip = false): seq[uint8] =
  ## Evaluate one 8×8 subtile motif (deterministic), optionally flipped.
  var base = newSeq[uint8](SubtilePx * SubtilePx)
  for i in 0 ..< SubtilePx * SubtilePx:
    var rnd = mulberry32(uint32(1000 + index * 77 + i))
    let fn = if index in 0 ..< SubtileFns.len: SubtileFns[index] else: fBlank
    base[i] = uint8(fn(i mod SubtilePx, i div SubtilePx, rnd))
  flipIndices(base, SubtilePx, hflip, vflip)

type
  Sub = tuple[tile: int, hf: bool, vf: bool]
  BlockSpec = object
    label: string
    behavior: string
    layerType: int
    encounter: bool
    terrain: int
    priority: bool
    bottom: array[4, Sub]
    top: array[4, Sub]
    hasTop: bool

proc s(tile: int, hf = false, vf = false): Sub = (tile, hf, vf)

proc composeLayer(quads: array[4, Sub]): seq[uint8] =
  ## Compose TL,TR,BL,BR subtiles into a 256-entry 16×16 layer (row-major).
  result = blankLayer()
  for q in 0 ..< 4:
    let ox = QuadOffsets[q][0]
    let oy = QuadOffsets[q][1]
    let patch = subtile(quads[q].tile, quads[q].hf, quads[q].vf)
    for y in 0 ..< SubtilePx:
      for x in 0 ..< SubtilePx:
        result[(oy + y) * BlockPx + (ox + x)] = patch[y * SubtilePx + x]

const G = s(dsGrass)

proc spec(label, behavior: string; layerType = 0; encounter = false;
          terrain = 0; priority = false;
          bottom: array[4, Sub]; top: array[4, Sub] = [s(0), s(0), s(0), s(0)];
          hasTop = false): BlockSpec =
  BlockSpec(label: label, behavior: behavior, layerType: layerType,
            encounter: encounter, terrain: terrain, priority: priority,
            bottom: bottom, top: top, hasTop: hasTop)

const Specs: seq[BlockSpec] = @[
  # row 0 — grass & tall grass
  spec("GRASS", "MB_NORMAL", bottom = [G, G, G, G]),
  spec("GRASS_TUFTS", "MB_NORMAL", bottom = [s(dsTufts), G, G, s(dsTufts)]),
  spec("GRASS_FLOWERS", "MB_NORMAL", bottom = [s(dsFlowers), G, G, s(dsFlowersAlt)]),
  spec("GRASS_FLOWERS_ALT", "MB_NORMAL", bottom = [s(dsFlowersAlt, true), G, G, s(dsFlowers, true)]),
  spec("GRASS_TUFTS_DENSE", "MB_NORMAL", bottom = [s(dsTufts), s(dsTufts), s(dsTufts), s(dsTufts)]),
  spec("TALL_GRASS", "MB_TALL_GRASS", encounter = true, terrain = 1, bottom = [s(dsTallGrass), s(dsTallGrass), s(dsTallGrass), s(dsTallGrass)]),
  spec("TALL_GRASS_EDGE_N", "MB_TALL_GRASS", encounter = true, terrain = 1, bottom = [s(dsTallGrass), s(dsTallGrass), G, G]),
  spec("TALL_GRASS_EDGE_S", "MB_TALL_GRASS", encounter = true, terrain = 1, bottom = [G, G, s(dsTallGrass), s(dsTallGrass)]),
  # row 1 — path & soil
  spec("PATH", "MB_NORMAL", bottom = [s(dsPath), s(dsPath), s(dsPath), s(dsPath)]),
  spec("PATH_EDGE_N", "MB_NORMAL", bottom = [G, G, s(dsPath), s(dsPath)]),
  spec("PATH_EDGE_S", "MB_NORMAL", bottom = [s(dsPath), s(dsPath), G, G]),
  spec("PATH_EDGE_W", "MB_NORMAL", bottom = [G, s(dsPath), G, s(dsPath)]),
  spec("PATH_EDGE_E", "MB_NORMAL", bottom = [s(dsPath), G, s(dsPath), G]),
  spec("PATH_CORNER_NW", "MB_NORMAL", bottom = [G, G, G, s(dsPath)]),
  spec("SOIL", "MB_NORMAL", bottom = [s(dsSoil), s(dsSoil), s(dsSoil), s(dsSoil)]),
  spec("SOIL_PEBBLES", "MB_NORMAL", bottom = [s(dsPebbles), s(dsSoil), s(dsSoil), s(dsPebbles)]),
  # row 2 — water
  spec("WATER", "MB_POND_WATER", bottom = [s(dsWater), s(dsWater), s(dsWater), s(dsWater)]),
  spec("WATER_ANIM_A", "MB_POND_WATER", bottom = [s(dsWaves), s(dsWater), s(dsWater), s(dsWaves)]),
  spec("WATER_ANIM_B", "MB_POND_WATER", bottom = [s(dsWater), s(dsWaves), s(dsWaves), s(dsWater)]),
  spec("SHORE_TOP", "MB_POND_WATER", bottom = [s(dsWaterEdge), s(dsWaterEdge), s(dsWater), s(dsWater)]),
  spec("SHORE_TOP_ANIM", "MB_POND_WATER", bottom = [s(dsWaterEdge), s(dsWaterEdge), s(dsWaves), s(dsWater)]),
  spec("SHORE_BOTTOM", "MB_POND_WATER", bottom = [s(dsWater), s(dsWater), s(dsWaterEdge, false, true), s(dsWaterEdge, false, true)]),
  spec("PUDDLE", "MB_PUDDLE", bottom = [s(dsSoil), s(dsWaves), s(dsWater), s(dsSoil)]),
  spec("WATER_CALM", "MB_POND_WATER", bottom = [s(dsWater, false, true), s(dsWater), s(dsWater, true), s(dsWater, false, true)]),
  # row 3 — trees, sign, rock, ledges
  spec("TREE", "MB_IMPASSABLE_NORTH", layerType = 2, priority = true,
       bottom = [s(dsTrunk), s(dsTrunk), s(dsTrunk), s(dsTrunk)],
       top = [s(dsCanopyTL), s(dsCanopyTR), s(dsCanopyBL), s(dsCanopyBR)], hasTop = true),
  spec("TREE_CANOPY", "MB_NORMAL", layerType = 2,
       bottom = [G, G, G, G],
       top = [s(dsCanopyTL), s(dsCanopyTR), s(dsCanopyBL), s(dsCanopyBR)], hasTop = true),
  spec("TREE_EDGE_W", "MB_IMPASSABLE_WEST", layerType = 2,
       bottom = [G, G, G, G],
       top = [s(dsCanopyTL), s(dsBlank), s(dsCanopyBL), s(dsBlank)], hasTop = true),
  spec("TREE_EDGE_E", "MB_IMPASSABLE_EAST", layerType = 2,
       bottom = [G, G, G, G],
       top = [s(dsBlank), s(dsCanopyTR), s(dsBlank), s(dsCanopyBR)], hasTop = true),
  spec("SIGN", "MB_SIGNPOST", layerType = 1,
       bottom = [G, G, G, G],
       top = [s(dsSign), s(dsBlank), s(dsBlank), s(dsBlank)], hasTop = true),
  spec("ROCK", "MB_IMPASSABLE_NORTH", layerType = 2,
       bottom = [G, G, G, G],
       top = [s(dsRock), s(dsRock), s(dsRock), s(dsRock)], hasTop = true),
  spec("LEDGE_S", "MB_JUMP_SOUTH", bottom = [G, G, s(dsSoil), s(dsSoil)]),
  spec("LEDGE_S_ROCKY", "MB_JUMP_SOUTH", bottom = [G, G, s(dsPebbles), s(dsSoil)]),
]

proc buildTestSheet*(): Tilesheet =
  ## 8 columns × 4 rows = 32 blocks of hand-composed 16×16 test art.
  var blocks = newSeq[Block](Specs.len)
  for id, sp in Specs:
    var b = newBlankBlock(id)
    b.label = sp.label
    b.behavior = sp.behavior
    b.layerType = sp.layerType
    b.encounter = sp.encounter
    b.terrain = sp.terrain
    b.priority = sp.priority
    b.bottom = composeLayer(sp.bottom)
    b.top = if sp.hasTop: composeLayer(sp.top) else: blankLayer()
    blocks[id] = b
  result = Tilesheet(
    name: "test_art",
    columns: BlockColumns,
    rows: rowsFor(blocks.len, BlockColumns),
    palette: TestPalette,
    blocks: blocks,
  )
