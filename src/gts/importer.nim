## PNG import — quantizes an arbitrary PNG to GBA 15-bit and slices it into
## 16×16 blocks (port of the import-dialog flow in `import-dialog.tsx` +
## `store/studio.ts importPng`).
import std/[os, strutils]
import types, color, image, quantize, sheet

type
  ImportOutcome* = object
    sheet*: Tilesheet
    metatiles*: int
    removedEmptyIds*: seq[int]
    transparentCount*: int
    paletteSize*: int

proc deriveSheetName*(fileName: string): string =
  ## Base file name without extension, underscored — the sheet/export name.
  let base = fileName.splitFile().name
  if base.len > 0: base.replace(" ", "_") else: "imported"

proc importPngSheet*(img: RgbaImage, sheetName: string, removeEmpty: bool): ImportOutcome =
  ## Quantize to one 16-colour GBA palette (index 0 transparent) and slice
  ## into 16×16 blocks; image cells wrap at 8 columns like the web app.
  let q = quantizeToGba(img, QuantizeOptions(reserveTransparent: true, maxColors: 0))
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
  result = ImportOutcome(
    sheet: Tilesheet(
      name: sheetName,
      columns: columns,
      rows: rowsFor(blocks.len, columns),
      palette: q.palette,
      blocks: blocks,
    ),
    metatiles: blocks.len,
    removedEmptyIds: removedEmptyIds,
    transparentCount: q.transparentCount,
    paletteSize: paletteSize,
  )

proc importPngFile*(path: string, removeEmpty: bool): ImportOutcome =
  let img = decodePngFile(path)
  importPngSheet(img, deriveSheetName(path), removeEmpty)
