## Porymap-compatible ZIP export for pokeemerald(-expansion) tilesets —
## port of `src/lib/gba/export.ts`.
##
## 16×16 blk model: each blk (Porymap "metatile") is sliced into four 8×8
## subtiles per layer; identical patches (including the all-blank patch) are
## deduplicated into a single hardware tile table written to tiles.png.
## Sheets that exceed pokeemerald's 512-metatile / 1024-tile limits are
## exported as SEGMENTS — self-contained sub-folders, one tileset each.
## Colour groups are mapped onto the 16 physical GBA palette slots honestly:
## lossless whenever the colours fit, explicit warned remaps otherwise.
import std/[tables, sets, algorithm, sequtils, strutils]
import types, color, ciede, behaviors, image, prefabs, sheet
import zippy/ziparchives

proc binStr*(b: openArray[uint8]): string =
  ## Raw byte view of a binary buffer (for ZIP entries).
  result = newString(b.len)
  if b.len > 0:
    copyMem(result[0].addr, unsafeAddr(b[0]), b.len)

# ------------------------------------------------------------------
# Ordered JSON tree + JS JSON.stringify(_, null, indent)-exact emitter
# ------------------------------------------------------------------

proc escapeJson*(s: string): string =
  ## JSON string escape (quotes + backslashes + control chars).
  result = newStringOfCap(s.len + 2)
  result.add '"'
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    of char(0x00)..char(0x07), char(0x0B), char(0x0E)..char(0x1F):
      result.add "\\u" & toLowerAscii(toHex(ord(c), 4))
    else:
      result.add c
  result.add '"'

type
  JKind = enum jvObj, jvArr, jvStr, jvInt, jvBool, jvNull

  JVal* = ref object
    case kind*: JKind
    of jvObj:
      fields*: seq[tuple[key: string, val: JVal]]
    of jvArr:
      items*: seq[JVal]
    of jvStr:
      str*: string
    of jvInt:
      num*: int
    of jvBool:
      flag*: bool
    of jvNull:
      discard

proc jStr*(v: string): JVal = JVal(kind: jvStr, str: v)
proc jNullVal*(): JVal = JVal(kind: jvNull)
proc jInt*(v: int): JVal = JVal(kind: jvInt, num: v)
proc jBool*(v: bool): JVal = JVal(kind: jvBool, flag: v)
proc jArr*(v: seq[JVal] = @[]): JVal = JVal(kind: jvArr, items: v)
proc jObj*(fields: seq[tuple[key: string, val: JVal]] = @[]): JVal =
  JVal(kind: jvObj, fields: fields)
proc `[]`*(o: JVal, key: string, val: JVal): tuple[key: string, val: JVal] =
  (key, val)

proc jsDump*(v: JVal, indent: int): string =
  ## Byte-exact port of JavaScript JSON.stringify(v, null, indent).
  proc pad(level: int): string =
    repeat(' ', indent * level)
  proc dump(v: JVal, level: int, buf: var string) =
    case v.kind
    of jvStr:
      buf.add escapeJson(v.str)
    of jvInt:
      buf.add $v.num
    of jvBool:
      buf.add if v.flag: "true" else: "false"
    of jvNull:
      buf.add "null"
    of jvObj:
      if v.fields.len == 0:
        buf.add "{}"
        return
      buf.add "{\n"
      for i, f in v.fields:
        buf.add pad(level + 1)
        buf.add escapeJson(f.key)
        buf.add ": "
        dump(f.val, level + 1, buf)
        if i < v.fields.len - 1: buf.add ","
        buf.add "\n"
      buf.add pad(level)
      buf.add "}"
    of jvArr:
      if v.items.len == 0:
        buf.add "[]"
        return
      buf.add "[\n"
      for i, it in v.items:
        buf.add pad(level + 1)
        dump(it, level + 1, buf)
        if i < v.items.len - 1: buf.add ","
        buf.add "\n"
      buf.add pad(level)
      buf.add "]"
  dump(v, 0, result)


# ------------------------------------------------------------------
# Palette remapping helpers (shared with the grouping engine)
# ------------------------------------------------------------------

proc capPalette*(palette: openArray[GbaColor], cap: int): seq[GbaColor] =
  ## Top-`cap` opaque colours by palette order (palettes are usage-sorted).
  var outp = @[TransparentColor]
  for i in 1 ..< palette.len:
    if opaqueCount(outp) >= cap: break
    let c = palette[i]
    if not isMagenta(c): outp.add c
  while outp.len < 16: outp.add TransparentColor
  outp

# ------------------------------------------------------------------
# Honest GBA-slot planning (exact engine hand-off)
# ------------------------------------------------------------------

type
  SlotPlan* = object
    ## Final 16 GBA palettes + the export view of the blocks.
    slots*: array[16, seq[GbaColor]]
    blocks*: seq[Block]
    warnings*: seq[string]
    lossless*: bool

proc planSlotMapping*(sheet: Tilesheet): SlotPlan =
  ## Map colour groups onto the GBA's 16 physical palette slots — explicitly,
  ## never silently:
  ##  1. groups owning ≤ 15 opaque colours keep a 1:1 slot whenever possible;
  ##  2. leftover 15-colour groups first try a LOSSLESS union merge into an
  ##     already-claimed slot, then fall back to a nearest-palette remap;
  ##  3. hi-colour groups (> 15 opaque colours) keep their top-15 by usage
  ##     and remap; every shifted pixel is counted and warned.
  ## The studio state is NEVER mutated — this plans an export VIEW.
  result.lossless = true
  let slot0 = normalizePalette16(sheet.palette, sheet.palette)
  for s in 0 ..< 16:
    result.slots[s] = slot0

  var groups = newSeq[ColorGroup]()
  for g in sheet.groups:
    if g.blockIds.len > 0: groups.add g

  # ---- 0. raw (unindexed) primary: > 16 entries cannot sit on hardware --
  # Blocks still on the primary that NO group claims get a pseudo-group so
  # the pending machinery (free slot -> lossless merge -> top-15 + warned
  # remap) treats the raw palette exactly like a hi-colour group. Group
  # members were assigned from their group palette and stay on its path.
  if sheet.palette.len > 16:
    var claimed = initHashSet[int]()
    for g in groups:
      for idv in g.blockIds: claimed.incl idv
    var rawIds = newSeq[int]()
    for b in sheet.blocks:
      if b.palette == 0 and not claimed.contains(b.id): rawIds.add b.id
    if rawIds.len > 0:
      groups.add ColorGroup(id: 16, name: "Primary (raw)",
                            palette: sheet.palette, blockIds: rawIds)

  # ---- 1. direct-fit groups claim their slots ---------------------------
  var claimed = newSeq[bool](16)
  var pending = newSeq[ColorGroup]()
  for g in groups:
    let opaque = opaqueCount(g.palette)
    if g.id >= 0 and g.id <= 15 and opaque <= 15 and not claimed[g.id]:
      claimed[g.id] = true
      result.slots[g.id] = normalizePalette16(g.palette, slot0)
    else:
      pending.add g

  result.blocks = sheet.blocks

  if pending.len == 0:
    return # every group has its own slot — pure 1:1 mapping

  # ---- 2. leftover groups: free slots → lossless union merge → remap ----
  var freeSlots = newSeq[int]()
  for s in 0 ..< 16:
    if not claimed[s]: freeSlots.add s
  # biggest groups first — they earn the free slots and the best merges
  pending.sort(proc(a, b: ColorGroup): int = b.blockIds.len - a.blockIds.len)

  proc slotUnion(slotsArr: array[16, seq[GbaColor]], slot: int,
                 palette: openArray[GbaColor]): int =
    var keys = initHashSet[int]()
    for i in 1 ..< slotsArr[slot].len:
      let c = slotsArr[slot][i]
      if not isMagenta(c): keys.incl bgr15(c)
    for i in 1 ..< palette.len:
      let c = palette[i]
      if not isMagenta(c): keys.incl bgr15(c)
    keys.len

  for g in pending:
    let opaque = opaqueCount(g.palette)
    var members = newSeq[int]()
    for bi, b in result.blocks:
      if g.blockIds.contains(b.id): members.add bi

    # 2a. free slot + fits → claim verbatim
    if opaque <= 15 and freeSlots.len > 0:
      let slot = freeSlots[0]
      freeSlots.delete(0)
      claimed[slot] = true
      result.slots[slot] = normalizePalette16(g.palette, slot0)
      for bi in members: result.blocks[bi].palette = slot
      if g.id > 15:
        result.warnings.add "Palette \"" & g.name & "\" (" & $members.len &
          " metatiles) was assigned slot " & $slot &
          " — the sheet has more exact groups than slots; pixels are untouched."
      continue

    # 2b. lossless union merge into a claimed slot whose union still fits
    if opaque <= 15:
      var bestSlot = -1
      var bestCost = Inf
      for s in 0 ..< 16:
        if s == 0 or not claimed[s]: continue
        if slotUnion(result.slots, s, g.palette) > 15: continue # would drop colours
        let cost = paletteDistance(result.slots[s], g.palette)
        if cost < bestCost:
          bestCost = cost
          bestSlot = s
      if bestSlot >= 0:
        # grow the slot palette to the exact union (usage order preserved)
        var unionKeys = initOrderedTable[int, GbaColor]()
        for i in 1 ..< result.slots[bestSlot].len:
          let c = result.slots[bestSlot][i]
          if not isMagenta(c): unionKeys[bgr15(c)] = c
        for i in 1 ..< g.palette.len:
          let c = g.palette[i]
          if not isMagenta(c): unionKeys[bgr15(c)] = c
        var merged = @[TransparentColor]
        for c in unionKeys.values: merged.add c
        while merged.len < 16: merged.add TransparentColor
        var shifted = 0
        for bi in members:
          shifted += countShiftedPixels(result.blocks[bi].bottom, g.palette, merged)
          shifted += countShiftedPixels(result.blocks[bi].top, g.palette, merged)
          result.blocks[bi].bottom = remapLayerToPalette(result.blocks[bi].bottom, g.palette, merged)
          result.blocks[bi].top = remapLayerToPalette(result.blocks[bi].top, g.palette, merged)
          result.blocks[bi].palette = bestSlot
        result.slots[bestSlot] = merged
        if shifted == 0:
          result.warnings.add "Palette \"" & g.name & "\" (" & $members.len &
            " metatiles) merged into slot " & $bestSlot &
            " — LOSSLESS (colours fit one palette together)."
        else:
          result.lossless = false
          result.warnings.add "Palette \"" & g.name & "\" merged into slot " &
            $bestSlot & " with " & $shifted & " shifted pixels."
        continue

    # 2c. hi-colour group or no feasible merge: top-15 + explicit remap
    let target = capPalette(g.palette, 15)
    var slot = 0
    if freeSlots.len > 0:
      slot = freeSlots[0]
      freeSlots.delete(0)
      claimed[slot] = true
      result.slots[slot] = target
    else:
      var bestSlot = 0
      var bestCost = Inf
      for s in 1 ..< 16:
        let cost = paletteDistance(result.slots[s], g.palette)
        if cost < bestCost:
          bestCost = cost
          bestSlot = s
      slot = bestSlot
    var shifted = 0
    for bi in members:
      shifted += countShiftedPixels(result.blocks[bi].bottom, g.palette, result.slots[slot])
      shifted += countShiftedPixels(result.blocks[bi].top, g.palette, result.slots[slot])
      result.blocks[bi].bottom = remapLayerToPalette(result.blocks[bi].bottom, g.palette, result.slots[slot])
      result.blocks[bi].top = remapLayerToPalette(result.blocks[bi].top, g.palette, result.slots[slot])
      result.blocks[bi].palette = slot
    result.lossless = false
    result.warnings.add "Palette \"" & g.name & "\" uses " & $opaque &
      " opaque colours — more than any single GBA palette can hold. Kept its top " &
      $min(15, opaque) & " colours on slot " & $slot & "; " & $shifted &
      " pixel" & (if shifted == 1: "" else: "s") &
      " shifted. The studio copy remains exact."

  # ---- 3. any blk still pointing past slot 15 (stale groups) → slot 0 --
  for bi in 0 ..< result.blocks.len:
    let p = result.blocks[bi].palette
    if p > 15:
      var fromPal = slot0
      for g in sheet.groups:
        if g.id == p: fromPal = g.palette
      result.blocks[bi].bottom = remapLayerToPalette(result.blocks[bi].bottom, fromPal, slot0)
      result.blocks[bi].top = remapLayerToPalette(result.blocks[bi].top, fromPal, slot0)
      result.blocks[bi].palette = 0
      result.lossless = false

# ------------------------------------------------------------------
# Subtile extraction + deduplication
# ------------------------------------------------------------------

type
  SubtileTable* = object
    patches*: seq[seq[uint8]]  ## unique 8×8 patches, first-appearance order
    slots*: seq[int]           ## palette slot per patch (parallel array)
    refs*: seq[int]            ## packed u16 word per blk-layer-quad

proc extractLayerPatches*(layer: openArray[uint8]): array[4, seq[uint8]] =
  ## Extract the TL,TR,BL,BR 8×8 patches of one 256-entry blk layer.
  for q in 0 ..< 4:
    let ox = QuadOffsets[q][0]
    let oy = QuadOffsets[q][1]
    var patch = newSeq[uint8](SubtilePx * SubtilePx)
    for y in 0 ..< SubtilePx:
      for x in 0 ..< SubtilePx:
        patch[y * SubtilePx + x] = layer[(oy + y) * BlockPx + (ox + x)]
    result[q] = patch

proc patchKey*(slot: int, patch: openArray[uint8]): string =
  ## Exact-match key per palette slot (identical patterns in different slots
  ## are DIFFERENT hardware tiles).
  result = newStringOfCap(1 + patch.len)
  result.add char(slot)
  for p in patch: result.add char(p)

proc buildSubtileTableFromBlocks*(blocks: openArray[Block]): SubtileTable =
  var tileByPatch = initTable[string, int]()
  template push(slot: int, patch: openArray[uint8]) =
    let key = patchKey(slot, patch)
    if tileByPatch.hasKey(key):
      result.refs.add tileByPatch[key]
    else:
      let tile = result.patches.len
      result.patches.add @patch
      result.slots.add slot
      tileByPatch[key] = tile
      result.refs.add tile
  for blk in blocks:
    let slot = blk.palette
    let bottomPatches = extractLayerPatches(blk.bottom)
    let topPatches = extractLayerPatches(blk.top)
    for layerQ in [bottomPatches, topPatches]:
      for q in 0 ..< 4:
        push(slot, layerQ[q])

# ------------------------------------------------------------------
# Segmentation (Porymap 512-metatile / 1024-tile tileset limits)
# ------------------------------------------------------------------

type
  SegmentPlan* = object
    blocks*: seq[Block]   ## blocks belonging to this segment (sheet order)
    startBlock*: int      ## index of the segment's first blk in the sheet
    uniqueTiles*: int     ## unique 8×8 subtiles written to its tiles.png

proc computeSegments*(sheet: Tilesheet): seq[SegmentPlan] =
  ## Split blocks into Porymap-safe segments: each ≤ 512 metatiles AND
  ## ≤ 1024 unique subtiles. Greedy first-fit walk in sheet order.
  var segments = newSeq[SegmentPlan]()
  var
    curBlocks = newSeq[Block]()
    curStart = 0
    curSeen = initHashSet[string]()
    curTiles = 0
    isOpen = false

  template closeCur() =
    if isOpen and curBlocks.len > 0:
      segments.add SegmentPlan(blocks: curBlocks, startBlock: curStart,
                               uniqueTiles: curTiles)
    isOpen = false
    curBlocks = newSeq[Block]()
    curSeen = initHashSet[string]()
    curTiles = 0

  for i in 0 ..< sheet.blocks.len:
    let blk = sheet.blocks[i]
    let slot = blk.palette
    var patchKeys: array[8, string]
    var pi = 0
    for layerQ in [extractLayerPatches(blk.bottom), extractLayerPatches(blk.top)]:
      for q in 0 ..< 4:
        patchKeys[pi] = patchKey(slot, layerQ[q])
        inc pi
    var fresh = 0
    for k in patchKeys:
      if not isOpen or not curSeen.contains(k): inc fresh
    let wouldOverflowTiles = isOpen and curTiles + fresh > MaxTilesPerSegment
    let wouldOverflowMetatiles = isOpen and curBlocks.len >= MaxMetatilesPerSegment
    if wouldOverflowTiles or wouldOverflowMetatiles:
      closeCur()
    if not isOpen:
      curStart = i
      isOpen = true
    curBlocks.add blk
    for k in patchKeys:
      if not curSeen.contains(k):
        curSeen.incl k
        inc curTiles
    if curBlocks.len >= MaxMetatilesPerSegment:
      closeCur()
  closeCur()
  result = segments

# ------------------------------------------------------------------
# Binary builders
# ------------------------------------------------------------------

proc toLe16(v: int): array[2, uint8] =
  [uint8(v and 0xff), uint8((v shr 8) and 0xff)]

proc buildMetatilesBin*(blocks: openArray[Block], table: SubtileTable): seq[uint8] =
  ## 16 bytes per blk: bottom TL,TR,BL,BR then top, u16 LE
  ## tile | xflip<<10 (never set) | yflip<<11 (never set) | palette<<12.
  result = newSeq[uint8](blocks.len * 16)
  for i, blk in blocks:
    let palBits = (blk.palette and 0xf) shl 12
    for w in 0 ..< 8:
      let word = (if i * 8 + w < table.refs.len: table.refs[i * 8 + w] else: 0) and 0x3ff
      let v = toLe16(word or palBits)
      result[i * 16 + w * 2] = v[0]
      result[i * 16 + w * 2 + 1] = v[1]

proc buildAttributesBin*(blocks: openArray[Block]): seq[uint8] =
  ## 2 bytes per blk: behavior(9b) | layerType<<9 | encounter<<11 | terrain<<12.
  result = newSeq[uint8](blocks.len * 2)
  for i, b in blocks:
    let behavior = resolveBehavior(b.behavior) and 0x1ff
    let v = behavior or (b.layerType shl 9) or (if b.encounter: 1 shl 11 else: 0) or
            ((b.terrain and 7) shl 12)
    let le = toLe16(v)
    result[i * 2] = le[0]
    result[i * 2 + 1] = le[1]

proc buildLabelsJson*(name: string, blocks: openArray[Block]): string =
  ## Labels for one segment; id is the metatile index WITHIN the tileset.
  ## JSON.stringify(out, null, 4)-exact: <NAME>_<LABEL> keys with
  ## non-[A-Z0-9_] runs collapsed to a single underscore.
  var objFields = newSeq[tuple[key: string, val: JVal]]()
  for i, b in blocks:
    let lbl = b.label.strip()
    if lbl.len == 0: continue
    var cleaned = newStringOfCap(lbl.len)
    var lastUnderscore = false
    for ch in lbl.toUpperAscii():
      if ch in {'A'..'Z', '0'..'9', '_'}:
        cleaned.add ch
        lastUnderscore = ch == '_'
      else:
        if not lastUnderscore:
          cleaned.add '_'
          lastUnderscore = true
    if cleaned.len == 0: cleaned = "_"
    objFields.add (name.toUpperAscii() & "_" & cleaned,
                   jObj(@[("id", jInt(i)), ("position", jStr("bottom"))]))
  jsDump(jObj(objFields), 4)

# ------------------------------------------------------------------
# tiles.png / palettes.json / .pal
# ------------------------------------------------------------------

proc buildTilesPng*(table: SubtileTable, slots: array[16, seq[GbaColor]]): string =
  ## Draw the deduped subtiles; each patch is coloured with ITS palette
  ## slot's colours. 16 subtiles per 128px row.
  let rows = max(1, ceilDiv(table.patches.len, SubtileColumns))
  var img = RgbaImage(
    width: SubtileColumns * SubtilePx,
    height: rows * SubtilePx,
    data: newString(SubtileColumns * SubtilePx * rows * SubtilePx * 4),
  )
  for i, patch in table.patches:
    let dx = (i mod SubtileColumns) * SubtilePx
    let dy = (i div SubtileColumns) * SubtilePx
    let palette = if table.slots[i] < 16: slots[table.slots[i]] else: slots[0]
    for y in 0 ..< SubtilePx:
      for x in 0 ..< SubtilePx:
        let idx = int(patch[y * SubtilePx + x])
        let c = if idx < palette.len: palette[idx] else: palette[0]
        let (r, g, b) = gbaToRgb8(c)
        let o = ((dy + y) * img.width + (dx + x)) * 4
        img.data[o] = char(uint8(r))
        img.data[o + 1] = char(uint8(g))
        img.data[o + 2] = char(uint8(b))
        img.data[o + 3] = char(255'u8)
  img.encodePngRgba()

proc buildPalettesJsonSlots*(slots: array[16, seq[GbaColor]]): string =
  ## palettes.json slots array (Porymap modern JSON format),
  ## JSON.stringify(_, null, 4)-exact.
  var slotArr = newSeq[JVal]()
  for palette in slots:
    var entries = newSeq[JVal]()
    for c in palette:
      let (r, g, b) = gbaToRgb8(c)
      entries.add jArr(@[jInt(r), jInt(g), jInt(b)])
    slotArr.add jObj(@[("palette", jArr(entries))])
  jsDump(jArr(slotArr), 4)

proc jascPal*(palette: openArray[GbaColor]): string =
  var lines = @["JASC-PAL", "0100", "16"]
  for i in 0 ..< 16:
    let c = if i < palette.len: palette[i] else: TransparentColor
    let (r, g, b) = gbaToRgb8(c)
    lines.add($r & " " & $g & " " & $b)
  lines.join("\n")

# ------------------------------------------------------------------
# Per-segment file set
# ------------------------------------------------------------------

type
  SegmentArtifacts* = object
    tilesPng*: string
    metatilesBin*: seq[uint8]
    attributesBin*: seq[uint8]
    labelsJson*: string
    uniqueTiles*: int

proc buildSegmentArtifacts*(segName: string, blocks: openArray[Block],
                            slots: array[16, seq[GbaColor]]): SegmentArtifacts =
  let table = buildSubtileTableFromBlocks(blocks)
  result = SegmentArtifacts(
    tilesPng: buildTilesPng(table, slots),
    metatilesBin: buildMetatilesBin(blocks, table),
    attributesBin: buildAttributesBin(blocks),
    labelsJson: buildLabelsJson(segName, blocks),
    uniqueTiles: table.patches.len,
  )

proc addSegmentFiles(entries: var OrderedTable[string, string], folder: string,
                     artifacts: SegmentArtifacts, slots: array[16, seq[GbaColor]]) =
  entries[folder & "/tiles.png"] = artifacts.tilesPng
  entries[folder & "/metatiles.bin"] = binStr(artifacts.metatilesBin)
  entries[folder & "/metatile_attributes.bin"] = binStr(artifacts.attributesBin)
  entries[folder & "/metatile_labels.json"] = artifacts.labelsJson
  entries[folder & "/palettes.json"] = buildPalettesJsonSlots(slots)
  for i in 0 ..< 16:
    entries[folder & "/palettes/" & ($i).align(2, '0') & ".pal"] = jascPal(slots[i])
  entries[folder & "/palettes/"] = "" # folder entry (JSZip parity)

# ------------------------------------------------------------------
# README (inside the ZIP)
# ------------------------------------------------------------------

proc tilesetJsonGuidance(name: string, metatiles, tileRows: int): string =
  "3. Open the existing `tileset.json` in that folder (copy one from an existing tileset as a template) and confirm:\n" &
  "   - `\"isSecondary\"` matches your folder,\n" &
  "   - `\"tilesImage\"`: `\"data/tilesets/primary/general/" & name & "/tiles.png\"`,\n" &
  "   - `\"metatilesFile\"` and `\"metatileAttributesFile\"` point to the .bin files above,\n" &
  "   - `\"numTiles\"` = 16 × " & $tileRows & " = " & $(SubtileColumns * tileRows) &
    " (one entry per 8×8 subtile slot in tiles.png),\n" &
  "   - `\"numMetatiles\"` = " & $metatiles & ",\n" &
  "   - `\"numPalettes\"` = 16."

proc buildReadme(name: string, sheet: Tilesheet, segments: openArray[SegmentPlan],
                 artifacts: openArray[SegmentArtifacts],
                 hasPrefabs = false): string =
  let segmented = segments.len > 1
  let totalTiles = artifacts.mapIt(it.uniqueTiles).foldl(a + b, 0)
  let multiPalette = sheet.groups.len > 0

  var contents = newSeq[string]()
  if segmented:
    var segNames = newSeq[string]()
    for i in 0 ..< segments.len:
      segNames.add "`segments/" & name & "_" & ($i).align(2, '0') & "/`"
    contents.add "- " & segNames.join(", ") & " — one self-contained Porymap tileset per folder (the sheet exceeds pokeemerald's " &
      $MaxMetatilesPerSegment & "-metatile limit, so it is split into " & $segments.len & " segments)"
    contents.add "- Each segment folder contains its own `tiles.png`, `palettes.json`, `palettes/*.pal`, `metatiles.bin`, `metatile_attributes.bin`, `metatile_labels.json`"
  else:
    contents.add "- `tiles.png`        — tilesheet image, " & $SubtileColumns & " hardware 8×8 subtiles per row (128px wide, 4bpp)"
    contents.add if multiPalette:
      "- `palettes.json`    — 16 palette slots in Porymap's modern JSON format (slot i holds colour group i's palette; slots without a group mirror slot 0)"
      else:
      "- `palettes.json`    — 16 palette slots in Porymap's modern JSON format (slot 0 is your palette; slots 1-15 mirror it)"
    contents.add "- `palettes/00.pal…15.pal` — JASC-PAL copies for legacy tooling"
    contents.add "- `metatiles.bin`    — " & $sheet.blocks.len & " metatiles (16 bytes each: bottom TL,TR,BL,BR then top, u16 LE: tile[10b] | xflip[10] | yflip[11] | palette[12-15]" &
      (if multiPalette: " = the blk's colour-group palette slot; this export never emits flip bits)" else: "; this export never emits flip bits and always uses palette 0)")
    contents.add "- `metatile_attributes.bin` — " & $sheet.blocks.len &
      " u16 LE entries: behavior[0-8] | layerType[9-10] | encounter[11] | terrain[12-14]"
    contents.add "- `metatile_labels.json`    — Porymap metatile labels"
  if hasPrefabs:
    contents.add "- `prefabs.json` — prefab definitions; metatiles stamped from a prefab are labeled `<NAME>_<row>_<col>` in `metatile_labels.json`"
  contents.add "- `studio_meta.json` — full GBA Tileset Studio v2 project (16×16 blocks; re-import the ZIP to keep editing everything as one project)"

  var notes = newSeq[string]()
  notes.add "- Metatiles are edited as 16×16 pixels (two 16×16 index layers) — exactly what Porymap shows as a metatile."
  if segmented:
    notes.add "- pokeemerald caps a tileset at " & $MaxMetatilesPerSegment & " metatiles and " & $MaxTilesPerSegment &
      " tiles; your " & $sheet.blocks.len & " metatiles were split into " & $segments.len &
      " segments (" & $totalTiles & " unique subtiles total). Segment boundaries fall in sheet order, so segment N+1 continues where segment N stopped."
    notes.add "- Metatile ids continue across segments: segment 1 starts at metatile id " &
      (if segments.len > 1: $segments[1].startBlock else: "0") & " of the full project."
  else:
    notes.add "- Identical 8×8 subtiles (including all-blank quadrants) are deduplicated: tiles.png holds " &
      $artifacts[0].uniqueTiles & " unique tiles, and `metatiles.bin` references them by index. Expect tiles.png to be shorter than \"one row per metatile\"."
  notes.add "- Palette index 0 is the transparent slot (magenta 255,0,255 in tiles.png)."
  notes.add "- Metatile labels become `<TILESET>_<LABEL>` constants via `metatile_labels.json` (per segment, ids are segment-relative)."
  notes.add "- Re-import this ZIP into GBA Tileset Studio to continue editing: `studio_meta.json` restores the full unsegmented project pixel-perfectly."
  if hasPrefabs:
    notes.add "- `prefabs.json` documents reusable multi-metatile structures; every metatile stamped from a prefab keeps its `<PREFAB>_<row>_<col>` label constant in `metatile_labels.json`."
  if multiPalette:
    notes.add ""
    notes.add "## Multi-palette export (colour groups)"
    notes.add ""
    notes.add "- This sheet uses " & $sheet.groups.len &
      " colour groups: every metatile's 8×8 subtiles reference one GBA palette slot via the palette bits (12-15) of its `metatiles.bin` ref words."
    notes.add "- `palettes.json` slot i holds colour group i's 16-color palette (slots without a group mirror slot 0); tiles.png draws each tile with its own slot's colours."
    notes.add "- Identical pixel patterns in different palette slots are exported as separate hardware tiles (they resolve to different colours on hardware)."

  let porymapStep = if segmented:
    "5. In Porymap, each segment appears as its own tileset after rebuilding (`make`); assign metatile behaviors/labels as usual."
    else:
    "5. In Porymap, the tileset appears after rebuilding (`make`); assign metatile behaviors/labels as usual."

  var installSteps = ""
  if segmented:
    var steps = newSeq[string]()
    for i in 0 ..< segments.len:
      let segName = name & "_" & ($i).align(2, '0')
      let tileRows = max(1, ceilDiv(artifacts[i].uniqueTiles, SubtileColumns))
      steps.add "### Segment " & $i & " — `" & segName & "` (" & $segments[i].blocks.len &
        " metatiles, " & $artifacts[i].uniqueTiles & " tiles)\n\n" &
        "1. Create the folder `data/tilesets/primary/general/" & segName & "/` (or secondary/... as appropriate).\n" &
        "2. Copy everything from `segments/" & segName & "/` into it.\n" &
        tilesetJsonGuidance(segName, segments[i].blocks.len, tileRows) & "\n" &
        "4. Register a tileset header (e.g. `gTileset_" & segName & "`) in `src/data/tilesets/headers.h` and `headers.c`.\n"
    installSteps = steps.join("\n")
  else:
    let tileRows = max(1, ceilDiv(artifacts[0].uniqueTiles, SubtileColumns))
    installSteps = "1. Create the folder `data/tilesets/primary/general/" & name & "/` (or secondary/... as appropriate).\n" &
      "2. Copy `tiles.png`, `palettes.json`, `metatiles.bin`, `metatile_attributes.bin` into it.\n" &
      tilesetJsonGuidance(name, sheet.blocks.len, tileRows) & "\n" &
      "4. Update `src/data/tilesets/headers.h` (or the expansion equivalent) with the tileset header if adding a brand-new tileset, then add it to `src/data/tilesets/headers.c`."

  result = "# " & name & " — Porymap tileset export (pokeemerald / pokeemerald-expansion)\n\n" &
    "Generated by GBA Tileset Studio (16×16 editing model).\n\n" &
    "## Contents\n" & contents.join("\n") & "\n\n" &
    "## How to install into pokeemerald\n" & installSteps & "\n" & porymapStep & "\n\n" &
    "## Notes\n" & notes.join("\n") & "\n"

# ------------------------------------------------------------------
# studio_meta.json (full project for ZIP round-trip)
# ------------------------------------------------------------------


proc sheetStudioMetaJson*(cleanName: string, sheet: Tilesheet): string =
  ## `{version: 2, name, sheet}` — JSON.stringify(_, null, 2)-exact, same
  ## shape the web app writes so its ZIP import restores everything.
  ## The top-level name is the SANITIZED project name (TS parity: `clean`).
  proc colorObj(c: GbaColor): JVal =
    jObj(@[("r", jInt(c.r)), ("g", jInt(c.g)), ("b", jInt(c.b))])
  var paletteArr = newSeq[JVal]()
  for c in sheet.palette:
    paletteArr.add colorObj(c)
  var groupsArr = newSeq[JVal]()
  for g in sheet.groups:
    var gpal = newSeq[JVal]()
    for c in g.palette:
      gpal.add colorObj(c)
    var ids = newSeq[JVal]()
    for id in g.blockIds:
      ids.add jInt(id)
    groupsArr.add jObj(@[("id", jInt(g.id)), ("name", jStr(g.name)),
                         ("palette", jArr(gpal)), ("blockIds", jArr(ids))])
  var blocksArr = newSeq[JVal]()
  for b in sheet.blocks:
    var bottom = newSeq[JVal]()
    for p in b.bottom: bottom.add jInt(int(p))
    var top = newSeq[JVal]()
    for p in b.top: top.add jInt(int(p))
    var bf = newSeq[tuple[key: string, val: JVal]]()
    bf.add ("id", jInt(b.id))
    bf.add ("label", jStr(b.label))
    bf.add ("behavior", jStr(b.behavior))
    bf.add ("layerType", jInt(b.layerType))
    bf.add ("encounter", jBool(b.encounter))
    bf.add ("terrain", jInt(b.terrain))
    bf.add ("priority", jBool(b.priority))
    bf.add ("background", jBool(b.background))
    bf.add ("bottom", jArr(bottom))
    bf.add ("top", jArr(top))
    # TS parity: `palette` is assigned AFTER block construction in the store,
    # so JSON.stringify emits it AFTER top — keep the same byte order.
    if b.palette != 0:
      bf.add ("palette", jInt(b.palette))
    blocksArr.add jObj(bf)
  var sheetFields = newSeq[tuple[key: string, val: JVal]]()
  sheetFields.add ("name", jStr(sheet.name))
  sheetFields.add ("columns", jInt(sheet.columns))
  sheetFields.add ("rows", jInt(sheet.rows))
  sheetFields.add ("palette", jArr(paletteArr))
  sheetFields.add ("blocks", jArr(blocksArr))
  # TS parity: groups are assigned after sheet construction (import flow /
  # grouping dialog), so JSON.stringify emits them AFTER blocks.
  if groupsArr.len > 0:
    sheetFields.add ("groups", jArr(groupsArr))
  jsDump(jObj(@[("version", jInt(2)), ("name", jStr(cleanName)),
                ("sheet", jObj(sheetFields))]), 2)

# ------------------------------------------------------------------
# prefabs.json (root-level prefab manifest)
# ------------------------------------------------------------------

proc buildPrefabsJson*(prefabs: openArray[Prefab]): string =
  ## How prefabs map to labeled metatiles — JSON.stringify(_, null, 2)-exact
  ## (an absent source serializes as JSON null, like the TS `p.source ?? null`).
  var items = newSeq[JVal]()
  for p in prefabs:
    var fields = newSeq[tuple[key: string, val: JVal]]()
    fields.add ("name", jStr(p.name))
    fields.add ("cols", jInt(p.cols))
    fields.add ("rows", jInt(p.rows))
    fields.add ("source", if p.source.len > 0: jStr(p.source) else: jNullVal())
    fields.add ("note", jStr("prefab definition; metatiles stamped from this " &
      "prefab are labeled <NAME>_<row>_<col> in metatile_labels.json"))
    items.add jObj(fields)
  jsDump(jObj(@[("version", jInt(1)), ("prefabs", jArr(items))]), 2)

# ------------------------------------------------------------------
# Per-colour-group tileset folders (groupSplit layout)
# ------------------------------------------------------------------

type
  GroupFolderPlan* = object
    folderName*: string        ## sanitized, unique under groups/
    group*: ColorGroup
    members*: seq[Block]       ## member blocks in sheet order (ids re-base)
    palette*: seq[GbaColor]    ## this folder's slot-0 palette

  GroupFolderInfo* = object
    folderName*: string
    groupName*: string
    metatiles*: int
    tiles*: int                ## unique subtiles total (summed per segment)
    segments*: int             ## 1 = files sit directly in the group folder
    originalIds*: seq[int]     ## original sheet metatile ids, re-based order

proc planGroupFolders*(sheet: Tilesheet): tuple[plans: seq[GroupFolderPlan],
                                                 warnings: seq[string]] =
  ## One plan per colour group that actually owns blocks. Members are claimed
  ## via the group's blockIds AND a matching Block.palette slot (guards stale
  ## memberships); blocks whose palette is 0 are only exported when colour
  ## group 0 claims them — everything else is skipped by group export.
  ## Hi-colour groups (> 15 opaque colours) cannot be a single-palette
  ## tileset: members are remapped onto the top-15 palette and every folder
  ## where that happened is warned about — the studio copy stays exact.
  var usedNames = initHashSet[string]()
  for group in sheet.groups:
    if group.blockIds.len == 0: continue
    var members = newSeq[Block]()
    for b in sheet.blocks:
      if group.blockIds.contains(b.id) and b.palette == group.id:
        members.add b
    if members.len == 0: continue # empty / unclaimed group -> no folder
    # Group 0 = primary palette slot: its blocks' indices are sheet-relative.
    let srcPal = if group.id == 0: sheet.palette else: group.palette
    var palette = normalizePalette16(srcPal, sheet.palette)
    if opaqueCount(srcPal) > 15:
      # hi-colour group: cap the folder palette to the top-15 and remap
      palette = capPalette(srcPal, 15)
      var shifted = 0
      for mi in 0 ..< members.len:
        shifted += countShiftedPixels(members[mi].bottom, srcPal, palette)
        shifted += countShiftedPixels(members[mi].top, srcPal, palette)
        members[mi].bottom = remapLayerToPalette(members[mi].bottom, srcPal, palette)
        members[mi].top = remapLayerToPalette(members[mi].top, srcPal, palette)
      result.warnings.add "Group folder \"" & group.name & "\" uses " &
        $opaqueCount(srcPal) & " opaque colours — capped to its top 15 for " &
        "the single-palette folder (" & $shifted & " shifted pixels)."
    var folderName = sanitizeTilesetName(group.name)
    if folderName.len == 0: folderName = "palette_" & $(group.id + 1)
    if folderName in usedNames: folderName = folderName & "_" & $group.id
    while folderName in usedNames: folderName = folderName & "_x"
    usedNames.incl folderName
    result.plans.add GroupFolderPlan(folderName: folderName, group: group,
                                     members: members, palette: palette)

proc mirroredSlots(palette: seq[GbaColor]): array[16, seq[GbaColor]] =
  ## All-16-mirrors slots array for a single-palette tileset (group folders).
  let p = normalizePalette16(palette, palette)
  for i in 0 ..< 16: result[i] = p

proc writeGroupFolder(entries: var OrderedTable[string, string],
                      plan: GroupFolderPlan): GroupFolderInfo =
  ## Write one group's self-contained single-palette tileset folder. Every
  ## metatile is re-based to id 0..n-1 (group-member order) and references
  ## palette slot 0; groups exceeding the caps split into `_00`, `_01`…
  ## subfolders via the same computeSegments logic as the segmented layout.
  let root = "groups/" & plan.folderName
  var rebased = plan.members
  for b in rebased.mitems: b.palette = 0
  let tempSheet = Tilesheet(
    name: plan.folderName,
    columns: 8, # standard 8-block grid for a self-contained tileset
    rows: max(1, ceilDiv(rebased.len, 8)),
    palette: plan.palette,
    blocks: rebased,
  )
  let slots = mirroredSlots(plan.palette)
  let segments = computeSegments(tempSheet)
  var tiles = 0
  if segments.len == 1:
    let artifacts = buildSegmentArtifacts(plan.folderName, segments[0].blocks, slots)
    addSegmentFiles(entries, root, artifacts, slots)
    tiles = artifacts.uniqueTiles
  else:
    for i in 0 ..< segments.len:
      let segName = plan.folderName & "_" & ($i).align(2, '0')
      let artifacts = buildSegmentArtifacts(segName, segments[i].blocks, slots)
      addSegmentFiles(entries, root & "/_" & ($i).align(2, '0'), artifacts, slots)
      tiles += artifacts.uniqueTiles
  GroupFolderInfo(
    folderName: plan.folderName,
    groupName: plan.group.name,
    metatiles: rebased.len,
    tiles: tiles,
    segments: segments.len,
    originalIds: plan.members.mapIt(it.id),
  )

proc formatIdRanges*(ids: openArray[int]): string =
  ## '0-37, 44, 50-63' style compression for long id lists.
  if ids.len == 0: return "(none)"
  var sorted = @ids
  sorted.sort(system.cmp[int])
  var parts = newSeq[string]()
  var startVal = sorted[0]
  var prev = sorted[0]
  for idv in sorted[1 ..^ 1]:
    if idv == prev + 1:
      prev = idv
      continue
    parts.add(if startVal == prev: $startVal else: $startVal & "-" & $prev)
    startVal = idv
    prev = idv
  parts.add(if startVal == prev: $startVal else: $startVal & "-" & $prev)
  parts.join(", ")

proc buildGroupedReadme(name: string, sheet: Tilesheet,
                        infos: openArray[GroupFolderInfo],
                        hasPrefabs: bool): string =
  ## README for the groupSplit layout: one self-contained single-palette
  ## tileset folder per colour group, with the original <-> re-based id map.
  let totalSegments = infos.foldl(a + b.segments, 0)

  var contents = newSeq[string]()
  var folders = newSeq[string]()
  for g in infos: folders.add "`groups/" & g.folderName & "/`"
  contents.add "- " & folders.join(", ") &
    " — one self-contained single-palette Porymap tileset per colour group (" &
    $infos.len & " groups, " & $totalSegments &
    " tileset" & (if totalSegments == 1: "" else: "s") & " total)"
  contents.add "- Each group folder holds its own `tiles.png`, `palettes.json` (slot 0 = that group's palette; slots 1-15 mirror it), `palettes/00.pal…15.pal`, `metatiles.bin`, `metatile_attributes.bin`, `metatile_labels.json`"
  contents.add "- Groups exceeding pokeemerald's " & $MaxMetatilesPerSegment &
    "-metatile / " & $MaxTilesPerSegment &
    "-tile caps are further split into `_00`, `_01`… subfolders inside the group folder — one tileset each"
  if hasPrefabs:
    contents.add "- `prefabs.json` — prefab definitions; metatiles stamped from a prefab are labeled `<NAME>_<row>_<col>` in `metatile_labels.json`"
  contents.add "- `studio_meta.json` — the COMPLETE unsplit GBA Tileset Studio v2 project (all metatiles incl. every colour group; re-import the ZIP to keep editing everything as one multi-palette project)"

  var installSteps = newSeq[string]()
  for g in infos:
    let tileRows = max(1, ceilDiv(g.tiles, SubtileColumns))
    var lines = newSeq[string]()
    lines.add "### `groups/" & g.folderName & "/` — \u201C" & g.groupName &
      "\u201D (" & $g.metatiles & " metatiles, " & $g.tiles & " tiles" &
      (if g.segments > 1: ", " & $g.segments & " segments" else: "") & ")"
    lines.add ""
    lines.add "1. Create the folder `data/tilesets/primary/general/" &
      g.folderName & "/` (or secondary/... as appropriate)."
    lines.add "2. Copy everything from `groups/" & g.folderName & "/` into it."
    if g.segments > 1:
      lines.add "   - This group exceeded the " & $MaxMetatilesPerSegment &
        "-metatile / " & $MaxTilesPerSegment &
        "-tile caps and was split into `" & g.folderName & "_00`…`" &
        g.folderName & "_" & ($(g.segments - 1)).align(2, '0') &
        "` — copy each `_00`-style subfolder as its own tileset (metatile ids continue across subfolders)."
    lines.add "3. In `tileset.json`: `\"tilesImage\"` → `.../" & g.folderName &
      "/tiles.png`, `\"numMetatiles\"` = " & $g.metatiles &
      ", `\"numTiles\"` = 16 × " & $tileRows & " = " & $(SubtileColumns * tileRows) &
      ", `\"numPalettes\"` = 16, and point `\"metatilesFile\"` / `\"metatileAttributesFile\"` at the .bin files."
    lines.add "4. Register a tileset header (e.g. `gTileset_" & g.folderName &
      "`) in `src/data/tilesets/headers.h` and `headers.c`."
    lines.add "- Original → re-based metatile ids: original ids " &
      formatIdRanges(g.originalIds) & " map to re-based ids 0…" &
      $(g.metatiles - 1) & " in sheet order (`metatile_labels.json` is prefixed with `" &
      g.folderName.toUpperAscii() & "_`)."
    lines.add ""
    installSteps.add lines.join("\n")

  var notes = newSeq[string]()
  notes.add "- The source sheet uses " & $sheet.groups.len &
    " colour groups; each folder flattens ONE group into a conventional single-palette tileset: every `metatiles.bin` ref word uses palette slot 0, and slot 0 is that group's optimised 16-colour palette."
  notes.add "- Metatile ids are re-based per folder (0…n-1, group-member order); the mapping back to the original project ids is listed per group above."
  notes.add "- Metatiles whose palette slot is 0/undefined (the primary palette) are exported only when colour group 0 claims them; other ungrouped metatiles are not part of any group folder."
  if hasPrefabs:
    notes.add "- `prefabs.json` documents reusable multi-metatile structures; every metatile stamped from a prefab keeps its `<PREFAB>_<row>_<col>` label constant in `metatile_labels.json`."
  notes.add "- Re-import this ZIP into GBA Tileset Studio: `studio_meta.json` restores the full unsplit multi-palette project pixel-perfectly."

  result = "# " & name & " — Porymap tileset export, split by colour group (pokeemerald / pokeemerald-expansion)\n\n" &
    "Generated by GBA Tileset Studio (16×16 editing model).\n\n" &
    "## Contents\n" & contents.join("\n") & "\n\n" &
    "## How to install into pokeemerald\n" & installSteps.join("\n") & "\n" &
    "In Porymap, each group folder appears as its own tileset after rebuilding (`make`); assign metatile behaviors/labels as usual.\n\n" &
    "## Colour groups / multi-palette notes\n" & notes.join("\n") & "\n"

# ------------------------------------------------------------------
# ZIP assembly
# ------------------------------------------------------------------

type
  PorymapExportOptions* = object
    ## Optional multi-palette / prefab switches for buildPorymapZip.
    groupSplit*: bool   ## one single-palette tileset folder per colour group
                        ## under groups/ (needs >1 group; falls back to the
                        ## standard layout otherwise)
    prefabs*: seq[Prefab]  ## non-empty -> root-level prefabs.json

  ExportResult* = object
    zipBytes*: string
    fileName*: string
    segments*: int       ## tilesets written (groupSplit counts every folder)
    groups*: int         ## colour-group folders written (groupSplit only)
    warnings*: seq[string]
    lossless*: bool

proc buildPorymapZip*(name: string, sheet: Tilesheet,
                      opts = PorymapExportOptions()): ExportResult =
  ## Build the Porymap-ready ZIP entirely in memory. Default opts keep the
  ## fixed v1.2 layout (flat or segments/) — options only ADD behaviour.
  let clean = sanitizeTilesetName(name)
  var entries = initOrderedTable[string, string]()
  let hasPrefabs = opts.prefabs.len > 0
  let prefabsJson = if hasPrefabs: buildPrefabsJson(opts.prefabs) else: ""

  # ---- groupSplit layout: one single-palette tileset folder per group ----
  if opts.groupSplit and sheet.groups.len > 1:
    let (plans, groupWarnings) = planGroupFolders(sheet)
    if plans.len > 0:
      var infos = newSeq[GroupFolderInfo]()
      for plan in plans:
        infos.add writeGroupFolder(entries, plan)
      entries["studio_meta.json"] = sheetStudioMetaJson(clean, sheet)
      if hasPrefabs: entries["prefabs.json"] = prefabsJson
      entries["README.md"] = buildGroupedReadme(clean, sheet, infos, hasPrefabs)
      return ExportResult(
        zipBytes: createZipArchive(entries),
        fileName: clean & "_porymap.zip",
        segments: infos.foldl(a + b.segments, 0),
        groups: infos.len,
        warnings: groupWarnings,
        lossless: groupWarnings.len == 0,
      )
    # every group empty -> fall through to the standard layout

  # ---- standard layout: flat root (single segment) or segments/ folders ----
  # Honest slot planning: exact groups → 16 physical slots with explicit,
  # per-group warnings when the GBA format forces a colour decision.
  let plan = planSlotMapping(sheet)
  let slots = plan.slots
  var exportSheet = sheet
  exportSheet.blocks = plan.blocks
  let segments = computeSegments(exportSheet)
  var artifacts = newSeq[SegmentArtifacts]()
  for i in 0 ..< segments.len:
    let segName = clean & "_" & ($i).align(2, '0')
    artifacts.add buildSegmentArtifacts(segName, segments[i].blocks, slots)

  if segments.len == 1:
    # flat layout — identical to a non-segmented export (round-trip safe)
    entries["tiles.png"] = artifacts[0].tilesPng
    entries["palettes.json"] = buildPalettesJsonSlots(slots)
    for i in 0 ..< 16:
      entries["palettes/" & ($i).align(2, '0') & ".pal"] = jascPal(slots[i])
    entries["palettes/"] = "" # folder entry (JSZip parity)
    entries["metatiles.bin"] = binStr(artifacts[0].metatilesBin)
    entries["metatile_attributes.bin"] = binStr(artifacts[0].attributesBin)
    entries["metatile_labels.json"] = artifacts[0].labelsJson
  else:
    # segmented layout — one self-contained tileset folder per segment
    for i in 0 ..< segments.len:
      let segName = clean & "_" & ($i).align(2, '0')
      addSegmentFiles(entries, "segments/" & segName, artifacts[i], slots)

  if hasPrefabs: entries["prefabs.json"] = prefabsJson
  entries["studio_meta.json"] = sheetStudioMetaJson(clean, sheet)
  entries["README.md"] = buildReadme(clean, sheet, segments, artifacts, hasPrefabs)

  result = ExportResult(
    zipBytes: createZipArchive(entries),
    fileName: clean & "_porymap.zip",
    segments: segments.len,
    groups: 0,
    warnings: plan.warnings,
    lossless: plan.lossless,
  )

proc exportStats*(sheet: Tilesheet): seq[string] =
  ## Quick stats for the export dialog.
  let segments = computeSegments(sheet)
  var usedColors = initHashSet[int]()
  for blk in sheet.blocks:
    for p in blk.bottom: usedColors.incl int(p)
    for p in blk.top: usedColors.incl int(p)
  var bgrValues = initHashSet[int]()
  for c in sheet.palette: bgrValues.incl bgr15(c)
  var totalTiles = 0
  for seg in segments: totalTiles += seg.uniqueTiles
  result = @[
    $sheet.columns & "x" & $sheet.rows & " tiles (" & $sheet.blocks.len & " metatiles)",
    $totalTiles & " unique 8×8 subtiles (" & $(sheet.blocks.len * 8) & " quadrant refs)",
    $usedColors.len & " palette indices used",
    $bgrValues.len & " unique 15-bit colors",
  ]
  if segments.len > 1:
    result.add "(!) " & $segments.len & " Porymap segments (max " &
      $MaxMetatilesPerSegment & " metatiles/tileset)"
  else:
    result.add $sheet.blocks.len & "/" & $MaxMetatilesPerSegment &
      " of the Porymap metatile limit used"
  if sheet.palette.len > 16:
    result.add "(!) raw / unindexed import - " & $opaqueCount(sheet.palette) &
      " colours in the primary palette (a GBA slot holds 15); export warns and maps honestly"
  if sheet.groups.len > 0:
    var hiColor = 0
    for g in sheet.groups:
      if opaqueCount(g.palette) > 15: inc hiColor
    result.add $sheet.groups.len & " exact colour group" &
      (if sheet.groups.len == 1: "" else: "s") & " — " &
      (if hiColor > 0: $hiColor & " hi-colour (kept verbatim in-studio)"
       else: "all GBA-palette sized")
    if sheet.groups.len > 16 or hiColor > 0:
      let plan = planSlotMapping(sheet)
      result.add if plan.lossless:
        "(ok) slot mapping keeps every colour bit-exact"
        else:
        "(!) GBA slot mapping shifts colours — " & $plan.warnings.len &
          " explicit note" & (if plan.warnings.len == 1: "" else: "s") &
          " (per-group split export stays lossless)"
    else:
      result.add "(ok) fits the 16 GBA palette slots 1:1 — lossless export"
