## Texture-map resizing engine: detect the source tile-grid size of a
## pixel-art tilesheet and resample each source cell to a new cell size.
## Port of `src/lib/gba/rescale.ts` — bit-exact.
##
## Methods:
## - area  (integer downscale k = srcTile/dstTile): premultiplied box average
##   per k*k cell. Lossless for clean pixel art (averaging identical pixels
##   returns the identical color) and de-halos anti-aliased art.
## - nearest (upscale / equal / non-integer): crisp nearest-neighbour sampling.
## - auto: area for integer downscale, nearest otherwise.
import std/[math]
import types, image, smartdetect

const
  ResizeCandidates* = [8, 16, 24, 32, 48, 64]

type
  ResizeMethod* {.pure.} = enum
    rmAuto = "auto"
    rmArea = "area"
    rmNearest = "nearest"

# ------------------------------------------------------------------
# detectTileSize
# ------------------------------------------------------------------

proc detectTileSize*(img: RgbaImage): int =
  ## Detect the source tile-grid size of a tileset image. Delegates to the
  ## v2.2 smart detector (full pitch scan + origin offsets + separator
  ## bands, see smartdetect.nim). Returns 0 when nothing stands out or the
  ## grid is ambiguous — the caller defaults to 16.
  let g = smartDetectGrid(img)
  if g.found: g.tileX else: 0

# ------------------------------------------------------------------
# resizeCells
# ------------------------------------------------------------------

proc resizeCells*(img: RgbaImage, srcTile, dstTile: int,
                  mode = rmAuto): RgbaImage =
  ## Resize a texture map so each source cell (srcTile px) becomes dstTile
  ## px. Output dims are floored to whole source cells (partial cells are
  ## dropped); callers pad first (padToMultiple) when alignment is not
  ## guaranteed.
  if srcTile < 1 or dstTile < 1:
    raise newException(ValueError,
      "resizeCells: tile sizes must be positive integers (got " &
      $srcTile & " -> " & $dstTile & ").")
  let integerDownscale = srcTile > dstTile and srcTile mod dstTile == 0
  let useArea = integerDownscale and (mode == rmAuto or mode == rmArea)

  let cellsX = img.width div srcTile
  let cellsY = img.height div srcTile
  if cellsX < 1 or cellsY < 1:
    raise newException(ValueError, "resizeCells: image (" & $img.width & "x" &
      $img.height & ") is smaller than one " & $srcTile & "px cell.")
  result = RgbaImage(width: cellsX * dstTile, height: cellsY * dstTile,
                     data: newString(cellsX * dstTile * cellsY * dstTile * 4))
  let k = srcTile div dstTile   # integer downscale factor (area path)

  for cy in 0 ..< cellsY:
    for cx in 0 ..< cellsX:
      if useArea:
        # premultiplied box average of each k*k source block (de-halos; exact
        # whenever the block is a single color, i.e. clean pixel art)
        for y in 0 ..< dstTile:
          let by = cy * srcTile + y * k
          for x in 0 ..< dstTile:
            let bx = cx * srcTile + x * k
            var rSum = 0.0
            var gSum = 0.0
            var bSum = 0.0
            var aSum = 0.0
            for j in 0 ..< k:
              let row = (by + j) * img.width
              for i in 0 ..< k:
                let si = (row + bx + i) * 4
                let a = float64(img.data[si + 3].ord)
                rSum += float64(img.data[si].ord) * a
                gSum += float64(img.data[si + 1].ord) * a
                bSum += float64(img.data[si + 2].ord) * a
                aSum += a
            let di = ((cy * dstTile + y) * result.width + (cx * dstTile + x)) * 4
            if aSum == 0.0:
              result.data[di] = char(0)
              result.data[di + 1] = char(0)
              result.data[di + 2] = char(0)
              result.data[di + 3] = char(0)
            else:
              # JS Math.round parity (values are non-negative)
              result.data[di] = char(int(rSum / aSum + 0.5) and 0xff)
              result.data[di + 1] = char(int(gSum / aSum + 0.5) and 0xff)
              result.data[di + 2] = char(int(bSum / aSum + 0.5) and 0xff)
              result.data[di + 3] = char(int(aSum / float64(k * k) + 0.5) and 0xff)
      else:
        # nearest-neighbour sampling at ratio srcTile/dstTile (crisp for
        # upscale/equal and non-integer ratios)
        for y in 0 ..< dstTile:
          let sy = cy * srcTile + min(srcTile - 1, (y * srcTile) div dstTile)
          for x in 0 ..< dstTile:
            let sx = cx * srcTile + min(srcTile - 1, (x * srcTile) div dstTile)
            let si = (sy * img.width + sx) * 4
            let di = ((cy * dstTile + y) * result.width + (cx * dstTile + x)) * 4
            result.data[di] = img.data[si]
            result.data[di + 1] = img.data[si + 1]
            result.data[di + 2] = img.data[si + 2]
            result.data[di + 3] = img.data[si + 3]

proc padToMultiple*(img: RgbaImage, multiple: int): RgbaImage =
  ## Pad with transparent pixels (bottom/right) so width/height are multiples
  ## of `multiple`; content stays top-left anchored. Returns the input
  ## untouched (same object semantics — a copy) if already aligned.
  if multiple < 1:
    raise newException(ValueError, "padToMultiple: multiple must be a positive integer")
  let pw = ceilDiv(img.width, multiple) * multiple
  let ph = ceilDiv(img.height, multiple) * multiple
  if pw == img.width and ph == img.height:
    return img
  result = RgbaImage(width: pw, height: ph, data: newString(pw * ph * 4))
  for y in 0 ..< img.height:
    let srcOff = y * img.width * 4
    let dstOff = y * pw * 4
    copyMem(addr result.data[dstOff], unsafeAddr img.data[srcOff], img.width * 4)
