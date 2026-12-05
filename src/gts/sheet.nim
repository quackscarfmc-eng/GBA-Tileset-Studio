## Tilesheet editing operations — port of the zustand store actions in
## `src/store/studio.ts` (copy/paste/flip/delete/rows/paint/fill) plus the
## import slicing helpers (`blocksFromIndexed`) and empty-blk cleanup.
import types, color, ciede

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
  ## Append one row of blank blocks (8 blocks).
  for i in 0 ..< BlockColumns:
    sheet.blocks.add newBlankBlock(sheet.blocks.len)
  sheet.rows = rowsFor(sheet.blocks.len, BlockColumns)

proc duplicateBlock*(sheet: var Tilesheet, blockIndex: int): int =
  ## Duplicate a blk right after itself; returns the new blk id, -1 on miss.
  if blockIndex < 0 or blockIndex >= sheet.blocks.len: return -1
  var copy = sheet.blocks[blockIndex]
  copy.id = nextBlockId(sheet.blocks)
  copy.label = copy.label & "_COPY"
  sheet.blocks.insert(copy, blockIndex + 1)
  sheet.rows = rowsFor(sheet.blocks.len, BlockColumns)
  copy.id
