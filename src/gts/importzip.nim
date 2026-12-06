## Porymap ZIP import — the inverse of exporter.nim (round-trip).
## Port of `src/lib/gba/import-zip.ts`.
##
## Path 1 — `studio_meta.json` v2 (written by our own exporter): validated and
##          restored verbatim, pixel-perfect (embeds the full Tilesheet,
##          including colour groups and per-block palette slots).
## Path 2 — `studio_meta.json` v1 (legacy 8x8 sheet + metatiles[]): converted —
##          each old metatile becomes a Block whose layers are assembled from
##          the four referenced 8x8 tiles (flips applied via flipIndices).
## Path 3 — raw Porymap files: tiles.png (must be 128px wide -> 16 subtile
##          columns) + palettes.json + metatiles.bin + metatile_attributes.bin
##          (+ optional metatile_labels.json) are decoded and bit-unpacked
##          exactly per exporter.nim / pokeemerald spec. All 16 palette slots
##          are parsed, and each metatile's majority ref-word palette slot is
##          restored as Block.palette + colour groups (multi-palette round-trip).
##
## The same reconstruction path also reads a plain Porymap tileset FOLDER
## (decomp layout: tiles.png + palettes/*.pal + the two .bin files) — no
## need to zip a folder first.
import std/[json, os, strutils, sequtils, sets, tables, options, algorithm]
import types, color, behaviors, image, sheet
import zippy/ziparchives except Pixels

const TilesetColumnsZip* = 16 ## 128px tiles.png -> 16 hardware 8x8 columns

type
  PorymapZipError* = object of ValueError

  ImportedSourceKind* {.pure.} = enum
    studioMeta  ## verbatim v2 restore
    porymap     ## reconstructed from bin/png/json files (incl. converted v1 meta)

  ImportedProject* = object
    name*: string
    sheet*: Tilesheet
    source*: ImportedSourceKind

  TileRef* = object
    tile*: int
    xflip*: bool
    yflip*: bool
    palette*: int

proc raiseZip(msg: string) {.noinline, noreturn.} =
  raise newException(PorymapZipError, msg)

# ------------------------------------------------------------------
# Source abstraction: ZIP archive or plain folder
# ------------------------------------------------------------------

type
  PorymapSourceKind = enum psZip, psFolder
  PorymapSource* = ref object
    case kind: PorymapSourceKind
    of psZip: reader: ZipArchiveReader
    of psFolder: dir: string
    names: HashSet[string]

proc openPorymapSource*(path: string): PorymapSource =
  ## `path` is a .zip file (or any file) OR a tileset directory.
  if dirExists(path):
    result = PorymapSource(kind: psFolder, dir: path)
    for file in walkDirRec(path, relative = true):
      result.names.incl file.replace('\\', '/')
  elif fileExists(path):
    let reader = try:
      openZipArchive(path)
    except CatchableError:
      raiseZip("This file is not a readable ZIP archive.")
    result = PorymapSource(kind: psZip, reader: reader)
    for name in reader.walkFiles:
      result.names.incl name
  else:
    raiseZip("This file is not a readable ZIP archive.")

proc close*(src: PorymapSource) =
  if src.kind == psZip and not src.reader.isNil:
    src.reader.close()
    src.reader = nil

proc hasFile*(src: PorymapSource, name: string): bool =
  name in src.names

proc readFile*(src: PorymapSource, name: string): string =
  if name notin src.names:
    raiseZip("Missing required file(s): " & name & ".")
  case src.kind
  of psZip:
    try:
      src.reader.extractFile(name)
    except CatchableError:
      raiseZip(name & " could not be read — the archive looks corrupt.")
  of psFolder:
    try:
      system.readFile(src.dir / name)
    except CatchableError:
      raiseZip(name & " could not be read — the folder looks unreadable.")

# ------------------------------------------------------------------
# Small helpers
# ------------------------------------------------------------------

proc readJson(text: string, what: string): JsonNode =
  try:
    result = parseJson(text)
  except CatchableError:
    raiseZip(what & " is not valid JSON — the ZIP looks corrupt.")

proc jInt(v: JsonNode): Option[int] =
  if not v.isNil and v.kind == JInt: some(v.getInt()) else: none[int]()

proc jStr(v: JsonNode): string =
  if not v.isNil and v.kind == JString: v.getStr() else: ""

proc jBool(v: JsonNode): bool =
  (not v.isNil) and v.kind == JBool and v.getBool()

proc asObj(v: JsonNode): JsonNode =
  if not v.isNil and v.kind == JObject: v else: nil

proc isObjArr(v: JsonNode): bool =
  (not v.isNil) and v.kind == JArray

proc behaviorKey*(value: int): string =
  ## Numeric behavior value -> human-readable MB_* key. behaviors.behaviorByValue
  ## implements exactly the TS first-name-wins reverse map (values 0..239 are
  ## unique in the expansion table); unknown values stay numeric hex strings.
  behaviorByValue(value)

proc deriveNameFromZip*(fileName: string): string =
  let base = fileName.replace('\\', '/').split('/')[^1]
  var name = sanitizeTilesetName(base.splitFile().name)
  # our exporter names ZIPs `<name>_porymap.zip` — strip the suffix
  if name.endsWith("_porymap"):
    name = name[0 ..< ^("_porymap".len)].strip(chars = {'_'})
  if name.len > 0: name else: "custom_tileset"

# ------------------------------------------------------------------
# palettes.json -> GbaColor[16] (slot 0) + full 16-slot parse
# ------------------------------------------------------------------

proc parseSlotColors(colors: JsonNode, what: string): seq[GbaColor] =
  if not isObjArr(colors) or colors.len == 0:
    raiseZip(what & " is missing its \"palette\" color array.")
  result = newSeqWith(16, TransparentColor)
  for i in 0 ..< min(16, colors.len):
    let c = colors[i]
    if not isObjArr(c) or c.len < 3:
      raiseZip(what & " color " & $i & " is not an [r,g,b] triplet.")
    var ok = true
    var vals: array[3, int]
    for k in 0 ..< 3:
      let v = c[k].jInt()
      if v.isNone or v.get() < 0 or v.get() > 255: ok = false
      else: vals[k] = v.get()
    if not ok:
      raiseZip(what & " color " & $i & " has out-of-range 8-bit channels.")
    result[i] = rgb8ToGba(vals[0], vals[1], vals[2])

proc parsePalettesJsonSlots*(raw: JsonNode): seq[seq[GbaColor]] =
  ## Parse ALL palette slots of a Porymap `palettes.json`. Slot 0 is strictly
  ## validated (authoritative); any later slot that is absent/incomplete/
  ## corrupt falls back to slot 0's colors (exactly what single-palette
  ## exports write). Always returns 16 slots.
  if not isObjArr(raw) or raw.len == 0:
    raiseZip("palettes.json must be an array of palette slots.")
  let slot0 = parseSlotColors(asObj(raw[0]){"palette"}, "palettes.json slot 0")
  result = newSeqWith(16, slot0)
  for s in 1 ..< min(16, raw.len):
    let colors = asObj(raw[s]){"palette"}
    if not isObjArr(colors) or colors.len == 0:
      continue # absent slot -> mirror slot 0
    try:
      result[s] = parseSlotColors(colors, "palettes.json slot " & $s)
    except PorymapZipError:
      discard # corrupt/incomplete slot -> keep slot 0's colors

# ------------------------------------------------------------------
# JASC .pal (for tileset-folder imports; the exporter writes the same shape)
# ------------------------------------------------------------------

proc parseJascPal*(text: string, what: string): seq[GbaColor] =
  ## "JASC-PAL / 0100 / 16 / r g b ..." -> 16 GbaColor entries.
  let lines = text.splitLines().mapIt(it.strip()).filterIt(it.len > 0)
  if lines.len < 3 or lines[0].toUpperAscii() != "JASC-PAL":
    raiseZip(what & " is not a JASC-PAL file.")
  result = newSeqWith(16, TransparentColor)
  for i in 0 ..< min(16, lines.len - 3):
    let parts = lines[3 + i].split(' ').filterIt(it.len > 0)
    if parts.len < 3:
      raiseZip(what & " color " & $i & " is malformed.")
    try:
      let r = parseInt(parts[0]); let g = parseInt(parts[1]); let b = parseInt(parts[2])
      if r < 0 or r > 255 or g < 0 or g > 255 or b < 0 or b > 255:
        raiseZip(what & " color " & $i & " has out-of-range 8-bit channels.")
      result[i] = rgb8ToGba(r, g, b)
    except ValueError:
      raiseZip(what & " color " & $i & " is malformed.")

proc parsePaletteSlots*(src: PorymapSource): seq[seq[GbaColor]] =
  ## 16 palette slots from palettes.json (modern) or palettes/NN.pal (decomp
  ## folders). Slot 0 is required; absent slots mirror it.
  if src.hasFile("palettes.json"):
    return parsePalettesJsonSlots(readJson(src.readFile("palettes.json"),
                                           "palettes.json"))
  # decomp folder layout: palettes/00.pal … 15.pal (or *.pal at the root)
  var slotFiles: array[16, string]
  for name in src.names:
    let base = name.splitFile().name
    if name.splitFile().ext.toLowerAscii() != ".pal": continue
    if base.len == 2 and base[0] in {'0'..'9'} and base[1] in {'0'..'9'}:
      let idx = parseInt(base)
      if idx >= 0 and idx <= 15 and slotFiles[idx].len == 0:
        slotFiles[idx] = name
  if slotFiles[0].len == 0:
    raiseZip("Missing required file(s): palettes.json (or palettes/00.pal …).")
  let slot0 = parseJascPal(src.readFile(slotFiles[0]), "palettes/00.pal")
  result = newSeqWith(16, slot0)
  for s in 1 ..< 16:
    if slotFiles[s].len > 0:
      try:
        result[s] = parseJascPal(src.readFile(slotFiles[s]),
                                 "palettes/" & ($s).align(2, '0') & ".pal")
      except PorymapZipError:
        discard # corrupt slot -> mirror slot 0

# ------------------------------------------------------------------
# metatiles.bin word unpacking
# ------------------------------------------------------------------

proc unpackLayerTile*(word: int): TileRef =
  ## u16 LE ref word: tile(10b) | flipX(1b)<<10 | flipY(1b)<<11 | palette(4b)<<12.
  TileRef(
    tile: word and 0x3ff,
    xflip: (word and (1 shl 10)) != 0,
    yflip: (word and (1 shl 11)) != 0,
    palette: (word shr 12) and 0xf,
  )

proc unpackAttributes*(word: int): tuple[behavior: string, layerType: int,
                                          encounter: bool, terrain: int] =
  ## u16 LE attribute word: behavior(9b) | layerType<<9 (2b) | encounter<<11
  ## (1b) | terrain<<12 (3b). LayerType 3 collapses to 2 (Split) like the TS.
  let lt = (word shr 9) and 3
  (
    behavior: behaviorKey(word and 0x1ff),
    layerType: if lt == 3: 2 else: lt,
    encounter: (word and (1 shl 11)) != 0,
    terrain: (word shr 12) and 7,
  )

proc leU16(data: openArray[uint8], off: int): int =
  int(data[off]) or (int(data[off + 1]) shl 8)

# ------------------------------------------------------------------
# metatile_labels.json
# ------------------------------------------------------------------

proc applyLabels*(blocks: var seq[Block], raw: JsonNode, projectName: string) =
  ## Attach labels by block id; strips the exported `<NAME>_` constant prefix
  ## when it matches.
  let obj = asObj(raw)
  if obj.isNil: return
  let prefix = projectName.toUpperAscii() & "_"
  for key, entry in obj.pairs():
    let e = asObj(entry)
    let id = if not e.isNil: e{"id"}.jInt() else: none[int]()
    if id.isNone or id.get() < 0: continue
    var target: ptr Block = nil
    for i in 0 ..< blocks.len:
      if blocks[i].id == id.get():
        target = addr blocks[i]
        break
    if target.isNil: continue
    let label = if key.startsWith(prefix): key[prefix.len ..^ 1] else: key
    if label.len > 0: target[].label = label

# ------------------------------------------------------------------
# tiles.png decode + pixel -> palette-index mapping
# ------------------------------------------------------------------

proc mapPixelsToIndices*(img: RgbaImage, palette: openArray[GbaColor]): seq[uint8] =
  ## Map RGBA pixels to palette indices: exact 15-bit BGR match wins, then
  ## nearest color (luma-weighted), transparent alpha / magenta -> index 0.
  ## Bit-exact port of mapPixelsToIndices (import-zip.ts), cache included.
  let pal: seq[GbaColor] = @palette # openArray params cannot be captured
  var exact = initTable[int, int]()
  for i, c in pal:
    let k = bgr15(c)
    if not exact.hasKey(k): exact[k] = i
  var rgb8 = newSeq[tuple[r, g, b: int]](pal.len)
  for i, c in pal:
    rgb8[i] = gbaToRgb8(c)

  proc nearest(r, g, b: int): int =
    result = if pal.len > 1: 1 else: 0 # index 0 is the transparent slot
    var bestD = Inf
    for i in result ..< pal.len:
      let (pr, pg, pb) = rgb8[i]
      let dr = r - pr
      let dg = g - pg
      let db = b - pb
      let d = float(dr * dr * 30 + dg * dg * 59 + db * db * 11)
      if d < bestD:
        bestD = d
        result = i

  result = newSeq[uint8](img.width * img.height)
  var cache = initTable[int, int]()
  var p = 0
  var i = 0
  while i < img.data.len:
    let r = int(img.data[i].ord)
    let g = int(img.data[i + 1].ord)
    let b = int(img.data[i + 2].ord)
    let a = int(img.data[i + 3].ord)
    if isTransparentPixel(r, g, b, a):
      result[p] = 0
    else:
      let k = bgr15(rgb8ToGba(r, g, b))
      if exact.hasKey(k):
        result[p] = uint8(exact[k])
      else:
        let cacheKey = (r shl 16) or (g shl 8) or b
        if cache.hasKey(cacheKey):
          result[p] = uint8(cache[cacheKey])
        else:
          let idx = nearest(r, g, b)
          cache[cacheKey] = idx
          result[p] = uint8(idx)
    inc p
    inc i, 4

# ------------------------------------------------------------------
# Shared block/sheet assembly helpers
# ------------------------------------------------------------------

proc padBlocksToGrid(blocks: seq[Block]): seq[Block] =
  ## Reconstructed/converted projects always fill a whole 8-column grid.
  result = blocks
  let rows = max(1, ceilDiv(result.len, BlockColumns))
  while result.len < rows * BlockColumns:
    result.add newBlankBlock(result.len)

proc placeQuad*(layer: var seq[uint8], patch: openArray[uint8], quad: int,
                xflip, yflip: bool) =
  ## Place one 8x8 patch (optionally flipped) into a 256-entry layer quadrant.
  ## Shared hardware quadrant order with the exporter.
  # NB: the Nim flipIndices takes the EDGE length (8), the TS twin takes the
  # total count (64) and sqrts it — same square, different convention.
  let flipped = flipIndices(patch, SubtilePx, xflip, yflip)
  let ox = QuadOffsets[quad][0]
  let oy = QuadOffsets[quad][1]
  for y in 0 ..< SubtilePx:
    for x in 0 ..< SubtilePx:
      layer[(oy + y) * BlockPx + (ox + x)] = flipped[y * SubtilePx + x]

# ------------------------------------------------------------------
# studio_meta.json v2 validation (verbatim restore path)
# ------------------------------------------------------------------

proc validateGba(raw: JsonNode, what: string): GbaColor =
  let o = asObj(raw)
  let r = if not o.isNil: o{"r"}.jInt() else: none[int]()
  let g = if not o.isNil: o{"g"}.jInt() else: none[int]()
  let b = if not o.isNil: o{"b"}.jInt() else: none[int]()
  if r.isNone or g.isNone or b.isNone or
      r.get() < 0 or r.get() > 31 or g.get() < 0 or g.get() > 31 or
      b.get() < 0 or b.get() > 31:
    raiseZip(what & " is not a 5-bit GBA color.")
  GbaColor(r: r.get(), g: g.get(), b: b.get())

proc validatePalette(raw: JsonNode, what: string): seq[GbaColor] =
  ## PRIMARY palette: 16 entries classically; raw (unindexed) exports carry
  ## up to 256 (the block pixel validator already allows indices 0-255).
  ## Shorter tails pad to the 16-slot shape with the transparent filler.
  if not isObjArr(raw) or raw.len < 1 or raw.len > 256:
    raiseZip(what & " palette must have 1-256 entries.")
  for i in 0 ..< raw.len:
    result.add validateGba(raw[i], what & " palette entry " & $i)
  while result.len < 16:
    result.add TransparentColor

proc validateLayerPixels(o: JsonNode, key, what: string): seq[uint8] =
  let pixels = o{key}
  if not isObjArr(pixels) or pixels.len != LayerPixels:
    raiseZip("studio_meta.json: " & what & "." & key &
      " has invalid pixels (need 256 indices 0-255).")
  for p in pixels:
    let v = p.jInt()
    if v.isNone or v.get() < 0 or v.get() > 255:
      raiseZip("studio_meta.json: " & what & "." & key &
        " has invalid pixels (need 256 indices 0-255).")
    result.add uint8(v.get())

proc validateBlock(raw: JsonNode, what: string): Block =
  let o = asObj(raw)
  if o.isNil:
    raiseZip("studio_meta.json: " & what & " is not an object.")
  let id = o{"id"}.jInt()
  let layerType = o{"layerType"}.jInt()
  let terrain = o{"terrain"}.jInt()
  if id.isNone or id.get() < 0:
    raiseZip("studio_meta.json: " & what & " has an invalid id.")
  if layerType.isNone or layerType.get() notin {0, 1, 2}:
    raiseZip("studio_meta.json: " & what & " has an invalid layerType.")
  if terrain.isNone or terrain.get() < 0 or terrain.get() > 7:
    raiseZip("studio_meta.json: " & what & " has an invalid terrain.")
  result = Block(
    id: id.get(),
    label: o{"label"}.jStr(),
    behavior: (let b = o{"behavior"}.jStr(); if b.len > 0: b else: "MB_NORMAL"),
    layerType: layerType.get(),
    encounter: jBool(o{"encounter"}),
    terrain: terrain.get(),
    priority: jBool(o{"priority"}),
    background: jBool(o{"background"}),
    bottom: validateLayerPixels(o, "bottom", what),
    top: validateLayerPixels(o, "top", what),
  )
  # optional GBA palette slot (multi-palette mode); extra fields ignored
  let paletteSlot = o{"palette"}.jInt()
  if paletteSlot.isSome and paletteSlot.get() >= 0 and paletteSlot.get() <= 255:
    result.palette = paletteSlot.get()

proc validateColorGroup(raw: JsonNode, what: string): ColorGroup =
  let o = asObj(raw)
  if o.isNil:
    raiseZip("studio_meta.json: " & what & " is not an object.")
  let id = o{"id"}.jInt()
  if id.isNone or id.get() < 0 or id.get() > 255:
    raiseZip("studio_meta.json: " & what & " has an invalid palette-slot id (0-255).")
  result.id = id.get()
  result.name = o{"name"}.jStr()
  # Group palettes are EXACT and variable-length (1..256 entries — hi-colour
  # groups keep every colour verbatim); pad short tails to the 16-slot shape.
  let paletteRaw = o{"palette"}
  if not isObjArr(paletteRaw) or paletteRaw.len < 1 or paletteRaw.len > 256:
    raiseZip("studio_meta.json: " & what & " palette must have 1..256 entries.")
  var parsed = newSeq[GbaColor]()
  for i in 0 ..< paletteRaw.len:
    parsed.add validateGba(paletteRaw[i], what & "[" & $i & "]")
  result.palette = newSeqWith(max(16, parsed.len), TransparentColor)
  for i in 0 ..< parsed.len:
    result.palette[i] = parsed[i]
  let blockIdsRaw = o{"blockIds"}
  if not isObjArr(blockIdsRaw):
    raiseZip("studio_meta.json: " & what & " has an invalid blockIds array.")
  for v in blockIdsRaw:
    let vi = v.jInt()
    if vi.isNone or vi.get() < 0:
      raiseZip("studio_meta.json: " & what & " has an invalid blockIds array.")
    result.blockIds.add vi.get()

proc validateSheetV2(sheetRaw: JsonNode, fallbackName: string): Tilesheet =
  let columns = sheetRaw{"columns"}.jInt()
  let rows = sheetRaw{"rows"}.jInt()
  if columns.isNone or columns.get() <= 0 or rows.isNone or rows.get() <= 0:
    raiseZip("studio_meta.json sheet has invalid columns/rows.")
  let palette = validatePalette(sheetRaw{"palette"}, "studio_meta.json sheet")
  let blocksRaw = sheetRaw{"blocks"}
  if not isObjArr(blocksRaw) or blocksRaw.len != columns.get() * rows.get():
    raiseZip("studio_meta.json sheet blocks count (" &
      (if isObjArr(blocksRaw): $blocksRaw.len else: "none") &
      ") does not match " & $columns.get() & "x" & $rows.get() & ".")
  for i in 0 ..< blocksRaw.len:
    result.blocks.add validateBlock(blocksRaw[i], "block " & $i)
  let name = (let n = sheetRaw{"name"}.jStr(); if n.len > 0: n else: fallbackName)
  result.name = name
  result.columns = columns.get()
  result.rows = rows.get()
  result.palette = palette
  let groupsRaw = sheetRaw{"groups"}
  if not groupsRaw.isNil and groupsRaw.kind != JNull:
    if groupsRaw.kind != JArray:
      raiseZip("studio_meta.json sheet groups must be an array.")
    for i in 0 ..< groupsRaw.len:
      result.groups.add validateColorGroup(groupsRaw[i], "colour group " & $i)

# ------------------------------------------------------------------
# studio_meta.json v1 -> v2 conversion (legacy 8x8 model)
# ------------------------------------------------------------------

proc readQuadRefs(v: JsonNode, what: string): array[4, Option[TileRef]] =
  if not isObjArr(v) or v.len != 4:
    raiseZip("studio_meta.json: " & what & " must have exactly 4 quadrants.")
  for q in 0 ..< 4:
    let o = asObj(v[q])
    if o.isNil:
      raiseZip("studio_meta.json: " & what & " quadrant is not an object.")
    if jBool(o{"empty"}):
      result[q] = none[TileRef]() # intentionally blank quadrant
      continue
    let tile = o{"tile"}.jInt()
    if tile.isNone or tile.get() < 0 or tile.get() > 0x3ff:
      result[q] = none[TileRef]()
      continue
    let palette = o{"palette"}.jInt()
    result[q] = some(TileRef(
      tile: tile.get(),
      xflip: jBool(o{"xflip"}),
      yflip: jBool(o{"yflip"}),
      palette: if palette.isSome and palette.get() >= 0 and palette.get() <= 15:
                 palette.get() else: 0,
    ))

proc v1LayerToPixels(quadsRaw: JsonNode, oldTiles: seq[seq[uint8]],
                     what: string): seq[uint8] =
  result = blankLayer()
  for quad, qref in readQuadRefs(quadsRaw, what):
    if qref.isNone: continue
    if qref.get().tile >= oldTiles.len: continue
    placeQuad(result, oldTiles[qref.get().tile], quad, qref.get().xflip, qref.get().yflip)

proc convertV1StudioMeta*(root: JsonNode, fallbackName: string): ImportedProject =
  ## Convert a legacy (v1) studio_meta project — 8x8 sheet.tiles + metatiles[]
  ## of quadrant refs — into the 16x16 block model. Pixel-exact.
  let sheetRaw = asObj(root{"sheet"})
  let metatilesRaw = root{"metatiles"}
  if sheetRaw.isNil or not isObjArr(metatilesRaw):
    raiseZip("studio_meta.json is missing the legacy sheet/metatiles data.")
  let palette = validatePalette(sheetRaw{"palette"}, "studio_meta.json sheet")
  let tilesRaw = sheetRaw{"tiles"}
  if not isObjArr(tilesRaw):
    raiseZip("studio_meta.json is missing the legacy sheet tiles.")
  var oldTiles = newSeq[seq[uint8]]()
  for i in 0 ..< tilesRaw.len:
    let o = asObj(tilesRaw[i])
    let pixels = if not o.isNil: o{"pixels"} else: nil
    if not isObjArr(pixels) or pixels.len != SubtilePx * SubtilePx:
      raiseZip("studio_meta.json legacy tile " & $i &
        " has invalid pixels (need 64 indices 0-15).")
    var tile = newSeq[uint8]()
    for p in pixels:
      let v = p.jInt()
      if v.isNone or v.get() < 0 or v.get() > 15:
        raiseZip("studio_meta.json legacy tile " & $i &
          " has invalid pixels (need 64 indices 0-15).")
      tile.add uint8(v.get())
    oldTiles.add tile
  var blocks = newSeq[Block]()
  for i in 0 ..< metatilesRaw.len:
    let o = asObj(metatilesRaw[i])
    if o.isNil:
      raiseZip("studio_meta.json metatile " & $i & " is not an object.")
    let id = o{"id"}.jInt()
    let layerType = o{"layerType"}.jInt()
    let terrain = o{"terrain"}.jInt()
    let lt = if layerType.isSome and layerType.get() in {1, 2}: layerType.get() else: 0
    blocks.add Block(
      id: if id.isSome and id.get() >= 0: id.get() else: i,
      label: o{"label"}.jStr(),
      behavior: (let b = o{"behavior"}.jStr(); if b.len > 0: b else: "MB_NORMAL"),
      layerType: lt,
      encounter: jBool(o{"encounter"}),
      terrain: if terrain.isSome and terrain.get() >= 0 and terrain.get() <= 7:
                 terrain.get() else: 0,
      priority: jBool(o{"priority"}),
      background: jBool(o{"background"}),
      bottom: v1LayerToPixels(o{"bottom"}, oldTiles, "metatile " & $i & ".bottom"),
      top: v1LayerToPixels(o{"top"}, oldTiles, "metatile " & $i & ".top"),
    )
  let name = (let n = root{"name"}.jStr(); if n.len > 0: n else: fallbackName)
  let padded = padBlocksToGrid(blocks)
  result = ImportedProject(
    name: name,
    sheet: Tilesheet(
      name: name,
      columns: BlockColumns,
      rows: max(1, ceilDiv(padded.len, BlockColumns)),
      palette: palette,
      blocks: padded,
    ),
    source: ImportedSourceKind.porymap,
  )

# ------------------------------------------------------------------
# Raw Porymap path: tiles.png + bin files -> blocks
# ------------------------------------------------------------------

proc subtilesFromTilesPng(img: RgbaImage, palette: openArray[GbaColor]): seq[seq[uint8]] =
  ## Slice tiles.png into 8x8 subtile patches (row-major, 16 columns).
  if img.width != TilesetColumnsZip * SubtilePx:
    raiseZip("tiles.png must be " & $((TilesetColumnsZip * SubtilePx)) &
      "px wide (16 subtile columns) — got " & $img.width & "px.")
  if img.height < SubtilePx or img.height mod SubtilePx != 0:
    raiseZip("tiles.png height must be a multiple of " & $SubtilePx &
      "px — got " & $img.height & "px.")
  let indices = mapPixelsToIndices(img, palette)
  let subtileRows = img.height div SubtilePx
  for p in 0 ..< TilesetColumnsZip * subtileRows:
    let tx = (p mod TilesetColumnsZip) * SubtilePx
    let ty = (p div TilesetColumnsZip) * SubtilePx
    var patch = newSeq[uint8](SubtilePx * SubtilePx)
    for y in 0 ..< SubtilePx:
      for x in 0 ..< SubtilePx:
        patch[y * SubtilePx + x] = indices[(ty + y) * img.width + (tx + x)]
    result.add patch

proc blocksFromBins(metatiles, attributes: seq[uint8], mtCount: int,
                    subtiles: seq[seq[uint8]]): seq[Block] =
  for i in 0 ..< mtCount:
    var layers: array[2, seq[uint8]] = [blankLayer(), blankLayer()]
    var slotCounts = initCountTable[int]()
    for li in 0 ..< 2:
      for q in 0 ..< 4:
        let tr = unpackLayerTile(leU16(metatiles, i * 16 + li * 8 + q * 2))
        if tr.tile >= subtiles.len:
          raiseZip("metatiles.bin references tile " & $tr.tile &
            " but tiles.png only contains " & $subtiles.len & " subtiles.")
        slotCounts.inc(tr.palette)
        placeQuad(layers[li], subtiles[tr.tile], q, tr.xflip, tr.yflip)
    # Majority palette of the 8 ref words (uniform in practice) = the
    # metatile's GBA palette slot; slot 0 blocks stay palette-less.
    var majSlot = 0
    var majCount = -1
    for slot, count in slotCounts.pairs():
      if count > majCount or (count == majCount and slot < majSlot):
        majSlot = slot
        majCount = count
    let a = unpackAttributes(leU16(attributes, i * 2))
    var blk = Block(
      id: i,
      label: "METATILE_" & $i,
      behavior: a.behavior,
      layerType: a.layerType,
      encounter: a.encounter,
      terrain: a.terrain,
      bottom: layers[0],
      top: layers[1],
    )
    if majSlot > 0: blk.palette = majSlot
    result.add blk

# ------------------------------------------------------------------
# Main entry point
# ------------------------------------------------------------------

proc parsePorymapSource*(fileName: string, src: PorymapSource): ImportedProject =
  ## Parse a Porymap ZIP / tileset folder into a full project. Raises
  ## PorymapZipError with a UI-friendly message on invalid input.
  let fallbackName = deriveNameFromZip(fileName)

  # ---- Preferred: studio_meta.json (v2 exact restore, or v1 conversion) ----
  # Checked FIRST: segmented exports (>512 metatiles, `segments/` layout) ship
  # only README + studio_meta.json at the root — the flat-file requirement
  # below does not apply to them.
  if src.hasFile("studio_meta.json"):
    try:
      let root = asObj(readJson(src.readFile("studio_meta.json"), "studio_meta.json"))
      if not root.isNil:
        let sheetRaw = asObj(root{"sheet"})
        let isV2 = (let v = root{"version"}.jInt();
                    v.isSome and v.get() == 2) or
                   (not sheetRaw.isNil and isObjArr(sheetRaw{"blocks"}))
        if isV2 and not sheetRaw.isNil:
          let name = (let n = root{"name"}.jStr();
                      if n.len > 0: n else: fallbackName)
          var sheet = validateSheetV2(sheetRaw, name)
          return ImportedProject(name: name, sheet: sheet,
                                 source: ImportedSourceKind.studioMeta)
        let isV1 = (not sheetRaw.isNil) and isObjArr(sheetRaw{"tiles"}) and
                   isObjArr(root{"metatiles"})
        if isV1 and not sheetRaw.isNil:
          return convertV1StudioMeta(root, fallbackName) # converted
    except PorymapZipError:
      # present but unusable -> fall through to the Porymap file
      # reconstruction below (degradation is diagnosable by the toast text)
      discard

  # ---- Fallback: reconstruct from the Porymap files ----
  let required = ["tiles.png", "metatiles.bin", "metatile_attributes.bin"]
  var missing: seq[string] = @[]
  for path in required:
    if not src.hasFile(path): missing.add path
  # palettes come from palettes.json OR palettes/00.pal (decomp folders)
  if not src.hasFile("palettes.json") and not src.hasFile("palettes/00.pal"):
    missing.add "palettes.json"
  if missing.len > 0:
    raiseZip("Missing required file(s) in ZIP: " & missing.join(", ") & ".")

  let slots = parsePaletteSlots(src)
  let palette = slots[0]

  # metatiles.bin: 16 bytes per metatile — must be a non-empty multiple of 16
  let metatiles = src.readFile("metatiles.bin")
  if metatiles.len == 0:
    raiseZip("metatiles.bin is empty — a tileset needs at least one metatile.")
  if metatiles.len mod 16 != 0:
    raiseZip("metatiles.bin is corrupt: " & $metatiles.len &
      " bytes is not a multiple of 16.")
  let mtCount = metatiles.len div 16
  let mtBytes = cast[seq[uint8]](metatiles)

  # metatile_attributes.bin: exactly 2 bytes per metatile
  let attributes = src.readFile("metatile_attributes.bin")
  if attributes.len != mtCount * 2:
    raiseZip("metatile_attributes.bin has " & $(attributes.len div 2) &
      " entries but metatiles.bin has " & $mtCount & " — counts must match.")
  let attrBytes = cast[seq[uint8]](attributes)

  # tiles.png -> subtile patches
  let tilesPng = src.readFile("tiles.png")
  let img = try:
    decodePngBytes(tilesPng)
  except CatchableError:
    raiseZip("tiles.png could not be decoded as an image — the ZIP looks corrupt.")
  let subtiles = subtilesFromTilesPng(img, palette)

  let blocks = blocksFromBins(mtBytes, attrBytes, mtCount, subtiles)

  # Multi-palette round-trip: build colour groups from the distinct non-zero
  # palette slots the metatiles reference. Slot 0 blocks stay palette-less.
  var usedSlots = newSeq[int]()
  for b in blocks:
    if b.palette > 0 and not usedSlots.contains(b.palette): usedSlots.add b.palette
  usedSlots.sort(system.cmp[int])
  var sheet = Tilesheet(
    name: fallbackName,
    columns: BlockColumns,
    rows: 0,
    palette: palette,
    blocks: padBlocksToGrid(blocks),
  )
  for s in usedSlots:
    var group = ColorGroup(id: s, name: "Palette " & $(s + 1),
                           palette: if s < slots.len: slots[s] else: palette)
    for b in blocks:
      if b.palette == s: group.blockIds.add b.id
    sheet.groups.add group
  sheet.rows = max(1, ceilDiv(sheet.blocks.len, BlockColumns))

  # Optional labels (by block id at export time). Corrupt/absent are non-fatal.
  if src.hasFile("metatile_labels.json"):
    try:
      applyLabels(sheet.blocks,
                  readJson(src.readFile("metatile_labels.json"),
                           "metatile_labels.json"), fallbackName)
    except PorymapZipError:
      discard # ignore unreadable labels — the project is still valid

  result = ImportedProject(name: fallbackName, sheet: sheet,
                           source: ImportedSourceKind.porymap)

proc parsePorymapZipFile*(path: string): ImportedProject =
  ## Convenience wrapper: open, parse, close. `path` may also be a tileset
  ## folder (decomp layout) — the reconstruction path is identical.
  let src = openPorymapSource(path)
  defer: src.close()
  parsePorymapSource(path, src)
