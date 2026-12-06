## GBA sub-tilesets — carve pokeemerald-sized tilesets out of an oversized
## sheet by manually selecting metatiles.
##
## The GBA / Porymap caps a single tileset at 512 metatiles, 1024 unique 8×8
## subtiles and 16 palette slots (15 opaque colours each — the same constants
## the exporter segments with). A huge imported sheet (thousands of metatiles)
## therefore cannot ship as ONE tileset; this module lets the user select
## metatiles in the sheet view and copy them into any number of smaller,
## budget-checked sub-tilesets.
##
## Design rules:
## * the SOURCE sheet is never touched — blocks are COPIED in sheet order,
##   so the original imported layout stays byte-identical;
## * there is NO limit on how many sub-tilesets exist (a plain seq);
## * every sub-tileset records live budget stats (metatiles / subtiles /
##   palettes) so the UI can block creation while over a GBA limit;
## * serialization rides the project file under an optional `subTilesets`
##   key (old readers ignore it, absent key = empty list).
import std/[tables, sets, times, strutils, json, algorithm]
import types, color, sheet, exporter

type
  SubTilesetStats* = object
    ## GBA budget of one selection / sub-tileset.
    metatiles*: int          ## selected metatiles (limit 512)
    subtiles*: int           ## unique 8×8 subtiles, engine dedup semantics (1024)
    palettes*: int           ## distinct palette slots used (16)
    colorsTotal*: int        ## distinct 15-bit colours actually painted
    hiColorGroups*: int      ## used groups with > 15 opaque colours
    rawPalette*: bool        ## primary palette is raw / unindexed (> 16 entries)
    overMetatiles*: bool
    overSubtiles*: bool
    overPalettes*: bool

  SubTileset* = object
    id*: string              ## stable unique id (persists in the project)
    name*: string
    createdAt*: string       ## ISO timestamp
    sourceName*: string      ## sheet/project the blocks were copied from
    sourceIndices*: seq[int] ## source sheet block positions (provenance)
    sheet*: Tilesheet        # the copied blocks (sequential ids 0..n-1)
    stats*: SubTilesetStats

proc newSubTilesetId*(): string =
  ## Collision-safe id (timestamp + unix micros), like the prefab ids.
  let t = now().utc()
  "sub_" & t.format("yyyyMMddHHmmss") & "_" & $int(t.toTime().toUnixFloat() * 1_000_000.0)

proc nextSubTilesetName*(count: int): string =
  "sub_tileset_" & $(count + 1)

proc isoNowLocal*(): string =
  now().utc().format("yyyy-MM-dd'T'HH:mm:ss'.'fff'Z'")

# ------------------------------------------------------------------
# budgets
# ------------------------------------------------------------------

proc blockPatchKeys*(b: Block): array[8, string] =
  ## The 8 hardware-tile keys of one block (bottom+top quadrants, keyed with
  ## the block's palette slot — identical patterns in different slots are
  ## DIFFERENT tiles, exactly like the exporter dedups).
  var pi = 0
  for layerQ in [extractLayerPatches(b.bottom), extractLayerPatches(b.top)]:
    for q in 0 ..< 4:
      result[pi] = patchKey(b.palette, layerQ[q])
      inc pi

proc countUniqueSubtiles*(blocks: openArray[Block]): int =
  ## Unique 8×8 subtiles across the given blocks (exporter semantics).
  var seen = initHashSet[string]()
  for b in blocks:
    for k in blockPatchKeys(b):
      seen.incl k
  seen.len

proc computeSubTilesetStats*(src: Tilesheet, indices: openArray[int]): SubTilesetStats =
  ## Budget of the `indices` selection into `src`. `src` supplies the palette
  ## lookups (primary + colour groups); indices are sheet positions.
  var slots = initHashSet[int]()
  var subKeys = initHashSet[string]()
  var colors = initHashSet[int]()
  var hiGroups = initHashSet[int]()
  var count = 0
  for idx in indices:
    if idx < 0 or idx >= src.blocks.len: continue
    inc count
    let blk = src.blocks[idx]
    slots.incl blk.palette
    for k in blockPatchKeys(blk): subKeys.incl k
    let pal = effectivePalette(src, blk)
    for p in blk.bottom:
      if int(p) != 0 and int(p) < pal.len: colors.incl bgr15(pal[int(p)])
    for p in blk.top:
      if int(p) != 0 and int(p) < pal.len: colors.incl bgr15(pal[int(p)])
    if blk.palette > 0:
      for g in src.groups:
        if g.id == blk.palette and opaqueCount(g.palette) > OpaqueColorsPerPalette:
          hiGroups.incl g.id
  result.metatiles = count
  result.subtiles = subKeys.len
  result.palettes = slots.len
  result.colorsTotal = colors.len
  result.hiColorGroups = hiGroups.len
  result.rawPalette = src.palette.len > 16
  result.overMetatiles = count > MaxMetatilesPerSegment
  result.overSubtiles = subKeys.len > MaxTilesPerSegment
  result.overPalettes = slots.len > MaxColorGroups

proc withinGbaLimits*(st: SubTilesetStats): bool =
  ## Hard limits only (metatiles / subtiles / palette slots). Colour quality
  ## (hi-colour groups, raw palettes) is a WARNING, never a silent block —
  ## the studio's convention for honest colour decisions.
  not st.overMetatiles and not st.overSubtiles and not st.overPalettes

proc overLimitReasons*(st: SubTilesetStats): seq[string] =
  if st.overMetatiles:
    result.add $st.metatiles & " metatiles (max " & $MaxMetatilesPerSegment & ")"
  if st.overSubtiles:
    result.add $st.subtiles & " unique subtiles (max " & $MaxTilesPerSegment & ")"
  if st.overPalettes:
    result.add $st.palettes & " palette slots (max " & $MaxColorGroups & ")"

proc sheetOverGbaLimits*(sheet: Tilesheet): bool =
  ## Would the exporter have to split this sheet into segments? (The exact
  ## engine check: > 512 metatiles OR > 1024 subtiles per greedy segment.)
  if sheet.blocks.len > MaxMetatilesPerSegment: return true
  computeSegments(sheet).len > 1

# ------------------------------------------------------------------
# build
# ------------------------------------------------------------------

proc buildSubTileset*(src: Tilesheet, indices: openArray[int], name, id,
                      sourceName: string): SubTileset =
  ## Copy the selected blocks (SHEET ORDER, duplicates dropped) into a new
  ## sub-tileset. Sequential ids 0..n-1, labels/behaviors/layers verbatim.
  ## Palette slots are re-based compactly (slot 0 stays the primary) and the
  ## referenced colour groups are carried over re-based, so grouped sources
  ## keep working inside the sub. The SOURCE sheet is not modified at all.
  var order = newSeq[int]()
  var seen = initHashSet[int]()
  for idx in indices:
    if idx >= 0 and idx < src.blocks.len and not seen.contains(idx):
      seen.incl idx
      order.add idx
  order.sort()
  if order.len == 0: return

  # distinct palette slots used -> re-based map (0 -> 0, others -> 1..k)
  var usedSlots = newSeq[int]()
  for idx in order:
    let s = src.blocks[idx].palette
    if s > 0 and not usedSlots.contains(s): usedSlots.add s
  usedSlots.sort()
  var rebase = initTable[int, int]()
  var nextSlot = 1
  for s in usedSlots:
    rebase[s] = nextSlot
    inc nextSlot

  for i, idx in order:
    var b = src.blocks[idx]
    b.id = i
    if b.palette > 0:
      b.palette = rebase.getOrDefault(b.palette, 0)
    result.sheet.blocks.add b
  result.sheet.name = name
  result.sheet.columns = src.columns
  result.sheet.rows = rowsFor(result.sheet.blocks.len, result.sheet.columns)
  result.sheet.palette = src.palette   # primary verbatim (16 or raw)

  # carry over the referenced groups, re-based; membership from the blocks
  for s in usedSlots:
    for g in src.groups:
      if g.id == s:
        var ng = g
        ng.id = rebase[s]
        ng.blockIds = @[]
        result.sheet.groups.add ng
        break
  if result.sheet.groups.len > 0:
    for b in result.sheet.blocks:
      for g in result.sheet.groups.mitems:
        if b.palette == g.id:
          g.blockIds.add b.id
          break

  result.id = id
  result.name = name
  result.createdAt = isoNowLocal()
  result.sourceName = sourceName
  result.sourceIndices = order
  var all = newSeq[int](result.sheet.blocks.len)
  for i in 0 ..< all.len: all[i] = i
  result.stats = computeSubTilesetStats(result.sheet, all)

# ------------------------------------------------------------------
# JSON (project file `subTilesets` array entries)
# ------------------------------------------------------------------

proc subTilesetToJson*(st: SubTileset): JsonNode =
  var o = newJObject()
  o["id"] = %st.id
  o["name"] = %st.name
  o["createdAt"] = %st.createdAt
  o["sourceName"] = %st.sourceName
  o["sourceIndices"] = %st.sourceIndices
  o["sheet"] = sheetToJson(st.sheet)
  o

proc parseSubTileset*(raw: JsonNode): SubTileset =
  ## Tolerant parse: id/name regenerate when absent; the sheet block is
  ## mandatory and validated by the shared sheet codec.
  let o = if raw.isNil or raw.kind != JObject: newJObject() else: raw
  let id = o{"id"}
  if not id.isNil and id.kind == JString and id.getStr().len > 0:
    result.id = id.getStr()
  else:
    result.id = newSubTilesetId()
  let name = o{"name"}
  if not name.isNil and name.kind == JString and name.getStr().len > 0:
    result.name = name.getStr()
  else:
    result.name = "sub_tileset"
  let createdAt = o{"createdAt"}
  if not createdAt.isNil and createdAt.kind == JString:
    result.createdAt = createdAt.getStr()
  let sourceName = o{"sourceName"}
  if not sourceName.isNil and sourceName.kind == JString:
    result.sourceName = sourceName.getStr()
  let srcIdx = o{"sourceIndices"}
  if not srcIdx.isNil and srcIdx.kind == JArray:
    for v in srcIdx:
      if v.kind == JInt and v.getInt() >= 0:
        result.sourceIndices.add v.getInt()
  if result.name.len > 0: result.sheet.name = result.name
  result.sheet = sheetFromJson(o{"sheet"}, "subTilesets[].sheet")
  var all = newSeq[int](result.sheet.blocks.len)
  for i in 0 ..< all.len: all[i] = i
  result.stats = computeSubTilesetStats(result.sheet, all)

proc parseSubTilesets*(raw: JsonNode): seq[SubTileset] =
  ## Root `subTilesets` array (absent -> empty; malformed entries raise).
  if raw.isNil: return
  if raw.kind != JArray:
    raise newException(ValueError, "subTilesets must be an array.")
  for e in raw:
    result.add parseSubTileset(e)
