## PNG import — the ONE import pipeline every caller uses (GUI worker,
## CLI convert, self-tests): decode, optional pad-to-grid, optional source-
## tile resize (8..64 px grids -> 16), quantize to one 16-colour GBA palette,
## slice into 16x16 blocks, optional empty-metatile removal. Port of the
## import-dialog flow in `import-dialog.tsx` + `store/studio.ts importPng`
## + `lib/gba/rescale.ts`. The engine calls are pure (no raylib), so the
## staged variant runs unchanged on a worker thread; the GUI joins and
## uploads textures only after the job completes.
import std/[os, strutils, tables, sets]
import types, color, image, quantize, sheet, rescale, grouping, smartdetect

type
  ImportOutcome* = object
    sheet*: Tilesheet
    metatiles*: int
    removedEmptyIds*: seq[int]
    transparentCount*: int
    paletteSize*: int
    sourceTile*: int          ## grid the source was treated as (16 = native)
    resized*: bool            ## cells were resampled to 16 px
    groups*: int              ## colour-group count (1 = single palette)
    lossless*: bool           ## grouped import: every opaque pixel exact
    lossPixels*: int          ## grouped import: nearest-fallback pixels
    hiColorGroups*: int       ## grouped import: groups over 15 opaque colours
    raw*: bool                ## raw import: colours left unindexed for now
    uniqueColors*: int        ## source distinct 15-bit opaque colours
    approxPixels*: int        ## raw import: pixels nearest-mapped (>255 colours)
    smart*: SmartGrid         ## v2.2 smart tile-grid detection result (auto)
    gridNormalized*: bool     ## offset/separator grid was repacked to tight

  ImportStage* {.pure.} = enum
    stDecode = 0    ## PNG decode
    stResize = 1    ## pad + source-grid resample (skipped when native 16)
    stQuantize = 2  ## 15-bit quantization (the slow part on big sheets)
    stSlice = 3     ## 16x16 slicing + optional empty-metatile removal
    stDone = 4

  ImportProgress* = proc(stage: ImportStage) {.gcsafe, closure.}

proc deriveSheetName*(fileName: string): string =
  ## Base file name without extension, underscored — the sheet/export name.
  let base = fileName.splitFile().name
  if base.len > 0: base.replace(" ", "_") else: "imported"

proc prepSourceGrid*(img: RgbaImage, sourceTile: int):
    tuple[img: RgbaImage, tile: int, smart: SmartGrid, normalized: bool] =
  ## Resolve the import source grid (v2.2 smart tile indexer). A manual
  ## `sourceTile` >= 8 is used verbatim on the untouched image. The auto
  ## mode (0) runs smartDetectGrid: the detected grid size becomes the
  ## source tile, and when the detected grid carries origin offsets or
  ## separator bands the image is first repacked into a tight tile grid
  ## (normalizeGrid) so slicing starts exactly on tile boundaries.
  if sourceTile != 0:
    return (img, sourceTile, SmartGrid(), false)
  let g = smartDetectGrid(img)
  var tile = if g.found: g.tileX else: BlockPx
  var work = img
  var normalized = false
  if g.found and (g.pitchX != g.tileX or g.pitchY != g.tileY or
                  g.offX != 0 or g.offY != 0):
    work = normalizeGrid(img, g)
    normalized = true
  elif not g.found:
    tile = BlockPx
  return (work, tile, g, normalized)

# ------------------------------------------------------------------
# Pre-import analysis (fast LUT scans over the decoded image)
# ------------------------------------------------------------------

proc analyzeImportColors*(img: RgbaImage): tuple[unique: int, transparent: int] =
  ## Distinct 15-bit opaque colours + transparent-pixel count. Drives the
  ## indexing-quality warning in the import dialog: > 15 unique colours means
  ## a single GBA palette must merge (median-cut) — quality is degraded.
  var seen: array[32768, bool]
  let total = img.width * img.height
  var p = 0
  while p < total:
    let i = p * 4
    if isTransparentPixel(img.data[i].ord, img.data[i + 1].ord,
                          img.data[i + 2].ord, img.data[i + 3].ord):
      inc result.transparent
    else:
      seen[key15(img.data[i].ord, img.data[i + 1].ord,
                 img.data[i + 2].ord)] = true
    inc p
  for k in 0 ..< 32768:
    if seen[k]: inc result.unique

proc estimateUniqueSubtiles*(img: RgbaImage, tile: int): int =
  ## Upper-bound count of unique 8×8 subtiles the import will produce.
  ## EXACT for a native 16-px grid when the art quantizes losslessly: patches
  ## are keyed by RGB content with transparent pixels normalized (they all
  ## become index 0). Quantization can only MERGE lookalike patches, so the
  ## estimate never under-reports. Non-16 grids resample per cell first —
  ## too heavy for a preview — and return -1 (unknown).
  if tile != BlockPx: return -1
  if img.width < SubtilePx or img.height < SubtilePx: return 0
  var seen = initHashSet[string]()
  let cols = img.width div SubtilePx
  let rows = img.height div SubtilePx
  var key = newString(SubtilePx * SubtilePx * 4)
  var sawBlankCell = false
  for r in 0 ..< rows:
    for c in 0 ..< cols:
      var o = 0
      var cellHasOpaque = false
      for y in 0 ..< SubtilePx:
        let row = ((r * SubtilePx + y) * img.width + c * SubtilePx) * 4
        for x in 0 ..< SubtilePx:
          let i = row + x * 4
          if isTransparentPixel(img.data[i].ord, img.data[i + 1].ord,
                                img.data[i + 2].ord, img.data[i + 3].ord):
            key[o] = char(0); key[o + 1] = char(0)
            key[o + 2] = char(0); key[o + 3] = char(0)
          else:
            cellHasOpaque = true
            key[o] = img.data[i]; key[o + 1] = img.data[i + 1]
            key[o + 2] = img.data[i + 2]; key[o + 3] = char(255)
          inc o, 4
      if not cellHasOpaque: sawBlankCell = true
      seen.incl key
  # the engine also counts the blank TOP-layer patch every imported block
  # carries — unless a fully-transparent cell already produced that key
  result = seen.len + (if sawBlankCell: 0 else: 1)

proc importPngSheetStaged*(imgIn: RgbaImage, sheetName: string, removeEmpty: bool,
                           progress: ImportProgress = nil,
                           sourceTile = 16, resample = rmAuto,
                           quantProgress: QuantizeProgress = nil): ImportOutcome =
  ## Quantize to one 16-colour GBA palette (index 0 transparent) and slice
  ## into 16x16 blocks; image cells wrap at 8 columns like the web app.
  ## `sourceTile` > 16 (or any size != 16) resamples each cell to 16 px
  ## first (area for integer downscale, nearest otherwise); 16 keeps the
  ## image untouched. `progress` fires at stage boundaries.
  var img = imgIn
  if not progress.isNil: progress(stResize)
  if sourceTile != BlockPx:
    # partial cells are dropped by resizeCells — pad to whole cells first
    let padded = padToMultiple(img, sourceTile)
    img = resizeCells(padded, sourceTile, BlockPx, resample)
    result.resized = true
  result.sourceTile = sourceTile

  if not progress.isNil: progress(stQuantize)
  let q = quantizeToGba(img, QuantizeOptions(reserveTransparent: true, maxColors: 0),
                        quantProgress)
  if not progress.isNil: progress(stSlice)
  let imgCols = max(1, ceilDiv(img.width, BlockPx))
  let columns = min(imgCols, BlockColumns)
  var blocks = blocksFromIndexed(q.indexed, img.width, img.height, imgCols, columns)
  var removedEmptyIds = newSeq[int]()
  if removeEmpty:
    let cleanup = removeEmptyBlocks(blocks)
    removedEmptyIds = cleanup.removedIds
    blocks = cleanup.blocks
  var paletteSize = 0
  for i in 1 ..< q.palette.len:
    if not isMagenta(q.palette[i]): inc paletteSize
  result.sheet = Tilesheet(
    name: sheetName,
    columns: columns,
    rows: rowsFor(blocks.len, columns),
    palette: q.palette,
    blocks: blocks,
  )
  result.metatiles = blocks.len
  result.removedEmptyIds = removedEmptyIds
  result.transparentCount = q.transparentCount
  result.paletteSize = paletteSize
  result.uniqueColors = q.uniqueColors
  if not progress.isNil: progress(stDone)

proc importPngSheet*(img: RgbaImage, sheetName: string, removeEmpty: bool,
                     sourceTile = 16): ImportOutcome =
  importPngSheetStaged(img, sheetName, removeEmpty, sourceTile = sourceTile)

proc importPngFileStaged*(path: string, removeEmpty: bool,
                          progress: ImportProgress = nil,
                          sourceTile = 16, resample = rmAuto,
                          quantProgress: QuantizeProgress = nil): ImportOutcome =
  ## Decode + (smart grid resolve / resize) + quantize + slice, with stage
  ## callbacks for the import modal. `sourceTile = 0` runs the smart tile
  ## indexer (auto-detect size + origin offsets + separator bands; offset
  ## grids are repacked tight first).
  if not progress.isNil: progress(stDecode)
  let decoded = decodePngFile(path)
  let prep = prepSourceGrid(decoded, sourceTile)
  result = importPngSheetStaged(prep.img, deriveSheetName(path), removeEmpty,
                                progress, prep.tile, resample, quantProgress)
  result.smart = prep.smart
  result.gridNormalized = prep.normalized

proc importPngRawStaged*(imgIn: RgbaImage, sheetName: string, removeEmpty: bool,
                          progress: ImportProgress = nil,
                          sourceTile = 16, resample = rmAuto,
                          quantProgress: QuantizeProgress = nil): ImportOutcome =
  ## RAW import — "don't index the colours for now": the SAME preprocessing
  ## (pad + grid resample) and slicing as the indexed path, but the palette
  ## keeps up to 255 opaque colours VERBATIM (frequency order, index 0
  ## transparent) instead of collapsing to 16. Up to 255 unique colours this
  ## is fully lossless; sheets with more keep the most frequent 255 and
  ## nearest-map the rest (counted in `approxPixels`). The stored sheet's
  ## primary palette then has > 16 entries (hi-colour) — exporting warns and
  ## maps honestly until the user indexes or groups.
  var img = imgIn
  if not progress.isNil: progress(stResize)
  if sourceTile != BlockPx:
    let padded = padToMultiple(img, sourceTile)
    img = resizeCells(padded, sourceTile, BlockPx, resample)
    result.resized = true
  result.sourceTile = sourceTile

  if not progress.isNil: progress(stQuantize)
  let q = quantizeToGba(img, QuantizeOptions(reserveTransparent: true,
                                             maxColors: 255, topExact: true),
                        quantProgress)
  if not progress.isNil: progress(stSlice)
  let imgCols = max(1, ceilDiv(img.width, BlockPx))
  let columns = min(imgCols, BlockColumns)
  var blocks = blocksFromIndexed(q.indexed, img.width, img.height, imgCols, columns)
  var removedEmptyIds = newSeq[int]()
  if removeEmpty:
    let cleanup = removeEmptyBlocks(blocks)
    removedEmptyIds = cleanup.removedIds
    blocks = cleanup.blocks
  var paletteSize = 0
  for i in 1 ..< q.palette.len:
    if not isMagenta(q.palette[i]): inc paletteSize
  result.sheet = Tilesheet(
    name: sheetName,
    columns: columns,
    rows: rowsFor(blocks.len, columns),
    palette: q.palette,
    blocks: blocks,
  )
  result.metatiles = blocks.len
  result.removedEmptyIds = removedEmptyIds
  result.transparentCount = q.transparentCount
  result.paletteSize = paletteSize
  result.raw = true
  result.groups = 1
  result.uniqueColors = q.uniqueColors
  result.approxPixels = q.approxPixels
  result.lossless = q.approxPixels == 0
  result.lossPixels = q.approxPixels
  if not progress.isNil: progress(stDone)

proc importPngFileRawStaged*(path: string, removeEmpty: bool,
                              progress: ImportProgress = nil,
                              sourceTile = 16, resample = rmAuto,
                              quantProgress: QuantizeProgress = nil): ImportOutcome =
  ## Decode + RAW (unindexed) import (worker entry for the import dialog's
  ## "don't index for now" mode). `sourceTile = 0` runs the smart indexer.
  if not progress.isNil: progress(stDecode)
  let decoded = decodePngFile(path)
  let prep = prepSourceGrid(decoded, sourceTile)
  result = importPngRawStaged(prep.img, deriveSheetName(path), removeEmpty,
                              progress, prep.tile, resample, quantProgress)
  result.smart = prep.smart
  result.gridNormalized = prep.normalized

proc importPngFile*(path: string, removeEmpty: bool, sourceTile = 16): ImportOutcome =
  importPngFileStaged(path, removeEmpty, sourceTile = sourceTile)

proc importPngGroupedStaged*(imgIn: RgbaImage, sheetName: string, removeEmpty: bool,
                             progress: ImportProgress = nil,
                             sourceTile = 16, resample = rmAuto,
                             threshold = DefaultGroupingThreshold): ImportOutcome =
  ## Smart colour-group indexing (port of the `importImageData` grouped
  ## branch): per-cell stats -> cluster (<= 16 palette-feasible groups) ->
  ## per-group EXACT palettes -> pixel mapping, all through the shared
  ## grouping engine. GBA slot 0 is the sheet's PRIMARY palette — a
  ## hi-colour group never sits on slot 0; every group shifts +1 and slot 0
  ## stays an unused transparent filler in that case.
  var img = imgIn
  if not progress.isNil: progress(stResize)
  if sourceTile != BlockPx:
    let padded = padToMultiple(img, sourceTile)
    img = resizeCells(padded, sourceTile, BlockPx, resample)
    result.resized = true
  result.sourceTile = sourceTile
  img = padToMultiple(img, BlockPx)   # TS parity: the grouped path pads to 16

  if not progress.isNil: progress(stQuantize)
  let grouped = quantizeImageGrouped(img, BlockPx, threshold)
  if not progress.isNil: progress(stSlice)
  let imgCols = max(1, ceilDiv(img.width, BlockPx))
  let columns = min(imgCols, BlockColumns)
  let cellCount = imgCols * max(1, ceilDiv(img.height, BlockPx))
  let engineShift =
    if grouped.groups.len > 0 and
       opaqueCount(grouped.groups[0].palette) > OpaqueColorsPerPalette: 1
    else: 0
  var cellPalettes = newSeq[int](cellCount)   # 0 = primary
  for g in grouped.groups:
    let slot = g.id + engineShift
    for cell in g.blockIds:
      if cell >= 0 and cell < cellCount: cellPalettes[cell] = slot
  var blocks = blocksFromIndexedPals(grouped.indexed, grouped.width,
                                     grouped.height, imgCols, columns,
                                     cellPalettes)
  var groups = newSeq[ColorGroup]()
  for g in grouped.groups:
    groups.add ColorGroup(id: g.id + engineShift, name: g.name,
                          palette: normalizeGroupPalette(g.palette),
                          blockIds: @[])
  if engineShift == 1:
    groups.insert(ColorGroup(id: 0, name: "Primary",
                             palette: padPalette16(@[]), blockIds: @[]), 0)
  # membership derived from the blocks themselves (robust for image-cell ->
  # sheet-block wrapping, incl. padding rows) — store parity
  for b in blocks:
    for gi in 0 ..< groups.len:
      if b.palette == groups[gi].id:
        groups[gi].blockIds.add b.id
        break
  var removedEmptyIds = newSeq[int]()
  if removeEmpty:
    let cleanup = removeEmptyBlocks(blocks)
    removedEmptyIds = cleanup.removedIds
    blocks = cleanup.blocks
  var sheet = Tilesheet(
    name: sheetName,
    columns: columns,
    rows: rowsFor(blocks.len, columns),
    palette: (if groups.len > 0: padPalette16(groups[0].palette)
              else: padPalette16(@[])),
    blocks: blocks,
  )
  if groups.len > 1: sheet.groups = groups
  var paletteSize = 0
  for i in 1 ..< sheet.palette.len:
    if not isMagenta(sheet.palette[i]): inc paletteSize
  result.sheet = sheet
  result.metatiles = blocks.len
  result.removedEmptyIds = removedEmptyIds
  result.transparentCount = grouped.transparentCount
  result.paletteSize = paletteSize
  result.groups = (if groups.len > 1: groups.len else: 1)
  result.lossless = grouped.lossless
  result.lossPixels = grouped.lossPixels
  var hi = 0
  for g in groups:
    if opaqueCount(g.palette) > OpaqueColorsPerPalette: inc hi
  result.hiColorGroups = hi
  if not progress.isNil: progress(stDone)

proc importPngFileGroupedStaged*(path: string, removeEmpty: bool,
                                 progress: ImportProgress = nil,
                                 sourceTile = 16, resample = rmAuto,
                                 threshold = DefaultGroupingThreshold): ImportOutcome =
  ## Decode + grouped quantize + slice (worker entry for the import dialog's
  ## "exact colour-group indexing" mode). `sourceTile = 0` runs the smart
  ## tile indexer.
  if not progress.isNil: progress(stDecode)
  let decoded = decodePngFile(path)
  let prep = prepSourceGrid(decoded, sourceTile)
  result = importPngGroupedStaged(prep.img, deriveSheetName(path), removeEmpty,
                                  progress, prep.tile, resample, threshold)
  result.smart = prep.smart
  result.gridNormalized = prep.normalized

proc importPngGrouped*(img: RgbaImage, sheetName: string, removeEmpty: bool,
                       sourceTile = 16,
                       threshold = DefaultGroupingThreshold): ImportOutcome =
  importPngGroupedStaged(img, sheetName, removeEmpty, sourceTile = sourceTile,
                         threshold = threshold)
