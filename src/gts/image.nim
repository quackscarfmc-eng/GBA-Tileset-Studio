## RgbaImage + PNG decode/encode on top of nimPNG (pure Nim, MIT).
## Replaces the browser canvas helpers of `src/lib/gba/image.ts`.
import std/[streams]
import nimPNG except Pixels

type
  RgbaImage* = object
    width*, height*: int
    data*: string  ## RGBA8, row-major, stride = width * 4

proc decodePngBytes*(input: string): RgbaImage =
  ## Decode any PNG (all color types / bit depths / interlacing) to RGBA8.
  let res = decodePNG32Impl(input)
  if not res.isOk:
    raise newException(ValueError, "PNG decode failed: " & res.error())
  let png = res.get()
  if png.width <= 0 or png.height <= 0:
    raise newException(ValueError, "PNG has invalid geometry")
  if png.data.len < png.width * png.height * 4:
    raise newException(ValueError, "PNG pixel buffer too small")
  RgbaImage(width: png.width, height: png.height, data: png.data)

proc decodePngFile*(path: string): RgbaImage =
  var f: File
  if not f.open(path):
    raise newException(ValueError, "cannot open " & path)
  try:
    f.readAll().decodePngBytes()
  finally:
    f.close()

proc encodePngRgba*(img: RgbaImage): string =
  ## Encode RGBA8 pixels to PNG bytes (color type 6, 8-bit).
  let png = encodePNG32(img.data, img.width, img.height)
  var s = newStringStream()
  png.writeChunks(s)
  result = s.data

proc writePngFile*(img: RgbaImage, path: string) =
  var f: File
  if not f.open(path, fmWrite):
    raise newException(ValueError, "cannot write " & path)
  try:
    f.write(img.encodePngRgba())
  finally:
    f.close()

proc pixel*(img: RgbaImage, x, y: int): tuple[r, g, b, a: int] {.inline.} =
  let i = (y * img.width + x) * 4
  (int(img.data[i].ord), int(img.data[i + 1].ord), int(img.data[i + 2].ord), int(img.data[i + 3].ord))
