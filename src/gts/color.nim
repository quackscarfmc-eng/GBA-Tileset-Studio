## GBA 15-bit BGR color math + palette-shape rules.
## Mirrors `src/lib/gba/color.ts` and `palette.ts` of the TypeScript engine.
import std/[strutils]
import types except layerOf

const TransparentColor* = GbaColor(r: 31, g: 0, b: 31) ## magenta convention

proc clamp5*(v: float): int {.inline.} =
  max(0, min(31, int(v + 0.5)))

proc rgb8ToGba*(r, g, b: int): GbaColor {.inline.} =
  ## Snap an 8-bit RGB triplet to GBA 5-bit channels (JS Math.round parity:
  ## all inputs are non-negative, so round-half-up == round-half-away).
  result = GbaColor(
    r: clamp5((r.float / 255.0) * 31.0),
    g: clamp5((g.float / 255.0) * 31.0),
    b: clamp5((b.float / 255.0) * 31.0),
  )

proc gbaToRgb8*(c: GbaColor): tuple[r, g, b: int] {.inline.} =
  ## Expand to 8-bit RGB for rendering / JASC palettes.
  (
    int(((c.r.float / 31.0) * 255.0) + 0.5),
    int(((c.g.float / 31.0) * 255.0) + 0.5),
    int(((c.b.float / 31.0) * 255.0) + 0.5),
  )

proc bgr15*(c: GbaColor): int {.inline.} =
  ## Pack to the 15-bit BGR halfword used by GBA palettes.
  ((c.b and 31) shl 10) or ((c.g and 31) shl 5) or (c.r and 31)

proc fromKey15*(key: int): GbaColor {.inline.} =
  ## Inverse of key15 (bit-exact): 15-bit BGR key → GbaColor.
  GbaColor(r: key and 31, g: (key shr 5) and 31, b: (key shr 10) and 31)

proc key15*(r, g, b: int): int {.inline.} =
  ## Fast 15-bit key — bit-exact with bgr15(rgb8ToGba(r,g,b)).
  (int(((r.float / 255.0) * 31.0) + 0.5)) or
    (int(((g.float / 255.0) * 31.0) + 0.5) shl 5) or
    (int(((b.float / 255.0) * 31.0) + 0.5) shl 10)

proc gbaHex24*(c: GbaColor): string =
  ## '#RRGGBB' of the expanded 8-bit value.
  let (r, g, b) = gbaToRgb8(c)
  toLowerAscii("#" & r.toHex(2) & g.toHex(2) & b.toHex(2))

proc formatBgr15*(c: GbaColor): string =
  ## '0x7FFF' style packing display.
  "0x" & toUpperAscii(bgr15(c).toHex(4))

proc isMagenta*(c: GbaColor): bool {.inline.} =
  c.r == 31 and c.g == 0 and c.b == 31

proc isTransparentPixel*(r, g, b, a: int): bool {.inline.} =
  ## Is this 8-bit pixel transparent for index-aware import?
  if a < 128: return true
  r == 255 and g == 0 and b == 255 # classic spritesheet key color

proc opaqueCount*(palette: openArray[GbaColor]): int =
  ## Non-filler entry count; slot 0 never counts.
  for i in 1 ..< palette.len:
    if not isMagenta(palette[i]): inc result

proc effectivePalette*(sheet: Tilesheet, blk: Block): seq[GbaColor] =
  ## The palette that renders one block: its colour-group palette when
  ## grouped, else the sheet primary.
  if blk.palette > 0 and sheet.groups.len > 0:
    for g in sheet.groups:
      if g.id == blk.palette:
        return g.palette
  sheet.palette

proc normalizePalette16*(raw: openArray[GbaColor], fallback: openArray[GbaColor]): seq[GbaColor] =
  ## Defensive 16-entry copy: missing/short entries fall back to `fallback`.
  result = newSeq[GbaColor](16)
  for i in 0 ..< 16:
    if i < raw.len:
      result[i] = raw[i]
    elif i < fallback.len:
      result[i] = fallback[i]
    else:
      result[i] = TransparentColor
