## Prefab library — reusable multi-metatile structures (2x2 trees, 3x2 houses…).
## Port of `src/lib/gba/prefabs.ts`.
##
## Prefabs are captured from a source tilesheet and live in a global library
## (persisted across sessions, shared between projects). Pixels are stored as
## palette indices RELATIVE to `palette` (the source palette snapshot), so a
## prefab stamps faithfully into any project: on insert every source colour is
## mapped to the target sheet's palette (exact 15-bit match, else nearest
## deltaE00).
##
## Projects embed their prefabs verbatim (see project.nim); on export the
## studio writes a `prefabs.json` documenting how prefabs map to metatile ids
## (see exporter.nim).
import std/[json, os, strutils, times, tables]
import types, color, ciede, image, quantize, rescale

type
  PrefabLayerPair* = object
    ## One prefab cell: both 16x16 index layers.
    bottom*: seq[uint8]
    top*: seq[uint8]

  Prefab* = object
    ## A captured multi-metatile structure.
    id*: string
    name*: string
    cols*: int          ## width in metatiles (16x16 blocks)
    rows*: int          ## height in metatiles
    blocks*: seq[PrefabLayerPair]  ## cols*rows entries, row-major
    palette*: seq[GbaColor]        ## 16 entries the indices refer to
    createdAt*: int64  ## JS Date.now() milliseconds
    source*: string     ## source tilesheet/image (informational; "" = absent)

var gPrefabIdCounter = 0'u32  # disambiguates two ids born in the same ms

proc createPrefabId*(): string =
  ## `crypto.randomUUID()`-shaped id (v4). Random hex, same 8-4-4-4-12 shape.
  inc gPrefabIdCounter
  var rng = uint32(getTime().toUnixFloat() * 1000.0) xor
            (gPrefabIdCounter * 0x85EBCA6Bu32) xor
            uint32(cast[uint](addr result) and 0xFFFFFu) xor 0x9E3779B9'u32
  proc hex(n: int): string =
    for i in 0 ..< n:
      rng = rng * 1103515245'u32 + 12345'u32
      result.add "0123456789abcdef"[(rng shr 17) and 0xF]
  result = hex(8) & "-" & hex(4) & "-4" & hex(3) & "-8" & hex(3) & "-" & hex(12)

proc prefabFromBlocks*(name: string, cols: int, blocks: openArray[Block],
                       palette: openArray[GbaColor], source = ""): Prefab =
  ## Build a prefab from whole Block objects (deep-copies layers, drops
  ## attributes). Mirrors prefabFromBlocks of prefabs.ts.
  result = Prefab(
    id: createPrefabId(),
    name: name,
    cols: cols,
    rows: max(1, ceilDiv(max(blocks.len, 1), max(1, cols))),
    palette: @palette,
    createdAt: getTime().toUnixFloat().int64 * 1000,
    source: source,
  )
  for b in blocks:
    result.blocks.add PrefabLayerPair(bottom: b.bottom, top: b.top)

proc mapLayerToPalette*(layer: openArray[uint8],
                        sourcePalette, targetPalette: openArray[GbaColor]): seq[uint8] =
  ## Map one source layer onto a target palette: exact 15-bit match wins,
  ## nearest deltaE00 otherwise, index 0 stays transparent. Bit-exact port of
  ## mapLayerToPalette (prefabs.ts) — including the exact-first target-side
  ## lookup and the lazy 16-entry source-index LUT.
  # exact 15-bit lookup target-side
  var exact = initTable[int, int]()
  for i, c in targetPalette:
    let k = bgr15(c)
    if not exact.hasKey(k): exact[k] = i
  # per source-index LUT (16 entries — computed lazily)
  var lut = newSeq[int8](16)
  for i in 0 ..< 16: lut[i] = -1
  result = newSeq[uint8](layer.len)
  for i in 0 ..< layer.len:
    let idx = int(layer[i])
    if idx == 0:
      result[i] = 0
      continue
    var mapped = int(lut[min(idx, 15)])
    if mapped < 0:
      let color = if idx < sourcePalette.len: sourcePalette[idx] else: TransparentColor
      if exact.hasKey(bgr15(color)):
        mapped = exact[bgr15(color)]
      else:
        mapped = 1
        var best = Inf
        for j in 1 ..< targetPalette.len:
          let t = targetPalette[j]
          let d = gbaDeltaE(color, t)
          if d < best:
            best = d
            mapped = j
      lut[min(idx, 15)] = int8(mapped)
    result[i] = uint8(mapped)

proc safePrefabName*(name: string): string =
  ## `<NAME>` label-safe form: uppercase, non-[A-Z0-9_]+ runs -> single '_',
  ## trimmed; 'PREFAB' when nothing survives. Mirrors the TS regex chain
  ## `name.toUpperCase().replace(/[^A-Z0-9_]+/g, '_').replace(/^_+|_+$/g, '')`.
  var outp = newStringOfCap(name.len)
  var lastUnderscore = false
  for ch in name.toUpperAscii():
    if ch in {'A'..'Z', '0'..'9', '_'}:
      outp.add ch
      lastUnderscore = ch == '_'
    else:
      if not lastUnderscore:
        outp.add '_'
        lastUnderscore = true
  result = outp.strip(chars = {'_'})
  if result.len == 0: result = "PREFAB"

type
  PrefabStampPlan* = object
    ## Insertion plan: mapped layers + generated labels for one stamp.
    blocks*: seq[PrefabLayerPair]
    labels*: seq[string]

proc planPrefabStamp*(prefab: Prefab, targetPalette: openArray[GbaColor]): PrefabStampPlan =
  ## Prepare a prefab for stamping into a sheet whose palette is
  ## `targetPalette`. Empty target labels get `<NAME>_<ROW>_<COL>` so exports
  ## identify prefab structures (Porymap shows them as labeled metatiles).
  let safeName = safePrefabName(prefab.name)
  for pair in prefab.blocks:
    result.blocks.add PrefabLayerPair(
      bottom: mapLayerToPalette(pair.bottom, prefab.palette, targetPalette),
      top: mapLayerToPalette(pair.top, prefab.palette, targetPalette),
    )
  for i in 0 ..< prefab.blocks.len:
    let row = i div prefab.cols + 1
    let col = i mod prefab.cols + 1
    result.labels.add safeName & "_" & $row & "_" & $col

# ------------------------------------------------------------------
# JSON (project embedding — format matches project.ts parsePrefabs exactly)
# ------------------------------------------------------------------

proc prefabToJson*(p: Prefab): JsonNode =
  ## Full Prefab object; field order matches the TS constructor so serialized
  ## projects stay byte-compatible with the web app (JSON.stringify order:
  ## id, name, cols, rows, blocks, palette, createdAt, [source]).
  result = newJObject()
  result["id"] = %p.id
  result["name"] = %p.name
  result["cols"] = %p.cols
  result["rows"] = %p.rows
  var blocks = newJArray()
  for pair in p.blocks:
    var bottom = newJArray()
    for v in pair.bottom: bottom.add %int(v)
    var top = newJArray()
    for v in pair.top: top.add %int(v)
    blocks.add %*{"bottom": bottom, "top": top}
  result["blocks"] = blocks
  var pal = newJArray()
  for c in p.palette:
    pal.add %*{"r": c.r, "g": c.g, "b": c.b}
  result["palette"] = pal
  result["createdAt"] = %p.createdAt.int
  if p.source.len > 0:
    result["source"] = %p.source

proc parsePrefabs*(raw: JsonNode): seq[Prefab] =
  ## Port of parsePrefabs (project.ts): corrupt prefabs are SKIPPED rather
  ## than failing the whole project; layer indices are masked & 15 exactly
  ## like the TypeScript parser.
  if raw.isNil: return
  if raw.kind != JArray: return
  for pi in 0 ..< raw.len:
    let o = if raw[pi].kind == JObject: raw[pi] else: newJObject()
    let cols = o{"cols"}
    let rows = o{"rows"}
    let blocksRaw = o{"blocks"}
    let palette = o{"palette"}
    if cols.isNil or cols.kind != JInt or rows.isNil or rows.kind != JInt or
        cols.getInt() < 1 or rows.getInt() < 1 or
        blocksRaw.isNil or blocksRaw.kind != JArray or
        blocksRaw.len != cols.getInt() * rows.getInt() or
        palette.isNil or palette.kind != JArray or palette.len != 16:
      continue # skip corrupt prefabs rather than fail the whole project
    var blocks = newSeq[PrefabLayerPair]()
    var ok = true
    for pair in blocksRaw:
      let b = if pair.kind == JObject: pair else: newJObject()
      var pb = PrefabLayerPair(bottom: newSeq[uint8](), top: newSeq[uint8]())
      if b{"bottom"}.kind == JArray:
        for v in b["bottom"]:
          if v.kind == JInt: pb.bottom.add uint8(v.getInt() and 15) else: pb.bottom.add 0'u8
      if b{"top"}.kind == JArray:
        for v in b["top"]:
          if v.kind == JInt: pb.top.add uint8(v.getInt() and 15) else: pb.top.add 0'u8
      if pb.bottom.len != LayerPixels or pb.top.len != LayerPixels:
        ok = false
        break
      blocks.add pb
    if not ok: continue
    var pal = newSeq[GbaColor](16)
    var palOk = true
    for ci in 0 ..< 16:
      let c = palette[ci]
      let r = c{"r"}; let g = c{"g"}; let b = c{"b"}
      if r.isNil or g.isNil or b.isNil or r.kind != JInt or g.kind != JInt or
          b.kind != JInt or r.getInt() < 0 or r.getInt() > 31 or
          g.getInt() < 0 or g.getInt() > 31 or b.getInt() < 0 or b.getInt() > 31:
        palOk = false
        break
      pal[ci] = GbaColor(r: r.getInt(), g: g.getInt(), b: b.getInt())
    if not palOk: continue
    # optional fields: `n{"key"}` returns nil for missing keys — nil-check
    # BEFORE .kind / .getStr (a nil JsonNode deref would crash)
    let idField = o{"id"}
    let nameField = o{"name"}
    let createdField = o{"createdAt"}
    let sourceField = o{"source"}
    var p = Prefab(
      id: if not idField.isNil and idField.kind == JString and idField.getStr().len > 0:
            idField.getStr()
          else: "p_" & $pi,
      name: if not nameField.isNil and nameField.kind == JString and nameField.getStr().len > 0:
              nameField.getStr()
            else: "Prefab",
      cols: cols.getInt(),
      rows: rows.getInt(),
      blocks: blocks,
      palette: pal,
      createdAt: if not createdField.isNil and createdField.kind == JInt:
                   createdField.getInt().int64
                 else: getTime().toUnixFloat().int64 * 1000,
    )
    if not sourceField.isNil and sourceField.kind == JString:
      p.source = sourceField.getStr()
    result.add p

# ------------------------------------------------------------------
# Global library file (native port: ~/.local/share/gba-tileset-studio/prefabs.json)
# ------------------------------------------------------------------

proc prefabLibraryPath*(): string =
  getHomeDir() / ".local" / "share" / "gba-tileset-studio" / "prefabs.json"

proc savePrefabLibrary*(path: string, prefabs: openArray[Prefab]) =
  ## Write the whole library. Newest first is the convention the TS store
  ## keeps (add prepends); preserve the order we are given.
  try:
    createDir(path.parentDir())
    var arr = newJArray()
    for p in prefabs: arr.add prefabToJson(p)
    writeFile(path, $ %*{"version": 1, "prefabs": arr})
  except CatchableError:
    discard # the library must never take the app down

proc loadPrefabLibrary*(path: string): seq[Prefab] =
  ## Read the library; missing/corrupt file -> empty (never fatal).
  try:
    if not fileExists(path): return
    let j = parseFile(path)
    result = parsePrefabs(j{"prefabs"})
  except CatchableError:
    discard

proc mergeIntoLibrary*(existing: var seq[Prefab], incoming: openArray[Prefab]): int =
  ## Merge project-embedded prefabs by id; returns how many new ones were
  ## added (mirrors mergeFromProject of the zustand store: fresh entries are
  ## prepended, existing ids keep the library copy).
  for p in incoming:
    var found = false
    for e in existing:
      if e.id == p.id:
        found = true
        break
    if not found:
      existing.insert(p, 0)
      inc result

# ------------------------------------------------------------------
# capture pipeline (port of src/lib/gba/prefab-capture.ts)
# ------------------------------------------------------------------

type
  CapturedPrefab* = object
    ## Result of capturing a source region: block-like bottom layers + the
    ## region's own dedicated 16-colour palette.
    blocks*: seq[PrefabLayerPair]
    palette*: seq[GbaColor]   ## 16 entries (index 0 = transparent slot)
    cols*: int
    rows*: int

proc capturePrefabFromImage*(img: RgbaImage,
                             sel: tuple[x, y, w, h: int],
                             cell: int,
                             resample: ResizeMethod): CapturedPrefab =
  ## Capture a prefab from a source image (steps 1-4 of the import dialog's
  ## savePrefabFromSelection, ported verbatim):
  ## 1) crop the selected region straight out of the decoded source pixels
  ## 2) same resize the import will apply (source cells -> 16px metatiles)
  ## 3) quantize the region now: dedicated 16-colour palette + index map
  ## 4) slice the indexed map into 16x16 metatile cells
  ## `sel` is the CLAMPED pixel rect in source-image coordinates; `cell` is
  ## the source cell size and `resample` the method shared with the import.
  let (sx, sy, sw, sh) = (sel.x, sel.y, sel.w, sel.h)
  # 1) crop the region straight out of the decoded source pixels
  var cropped = RgbaImage(width: sw, height: sh, data: newString(sw * sh * 4))
  for y in 0 ..< sh:
    let fromPx = (sy + y) * img.width + sx
    for i in 0 ..< sw * 4:
      cropped.data[y * sw * 4 + i] = img.data[fromPx * 4 + i]
  # 2) same resize the import will apply (source cells -> 16px metatiles)
  var work = cropped
  if cell != BlockPx:
    work = resizeCells(cropped, cell, BlockPx, resample)
  # 3) the import quantizes at confirm time — prefab capture quantizes its
  #    own region now: dedicated 16-colour palette + index map
  let q = quantizeToGba(work, QuantizeOptions(reserveTransparent: true))
  # 4) slice the indexed map into 16x16 metatile cells
  let cols = max(1, int(float64(work.width) / float64(BlockPx) + 0.5))
  let rows = max(1, int(float64(work.height) / float64(BlockPx) + 0.5))
  for i in 0 ..< cols * rows:
    let bx = (i mod cols) * BlockPx
    let by = (i div cols) * BlockPx
    var pair = PrefabLayerPair(bottom: newSeq[uint8](LayerPixels),
                               top: newSeq[uint8](LayerPixels))
    for y in 0 ..< BlockPx:
      for x in 0 ..< BlockPx:
        let px = (by + y) * work.width + (bx + x)
        pair.bottom[y * BlockPx + x] =
          if px < q.indexed.len: q.indexed[px] else: 0'u8
    result.blocks.add pair
  result.palette = q.palette
  result.cols = cols
  result.rows = rows

proc nextPrefabName*(count: int): string =
  ## Suggested name for the next captured prefab (`prefab_N`).
  "prefab_" & $(count + 1)

proc prefabFromCaptured*(name: string, cap: CapturedPrefab, source = ""): Prefab =
  ## Build a library-ready Prefab from a capture (store `savePrefab` helper:
  ## build + register in one step; the caller prepends it to the library).
  var blocks = newSeq[Block]()
  for i in 0 ..< cap.blocks.len:
    var b = newBlankBlock(i)
    b.bottom = cap.blocks[i].bottom
    b.top = cap.blocks[i].top
    blocks.add b
  prefabFromBlocks(name, cap.cols, blocks, cap.palette, source)
