## Tilesheet editing operations — port of the zustand store actions in
## `src/store/studio.ts` (copy/paste/flip/delete/rows/paint/fill) plus the
## import slicing helpers (`blocksFromIndexed`) and empty-blk cleanup.
## Also the JSON codec for sheets: the exact `.tilesetproj` block/sheet
## serialization (shared by the project format and sub-tilesets so the two
## can never drift).
import std/[strutils, sets, sequtils, tables, json, base64]
import types, color, ciede

proc padPalette16*(p: openArray[GbaColor]): seq[GbaColor] =
  ## Primary-palette shape: exactly 16 entries, missing tail filled with the
  ## transparent colour (store `padPalette16`).
  result = newSeqWith(16, TransparentColor)
  for i in 0 ..< min(16, p.len):
    result[i] = p[i]

proc normalizeGroupPalette*(p: openArray[GbaColor]): seq[GbaColor] =
  ## Group palettes stay EXACT: shorter palettes are padded up to the 16-entry
  ## hardware shape with transparent fillers, hi-colour palettes (> 16 entries)
  ## are preserved verbatim — padding never truncates a colour (store
  ## `normalizeGroupPalette`).
  result = newSeq[GbaColor](p.len)
  for i in 0 ..< p.len: result[i] = p[i]
  while result.len < 16: result.add TransparentColor

proc flipIndices*(pixels: openArray[uint8], edge: int, hflip, vflip: bool): seq[uint8] =
  ## Apply optional H/V flips to a square index array (`edge` = array edge).
  result = newSeq[uint8](pixels.len)
  for y in 0 ..< edge:
    for x in 0 ..< edge:
      let sx = if hflip: edge - 1 - x else: x
      let sy = if vflip: edge - 1 - y else: y
      result[y * edge + x] = pixels[sy * edge + sx]

proc removeEmptyBlocks*(blocks: openArray[Block]): tuple[blocks: seq[Block], removedIds: seq[int]] =
  ## Drop fully-transparent blocks and re-index the survivors in sheet order.
  var kept = newSeq[Block]()
  var removedIds = newSeq[int]()
  for b in blocks:
    var empty = true
    for p in b.bottom:
      if p != 0: empty = false; break
    if empty:
      for p in b.top:
        if p != 0: empty = false; break
    if empty: removedIds.add b.id else: kept.add b
  for i in 0 ..< kept.len:
    kept[i].id = i  # re-index survivors in sheet order
  result = (kept, removedIds)

proc nextBlockId*(blocks: openArray[Block]): int =
  for b in blocks: result = max(result, b.id + 1)

proc blocksFromIndexed*(indexed: openArray[uint8], width, height, imgCols, columns: int): seq[Block] =
  ## Slice an indexed pixel map into 16×16 bottom layers (+ empty top layers).
  ## Image cells (imgCols per image row) are packed row-major into sheet rows
  ## of `columns` blocks — narrower images get a narrower sheet, wider ones
  ## wrap at 8 like v1.
  let imgRows = max(1, ceilDiv(max(height, 1), BlockPx))
  let totalImgBlocks = imgCols * imgRows
  let sheetRows = ceilDiv(totalImgBlocks, columns)
  result = newSeq[Block](sheetRows * columns)
  for s in 0 ..< result.len:
    let icol = s mod imgCols
    let irow = s div imgCols
    let bx = icol * BlockPx
    let by = irow * BlockPx
    var bottom = blankLayer()
    for y in 0 ..< BlockPx:
      let sy = by + y
      if sy >= height: break
      for x in 0 ..< BlockPx:
        let sx = bx + x
        if sx >= width: break
        bottom[y * BlockPx + x] = indexed[sy * width + sx]
    var b = newBlankBlock(s)
    b.label = ""
    b.bottom = bottom
    result[s] = b

proc blocksFromIndexedPals*(indexed: openArray[uint8], width, height, imgCols,
                            columns: int,
                            cellPalettes: openArray[int]): seq[Block] =
  ## `blocksFromIndexed` with an optional per-image-cell palette-slot map
  ## (smart grouped indexing): cell s renders with group palette
  ## `cellPalettes[s]` (0 = primary). Port of the 6th parameter of the
  ## store's blocksFromIndexed.
  result = blocksFromIndexed(indexed, width, height, imgCols, columns)
  if cellPalettes.len == 0: return
  for s in 0 ..< result.len:
    if s < cellPalettes.len:
      result[s].palette = max(0, cellPalettes[s])

# ------------------------------------------------------------------
# Painting
# ------------------------------------------------------------------

proc remapIntoBlockPalette*(sheet: Tilesheet, activeColor: int,
                            targetPalette: openArray[GbaColor],
                            selectedBlock: Block): int =
  ## Map a colour index from the SELECTED blk's effective palette into
  ## `targetPalette` (nearest ΔE00) so a picked index never corrupts a blk
  ## whose palette is shorter.
  if activeColor < targetPalette.len: return activeColor
  let pal = effectivePalette(sheet, selectedBlock)
  if pal.len <= 1: return 0
  let srcColor = pal[min(activeColor, pal.len - 1)]
  var best = 1
  var bestD = Inf
  for j in 1 ..< targetPalette.len:
    let t = targetPalette[j]
    let d = gbaDeltaE(srcColor, t)
    if d < bestD:
      bestD = d
      best = j
  if targetPalette.len > 1: best else: 0

proc paintBlockPixel*(sheet: var Tilesheet, blockIndex: int, px, py: int,
                      tool: ToolKind, activeColor: int,
                      activeLayer: BlockLayerKind): int =
  ## Paint / erase / pick / fill one pixel. Returns the new active color for
  ## the picker tool, -1 otherwise. Caller pushes undo history on != -1 write.
  if blockIndex < 0 or blockIndex >= sheet.blocks.len: return -1
  if px < 0 or px > BlockPx - 1 or py < 0 or py > BlockPx - 1: return -1
  let i = py * BlockPx + px
  var blk = sheet.blocks[blockIndex]
  let targetPalette = effectivePalette(sheet, blk)

  case tool
  of pencil:
    let writeColor = remapIntoBlockPalette(sheet, activeColor, targetPalette, sheet.blocks[blockIndex])
    if blk.layerOf(activeLayer)[i] == uint8(writeColor): return -1
    blk.layerOf(activeLayer)[i] = uint8(writeColor)
    sheet.blocks[blockIndex] = blk
    result = -1
  of eraser:
    if blk.layerOf(activeLayer)[i] == 0: return -1
    blk.layerOf(activeLayer)[i] = 0
    sheet.blocks[blockIndex] = blk
    result = -1
  of picker:
    # composite pick: top non-zero wins
    let topPx = blk.top[i]
    result = if topPx != 0: int(topPx) else: int(blk.bottom[i])
  of fill:
    let writeColor = remapIntoBlockPalette(sheet, activeColor, targetPalette, sheet.blocks[blockIndex])
    var pixels = blk.layerOf(activeLayer)
    let target = pixels[i]
    if target == uint8(writeColor): return -1
    var stack = @[i]
    var seen = newSeq[bool](LayerPixels)
    while stack.len > 0:
      let cur = stack.pop()
      if seen[cur]: continue
      seen[cur] = true
      if pixels[cur] != target: continue
      pixels[cur] = uint8(writeColor)
      let x = cur mod BlockPx
      let y = cur div BlockPx
      if x > 0: stack.add(cur - 1)
      if x < BlockPx - 1: stack.add(cur + 1)
      if y > 0: stack.add(cur - BlockPx)
      if y < BlockPx - 1: stack.add(cur + BlockPx)
    blk.layerOf(activeLayer) = pixels
    sheet.blocks[blockIndex] = blk
    result = -1

proc fillBlockLayer*(sheet: var Tilesheet, blockIndex: int, colorIndex: int,
                     activeLayer: BlockLayerKind) =
  ## Fill the whole active layer with one color index.
  if blockIndex < 0 or blockIndex >= sheet.blocks.len: return
  var blk = sheet.blocks[blockIndex]
  let targetPalette = effectivePalette(sheet, blk)
  let color = remapIntoBlockPalette(sheet, colorIndex, targetPalette, sheet.blocks[blockIndex])
  var layer = blankLayer()
  for i in 0 ..< layer.len: layer[i] = uint8(color)
  blk.layerOf(activeLayer) = layer
  sheet.blocks[blockIndex] = blk

proc clearBlockLayer*(sheet: var Tilesheet, blockIndex: int, layer: BlockLayerKind) =
  if blockIndex < 0 or blockIndex >= sheet.blocks.len: return
  sheet.blocks[blockIndex].layerOf(layer) = blankLayer()

# ------------------------------------------------------------------
# Clipboard (rect selections of blocks)
# ------------------------------------------------------------------

type
  ClipBlock* = object
    bottom*, top*: seq[uint8]

  Clipboard* = object
    cols*: int
    blocks*: seq[ClipBlock]

proc copySelection*(sheet: Tilesheet, indices: openArray[int]): Clipboard =
  ## Copy the bounding rect of `indices` (row-major, sheet columns wide).
  if sheet.blocks.len == 0 or indices.len == 0: return
  var r1 = high(int); var r2 = 0
  var c1 = high(int); var c2 = 0
  for idx in indices:
    if idx < 0 or idx >= sheet.blocks.len: continue
    let r = idx div sheet.columns
    let c = idx mod sheet.columns
    r1 = min(r1, r); r2 = max(r2, r)
    c1 = min(c1, c); c2 = max(c2, c)
  result.cols = c2 - c1 + 1
  for r in r1 .. r2:
    for c in c1 .. c2:
      let idx = r * sheet.columns + c
      if idx >= 0 and idx < sheet.blocks.len:
        result.blocks.add ClipBlock(bottom: sheet.blocks[idx].bottom, top: sheet.blocks[idx].top)
      else:
        result.blocks.add ClipBlock(bottom: blankLayer(), top: blankLayer())

proc pasteAt*(sheet: var Tilesheet, blockIndex: int, clip: Clipboard,
              flipH = false, flipV = false): int =
  ## Paste clip pixels row-major starting at blockIndex; target blocks keep
  ## their attributes. Returns the number of blocks pasted.
  if clip.blocks.len == 0: return 0
  let rows = ceilDiv(clip.blocks.len, max(clip.cols, 1))
  let startR = if blockIndex >= 0: blockIndex div sheet.columns else: 0
  let startC = if blockIndex >= 0: blockIndex mod sheet.columns else: 0
  var pasted = 0
  for r in 0 ..< rows:
    for c in 0 ..< clip.cols:
      let srcIdx = r * clip.cols + c
      if srcIdx >= clip.blocks.len: continue
      let tr = startR + r
      let tc = startC + c
      if tr < 0 or tc < 0 or tc >= sheet.columns: continue
      let dstIdx = tr * sheet.columns + tc
      if dstIdx < 0 or dstIdx >= sheet.blocks.len: continue
      sheet.blocks[dstIdx].bottom = flipIndices(clip.blocks[srcIdx].bottom, BlockPx, flipH, flipV)
      sheet.blocks[dstIdx].top = flipIndices(clip.blocks[srcIdx].top, BlockPx, flipH, flipV)
      inc pasted
  pasted

proc clearSelectionPixels*(sheet: var Tilesheet, indices: openArray[int]) =
  ## Zero BOTH pixel layers of the selection; attributes/labels are kept.
  for idx in indices:
    if idx < 0 or idx >= sheet.blocks.len: continue
    sheet.blocks[idx].bottom = blankLayer()
    sheet.blocks[idx].top = blankLayer()

proc deleteBlocks*(sheet: var Tilesheet, indices: openArray[int]): int =
  ## Remove blocks from the sheet entirely — survivors keep their ids
  ## (no renumber, Porymap ids stay meaningful). Returns deleted count;
  ## `selectionReset` receives the index the selection should move to.
  if sheet.blocks.len == 0: return 0
  var dead = newSeq[bool](sheet.blocks.len)
  var first = high(int)
  for idx in indices:
    if idx >= 0 and idx < sheet.blocks.len:
      dead[idx] = true
      first = min(first, idx)
  if first == high(int): return 0
  var kept = newSeq[Block]()
  for i, b in sheet.blocks:
    if not dead[i]: kept.add b
  sheet.blocks = kept
  sheet.rows = rowsFor(kept.len, BlockColumns)
  result = 0
  for d in dead:
    if d: inc result
  # caller adjusts selection; store hint on the sheet is not possible, so the
  # app computes nextSel = min(first, kept.len - 1) itself.

proc flipSelection*(sheet: var Tilesheet, indices: openArray[int], h, v: bool) =
  if not h and not v: return
  for idx in indices:
    if idx < 0 or idx >= sheet.blocks.len: continue
    sheet.blocks[idx].bottom = flipIndices(sheet.blocks[idx].bottom, BlockPx, h, v)
    sheet.blocks[idx].top = flipIndices(sheet.blocks[idx].top, BlockPx, h, v)

proc addBlankRow*(sheet: var Tilesheet) =
  ## Append one row of blank blocks (a full row of the SHEET's width — 8 for
  ## standard sheets). Rows are tracked with `sheet.columns`, never the
  ## 8-column default: narrow sheets (imports < 8 cells wide) must keep
  ## every block inside `columns * rows` or the sheet texture overflows.
  for i in 0 ..< sheet.columns:
    sheet.blocks.add newBlankBlock(sheet.blocks.len)
  sheet.rows = rowsFor(sheet.blocks.len, sheet.columns)

proc duplicateBlock*(sheet: var Tilesheet, blockIndex: int): int =
  ## Duplicate a blk right after itself; returns the new blk id, -1 on miss.
  if blockIndex < 0 or blockIndex >= sheet.blocks.len: return -1
  var copy = sheet.blocks[blockIndex]
  copy.id = nextBlockId(sheet.blocks)
  copy.label = copy.label & "_COPY"
  sheet.blocks.insert(copy, blockIndex + 1)
  sheet.rows = rowsFor(sheet.blocks.len, sheet.columns)
  copy.id


# ------------------------------------------------------------------
# palette remapping (shared by the exporter, grouping engine and the
# palette panel; exact 15-bit match wins, nearest ΔE00 otherwise)
# ------------------------------------------------------------------

proc remapLayerToPalette*(layer: openArray[uint8], fromPal, toPal: openArray[GbaColor]): seq[uint8] =
  ## Remap a layer's indices from one palette to another (nearest ΔE00,
  ## exact matches win). Missing source colours fall back to index 1.
  var lut = newSeq[int16](max(16, fromPal.len))
  for i in 0 ..< lut.len: lut[i] = -1
  result = newSeq[uint8](layer.len)
  for i in 0 ..< layer.len:
    let idx = int(layer[i])
    if idx == 0:
      result[i] = 0
      continue
    var mapped = int(lut[min(idx, lut.len - 1)])
    if mapped < 0:
      # missing source colour (corrupt data) + no-candidate → index 1
      mapped = 1
      if idx < fromPal.len:
        let color = fromPal[idx]
        var best = Inf
        for j in 1 ..< toPal.len:
          let d = gbaDeltaE(color, toPal[j])
          if d < best:
            best = d
            mapped = j
      lut[min(idx, lut.len - 1)] = int16(mapped)
    result[i] = uint8(mapped)

proc countShiftedPixels*(layer: openArray[uint8], fromPal, toPal: openArray[GbaColor]): int =
  ## Count pixels whose colour changes when a layer is remapped from → to.
  for i in 0 ..< layer.len:
    let idx = int(layer[i])
    if idx == 0: continue
    if idx >= fromPal.len: continue
    let src = fromPal[idx]
    var best = 1
    var bestD = high(int)
    var exact = false
    for j in 1 ..< toPal.len:
      let t = toPal[j]
      if t.r == src.r and t.g == src.g and t.b == src.b:
        best = j
        exact = true
        break
      let dr = t.r - src.r
      let dg = t.g - src.g
      let db = t.b - src.b
      let d = dr * dr * 30 + dg * dg * 59 + db * db * 11
      if d < bestD:
        bestD = d
        best = j
    if not exact: inc result

# ------------------------------------------------------------------
# P2-4 editor conveniences: rotate-90, usage counts, compact palette,
# palette file interchange
# ------------------------------------------------------------------

proc rotateLayerCW*(layer: var seq[uint8]) =
  ## Rotate one 16x16 index layer 90 degrees clockwise, in place.
  var tmp = layer
  for y in 0 ..< BlockPx:
    for x in 0 ..< BlockPx:
      # (x, y) moves to (row = x, col = 15 - y)
      layer[x * BlockPx + (BlockPx - 1 - y)] = tmp[y * BlockPx + x]

proc rotateSelectionCW*(sheet: var Tilesheet, indices: openArray[int]) =
  ## Rotate every selected metatile 90 degrees clockwise (both layers).
  for idx in indices:
    if idx < 0 or idx >= sheet.blocks.len: continue
    rotateLayerCW(sheet.blocks[idx].bottom)
    rotateLayerCW(sheet.blocks[idx].top)

proc paletteUsage*(sheet: Tilesheet): seq[int] =
  ## Pixel count per palette index over every block layer (both layers).
  result = newSeq[int](256)
  for b in sheet.blocks:
    for p in b.bottom:
      if int(p) < 256: inc result[int(p)]
    for p in b.top:
      if int(p) < 256: inc result[int(p)]

proc compactPalette*(sheet: var Tilesheet) =
  ## Rebuild the palette without UNUSED or DUPLICATE colours and remap every
  ## layer (transparent slot 0 stays; palette order is preserved). Pixel-
  ## exact for every colour that survives: indices are remapped, never
  ## requantized — freed slots can hold new colours. Handles raw (up to
  ## 256-entry) palettes too; classic sheets keep their 16-slot shape.
  let oldPal = sheet.palette
  let usage = paletteUsage(sheet)   # pixels per palette index
  let cap = max(16, min(256, oldPal.len))
  var newPal = @[TransparentColor]
  var lut = newSeq[int](256)
  for i in 0 ..< 256: lut[i] = 0
  var firstIndex = initTable[int, int]()  # 15-bit colour -> new index
  for i in 1 ..< min(cap, oldPal.len):
    if usage[i] == 0:
      lut[i] = 0                    # no pixel uses this slot -> drop it
      continue
    let c = oldPal[i]
    let k = bgr15(c)
    if firstIndex.hasKey(k):
      lut[i] = firstIndex[k]        # duplicate colour -> first occurrence
      continue
    if newPal.len < cap:
      firstIndex[k] = newPal.len
      lut[i] = newPal.len
      newPal.add c
    else:
      lut[i] = 1                    # unreachable: cap slots hold <= cap-1 opaque
  while newPal.len < 16: newPal.add TransparentColor
  for b in sheet.blocks.mitems:
    for p in b.bottom.mitems: p = uint8(lut[int(p)])
    for p in b.top.mitems: p = uint8(lut[int(p)])
  sheet.palette = newPal

proc applyPaletteFile*(sheet: var Tilesheet, newPal: openArray[GbaColor]) =
  ## Adopt an imported palette (16 entries) and remap every layer from the
  ## current palette (exact 15-bit match first, nearest ΔE00 otherwise).
  var pal = newSeq[GbaColor](16)
  for i in 0 ..< 16:
    if i < newPal.len: pal[i] = newPal[i] else: pal[i] = TransparentColor
  pal[0] = TransparentColor   # index 0 is the transparent slot, always
  for b in sheet.blocks.mitems:
    b.bottom = remapLayerToPalette(b.bottom, sheet.palette, pal)
    b.top = remapLayerToPalette(b.top, sheet.palette, pal)
  sheet.palette = pal

proc parseJascPalText*(text: string): seq[GbaColor] =
  ## "JASC-PAL / 0100 / N / r g b ..." -> up to 16 GbaColor entries.
  let lines = text.splitLines().mapIt(it.strip()).filterIt(it.len > 0)
  if lines.len < 3 or lines[0].toUpperAscii() != "JASC-PAL":
    raise newException(ValueError, "not a JASC-PAL file")
  for i in 0 ..< min(16, lines.len - 3):
    let parts = lines[3 + i].split(' ').filterIt(it.len > 0)
    if parts.len < 3: raise newException(ValueError, "malformed JASC color " & $i)
    try:
      let r = parseInt(parts[0]); let g = parseInt(parts[1]); let b = parseInt(parts[2])
      if r < 0 or r > 255 or g < 0 or g > 255 or b < 0 or b > 255:
        raise newException(ValueError, "out-of-range JASC color " & $i)
      result.add rgb8ToGba(r, g, b)
    except ValueError:
      raise newException(ValueError, "malformed JASC color " & $i)

proc parseGplPalText*(text: string): seq[GbaColor] =
  ## GIMP .gpl palette -> up to 16 GbaColor entries.
  if not text.startsWith("GIMP Palette"):
    raise newException(ValueError, "not a GIMP palette file")
  for line in text.splitLines():
    let s = line.strip()
    if s.len == 0 or s[0] in {'#', 'N', 'C', 'n', 'c'}: continue
    if s.startsWith("Name:") or s.startsWith("Columns:"): continue
    let parts = s.split({' ', '\t'}).filterIt(it.len > 0)
    if parts.len >= 3:
      try:
        let r = parseInt(parts[0]); let g = parseInt(parts[1]); let b = parseInt(parts[2])
        if r >= 0 and r <= 255 and g >= 0 and g <= 255 and b >= 0 and b <= 255:
          if result.len < 16: result.add rgb8ToGba(r, g, b)
      except ValueError:
        discard
  if result.len == 0:
    raise newException(ValueError, "no colors found in GIMP palette")

proc parsePaletteFile*(path: string): seq[GbaColor] =
  ## .pal (JASC) or .gpl (GIMP) — by extension, content-sniffed as fallback.
  let text = system.readFile(path)
  if path.toLowerAscii().endsWith(".gpl"):
    return parseGplPalText(text)
  if path.toLowerAscii().endsWith(".pal"):
    return parseJascPalText(text)
  if text.startsWith("GIMP Palette"): return parseGplPalText(text)
  parseJascPalText(text)

proc formatJascPalText*(palette: openArray[GbaColor]): string =
  var lines = @["JASC-PAL", "0100", "16"]
  for i in 0 ..< 16:
    let c = if i < palette.len: palette[i] else: TransparentColor
    let (r, g, b) = gbaToRgb8(c)
    lines.add($r & " " & $g & " " & $b)
  lines.join("\n")

proc formatGplPalText*(name: string, palette: openArray[GbaColor]): string =
  var lines = @["GIMP Palette", "Name: " & (if name.len > 0: name else: "GBA palette"),
                "Columns: 4", "#"]
  for i in 0 ..< 16:
    let c = if i < palette.len: palette[i] else: TransparentColor
    let (r, g, b) = gbaToRgb8(c)
    lines.add(($r).align(3) & " " & ($g).align(3) & " " & ($b).align(3) & "\tIndex " & $i)
  lines.join("\n") & "\n"

# ------------------------------------------------------------------
# Sheet JSON codec (the .tilesetproj `sheet` object — project files AND
# sub-tilesets share this so their serializations can never drift)
# ------------------------------------------------------------------

proc sheetToJson*(sheet: Tilesheet): JsonNode =
  ## name, columns, rows, palette (VERBATIM length — 16 normally, up to 256
  ## for raw imports), groups (when present), blocks with base64 layers.
  ## Field order matches the TypeScript engine byte-for-byte.
  var sheetObj = newJObject()
  sheetObj["name"] = %sheet.name
  sheetObj["columns"] = %sheet.columns
  sheetObj["rows"] = %sheet.rows
  sheetObj["palette"] = %sheet.palette.mapIt(%*{"r": it.r, "g": it.g, "b": it.b})
  if sheet.groups.len > 0:
    sheetObj["groups"] = %sheet.groups.mapIt(%*{
      "id": it.id,
      "name": it.name,
      "palette": it.palette.mapIt(%*{"r": it.r, "g": it.g, "b": it.b}),
      "blockIds": it.blockIds,
    })
  var blocksArr = newJArray()
  for b in sheet.blocks:
    blocksArr.add %*{
      "id": b.id,
      "label": b.label,
      "behavior": b.behavior,
      "layerType": b.layerType,
      "encounter": b.encounter,
      "terrain": b.terrain,
      "priority": b.priority,
      "background": b.background,
    }
    if b.palette != 0:
      blocksArr[^1]["palette"] = %b.palette
    blocksArr[^1]["bottomB64"] = %(encode(b.bottom))
    blocksArr[^1]["topB64"] = %(encode(b.top))
  sheetObj["blocks"] = blocksArr
  sheetObj

proc raiseSheetErr(msg: string) {.noinline.} =
  raise newException(ValueError, msg)

proc parseGbaColorJson*(raw: JsonNode, what: string): GbaColor =
  if raw.isNil or raw.kind != JObject: raiseSheetErr(what & " is not a 5-bit GBA color.")
  let r = raw{"r"}
  let g = raw{"g"}
  let b = raw{"b"}
  if r.isNil or g.isNil or b.isNil or r.kind != JInt or g.kind != JInt or b.kind != JInt:
    raiseSheetErr(what & " is not a 5-bit GBA color.")
  let ri = r.getInt(); let gi = g.getInt(); let bi = b.getInt()
  if ri < 0 or ri > 31 or gi < 0 or gi > 31 or bi < 0 or bi > 31:
    raiseSheetErr(what & " is not a 5-bit GBA color.")
  result = GbaColor(r: ri, g: gi, b: bi)

proc parseSheetPalette*(raw: JsonNode, what: string): seq[GbaColor] =
  ## PRIMARY palette: 16 entries classically; raw (unindexed) sheets carry
  ## up to 256. Shorter arrays are padded to 16 with the transparent filler.
  if raw.isNil or raw.kind != JArray or raw.len < 1 or raw.len > 256:
    raiseSheetErr(what & " must have 1-256 entries.")
  for i in 0 ..< raw.len:
    result.add parseGbaColorJson(raw[i], what & "[" & $i & "]")
  while result.len < 16:
    result.add TransparentColor

proc parseGroupPaletteJson*(raw: JsonNode, what: string): seq[GbaColor] =
  ## Colour-GROUP palettes are EXACT and variable-length: 1..256 entries.
  if raw.isNil or raw.kind != JArray or raw.len < 1 or raw.len > 256:
    raiseSheetErr(what & " must have 1-256 entries.")
  for i in 0 ..< raw.len:
    result.add parseGbaColorJson(raw[i], what & "[" & $i & "]")
  while result.len < 16:
    result.add TransparentColor

proc parseLayerJson*(raw: JsonNode, what: string): seq[uint8] =
  result = blankLayer()
  if raw.isNil:
    raiseSheetErr(what & " is missing (expected base64 or index array).")
  if raw.kind == JArray:
    if raw.len != LayerPixels:
      raiseSheetErr(what & " must have " & $LayerPixels & " entries.")
    for i in 0 ..< raw.len:
      let v = raw[i]
      if v.kind == JInt:
        let n = v.getInt()
        result[i] = if n >= 0 and n <= 255: uint8(n) else: 0'u8
      else:
        result[i] = 0'u8
  elif raw.kind == JString:
    let decoded = decode(raw.getStr())
    if decoded.len != LayerPixels:
      raiseSheetErr("Embedded layer data is " & $decoded.len &
        " bytes, expected " & $LayerPixels & ".")
    for i in 0 ..< LayerPixels:
      result[i] = uint8(decoded[i].ord)
  else:
    raiseSheetErr(what & " is missing (expected base64 or index array).")

proc parseBlockJson*(raw: JsonNode, index: int): Block =
  let o = if raw.isNil or raw.kind != JObject: newJObject() else: raw
  var b = newBlankBlock(index)
  let id = o{"id"}
  if not id.isNil and id.kind == JInt and id.getInt() >= 0:
    b.id = id.getInt()
  let label = o{"label"}
  if not label.isNil and label.kind == JString: b.label = label.getStr()
  let behavior = o{"behavior"}
  b.behavior = if not behavior.isNil and behavior.kind == JString and behavior.getStr().len > 0:
      behavior.getStr() else: "MB_NORMAL"
  let lt = o{"layerType"}
  if not lt.isNil and lt.kind == JInt and (lt.getInt() == 1 or lt.getInt() == 2):
    b.layerType = lt.getInt()
  b.encounter = (not o{"encounter"}.isNil) and o{"encounter"}.getBool()
  let terrain = o{"terrain"}
  if not terrain.isNil and terrain.kind == JInt and terrain.getInt() >= 0 and terrain.getInt() <= 7:
    b.terrain = terrain.getInt()
  b.priority = (not o{"priority"}.isNil) and o{"priority"}.getBool()
  b.background = (not o{"background"}.isNil) and o{"background"}.getBool()
  let palette = o{"palette"}
  if not palette.isNil and palette.kind == JInt and palette.getInt() >= 0 and palette.getInt() <= 255:
    b.palette = palette.getInt()
  b.bottom = parseLayerJson(if not o{"bottomB64"}.isNil: o{"bottomB64"} else: o{"bottom"},
                            "block " & $index & ".bottom")
  b.top = parseLayerJson(if not o{"topB64"}.isNil: o{"topB64"} else: o{"top"},
                         "block " & $index & ".top")
  result = b

proc parseGroupsJson*(raw: JsonNode): seq[ColorGroup] =
  if raw.isNil: return
  if raw.kind != JArray: raiseSheetErr("sheet.groups must be an array.")
  if raw.len == 0: return
  for i in 0 ..< raw.len:
    let g = raw[i]
    let o = if g.isNil or g.kind != JObject: newJObject() else: g
    var group = ColorGroup(id: i)
    let id = o{"id"}
    if not id.isNil and id.kind == JInt and id.getInt() >= 0 and id.getInt() <= 255:
      group.id = id.getInt()
    let name = o{"name"}
    group.name = if not name.isNil and name.kind == JString and name.getStr().len > 0:
        name.getStr() else: "Palette " & $(i + 1)
    group.palette = parseGroupPaletteJson(o{"palette"}, "groups[" & $i & "].palette")
    let ids = o{"blockIds"}
    if not ids.isNil and ids.kind == JArray:
      for v in ids:
        if v.kind == JInt and v.getInt() >= 0:
          group.blockIds.add v.getInt()
    result.add group

proc sheetFromJson*(sheetRaw: JsonNode, what = "sheet"): Tilesheet =
  ## Parse the `sheet` object of a project / sub-tileset. Strict on geometry
  ## (blocks == columns*rows), tolerant on optional fields — identical rules
  ## to the project parser.
  if sheetRaw.isNil or sheetRaw.kind != JObject:
    raiseSheetErr("Project file is missing the " & what & ".")
  let columns = sheetRaw{"columns"}
  let rows = sheetRaw{"rows"}
  let blocksRaw = sheetRaw{"blocks"}
  if columns.isNil or columns.kind != JInt or columns.getInt() <= 0 or
      rows.isNil or rows.kind != JInt or rows.getInt() <= 0 or
      blocksRaw.isNil or blocksRaw.kind != JArray:
    raiseSheetErr("Project sheet has invalid geometry.")
  if blocksRaw.len > columns.getInt() * rows.getInt():
    raiseSheetErr("Project sheet block count (" & $blocksRaw.len &
      ") does not match " & $columns.getInt() & "x" & $rows.getInt() & ".")
  # blocks < columns*rows is tolerated: a partial LAST row (the same state
  # deleteBlocks leaves sheets in — the blank tail is simply not there)
  result = Tilesheet(columns: columns.getInt(), rows: rows.getInt())
  for i in 0 ..< blocksRaw.len:
    result.blocks.add parseBlockJson(blocksRaw[i], i)
  result.palette = parseSheetPalette(sheetRaw{"palette"}, "sheet.palette")
  result.groups = parseGroupsJson(sheetRaw{"groups"})
  let sheetName = sheetRaw{"name"}
  if not sheetName.isNil and sheetName.kind == JString and sheetName.getStr().len > 0:
    result.name = sheetName.getStr()
