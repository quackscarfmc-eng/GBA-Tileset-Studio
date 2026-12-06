## Index-aware GBA color quantization: RGBA → 16-color indexed palette
## (15-bit snapped). Port of `src/lib/gba/quantize.ts` — hot paths use
## fixed 32768-entry LUTs instead of hash tables.
import std/[algorithm, sequtils]
import types, color, image

type
  QuantizeOptions* = object
    ## Reserve index 0 for transparency (alpha<128 or pure magenta).
    reserveTransparent*: bool = true
    ## Usable opaque colors: 15 with transparency reserved, else 16.
    ## Values > 16 grow the palette (up to 256 entries) — the RAW import mode
    ## passes 255 so up to 255 opaque colours survive verbatim.
    maxColors*: int = 0
    ## When the image has more colours than the palette: keep the most
    ## frequent `maxColors` VERBATIM and nearest-map the rest, instead of
    ## median-cut averaging. Off by default (TS-parity median cut).
    topExact*: bool = false

  QuantizeProgress* = proc(done, total: int) {.gcsafe, closure.}

  QuantizeResult* = object
    palette*: seq[GbaColor]      ## 16 entries (256 when maxColors > 15)
    indexed*: seq[uint8]         ## one palette index (0..255) per source pixel
    width*, height*: int
    transparentCount*: int
    keptColors*: int             ## source 15-bit colours present verbatim
    approxPixels*: int           ## opaque pixels whose colour had to shift
    uniqueColors*: int           ## distinct source 15-bit colours (histogram)

  Box = object
    colors: seq[GbaColor]
    weights: seq[int]

const
  LumaR = 30
  LumaG = 59
  LumaB = 11

proc chanWeight(ch: int): int =
  if ch == 0: LumaR elif ch == 1: LumaG else: LumaB

proc chanOf(c: GbaColor, ch: int): int =
  if ch == 0: c.r elif ch == 1: c.g else: c.b

proc medianCut(keys: openArray[int], colors: openArray[GbaColor],
               weights: openArray[int], n: int): seq[GbaColor] =
  ## Longest-channel weighted median cut over a 15-bit color histogram.
  if colors.len == 0: return
  var boxes = newSeq[Box](1)
  boxes[0].colors = @colors
  boxes[0].weights = newSeq[int](keys.len)
  for i in 0 ..< keys.len:
    boxes[0].weights[i] = weights[i]

  proc totalWeight(b: Box): int =
    for w in b.weights: result += w

  proc split(box: Box): tuple[a: Box, b: Box] =
    if box.colors.len < 2: return
    # longest channel by weighted spread
    var channel = 0
    var bestSpread = -1
    for ch in 0 ..< 3:
      var mn = 32
      var mx = -1
      for c in box.colors:
        let v = chanOf(c, ch)
        if v < mn: mn = v
        if v > mx: mx = v
      let spread = (mx - mn) * chanWeight(ch)
      if spread > bestSpread:
        bestSpread = spread
        channel = ch
    if bestSpread <= 0: return
    var paired = newSeq[tuple[c: GbaColor, w: int]](box.colors.len)
    for i in 0 ..< box.colors.len:
      paired[i] = (box.colors[i], box.weights[i])
    paired.sort(proc(x, y: tuple[c: GbaColor, w: int]): int =
      chanOf(x.c, channel) - chanOf(y.c, channel))
    let total = totalWeight(box)
    var acc = 0
    var cut = 0
    for i in 0 ..< paired.len:
      acc += paired[i].w
      if acc.float >= total.float / 2.0:
        cut = min(max(i + 1, 1), paired.len - 1)
        break
    proc mk(lo, hi: int): Box =
      result.colors = newSeq[GbaColor](hi - lo)
      result.weights = newSeq[int](hi - lo)
      for j in lo ..< hi:
        result.colors[j - lo] = paired[j].c
        result.weights[j - lo] = paired[j].w
    result = (mk(0, cut), mk(cut, paired.len))

  while boxes.len < n:
    # expand the box with the largest weighted count that can still split
    boxes.sort(proc(x, y: Box): int = totalWeight(y) - totalWeight(x))
    var didSplit = false
    for i in 0 ..< boxes.len:
      let parts = split(boxes[i])
      if parts.a.colors.len > 0 or parts.b.colors.len > 0:
        boxes.delete(i)
        boxes.insert(parts.a, i)
        boxes.insert(parts.b, i + 1)
        didSplit = true
        break
    if not didSplit: break

  # empty boxes must never reach the palette
  for box in boxes:
    if box.colors.len == 0: continue
    var tr, tg, tb, tw = 0
    for i in 0 ..< box.colors.len:
      let w = box.weights[i]
      tr += box.colors[i].r * w
      tg += box.colors[i].g * w
      tb += box.colors[i].b * w
      tw += w
    if tw == 0:
      # no weight information — fall back to the box mean
      for c in box.colors:
        tr += c.r; tg += c.g; tb += c.b
      let n2 = box.colors.len
      result.add GbaColor(r: int(tr.float / n2.float + 0.5),
                          g: int(tg.float / n2.float + 0.5),
                          b: int(tb.float / n2.float + 0.5))
    else:
      result.add GbaColor(r: int(tr.float / tw.float + 0.5),
                          g: int(tg.float / tw.float + 0.5),
                          b: int(tb.float / tw.float + 0.5))

proc makePaletteLut(palette: openArray[GbaColor], fromIdx, limit: int): tuple[rgb: seq[uint8], fromIdx: int, limit: int] =
  ## Precomputed rgb8 per palette entry (only REAL colors are searchable —
  ## magenta filler slots stay out of range).
  var rgb = newSeq[uint8](palette.len * 3)
  let last = max(fromIdx, min(limit, palette.len))
  for i in fromIdx ..< last:
    let (r, g, b) = gbaToRgb8(palette[i])
    rgb[i * 3] = uint8(r)
    rgb[i * 3 + 1] = uint8(g)
    rgb[i * 3 + 2] = uint8(b)
  result = (rgb, fromIdx, last)

proc nearestIndex(lut: tuple[rgb: seq[uint8], fromIdx: int, limit: int], r, g, b: int): int =
  ## Nearest palette index by luma-weighted squared rgb distance.
  var best = lut.fromIdx
  var bestD = high(int)
  for i in lut.fromIdx ..< lut.limit:
    let dr = r - lut.rgb[i * 3].int
    let dg = g - lut.rgb[i * 3 + 1].int
    let db = b - lut.rgb[i * 3 + 2].int
    let d = dr * dr * LumaR + dg * dg * LumaG + db * db * LumaB
    if d < bestD:
      bestD = d
      best = i
  best

proc buildPaletteFromHistogram*(keys: openArray[int], counts: openArray[int],
                                maxOpaque: int): seq[GbaColor] =
  ## Optimized GBA palette from a weighted 15-bit histogram: exact frequency
  ## ordering when it fits, weighted median cut otherwise.
  if keys.len == 0: return
  if keys.len <= maxOpaque:
    var pairs = newSeq[tuple[k, n: int]](keys.len)
    for i in 0 ..< keys.len:
      pairs[i] = (keys[i], counts[i])
    pairs.sort(proc(x, y: tuple[k, n: int]): int = y.n - x.n)
    for p in pairs:
      result.add fromKey15(p.k)
    return
  var colors = newSeq[GbaColor](keys.len)
  var weights = newSeq[int](keys.len)
  for i in 0 ..< keys.len:
    colors[i] = fromKey15(keys[i])
    weights[i] = counts[i]
  medianCut(keys, colors, weights, maxOpaque)

proc quantizeToGba*(img: RgbaImage, opts: QuantizeOptions = QuantizeOptions(),
                    progress: QuantizeProgress = nil): QuantizeResult =
  ## Quantize RGBA pixels into a GBA palette + index map.
  ## Index-aware: exact 15-bit matches always win; transparency stays at 0.
  ## With `maxColors` > 15 the palette grows past 16 entries (raw import);
  ## with `topExact` over-palette images keep their most frequent colours
  ## verbatim instead of being averaged by the median cut.
  let reserveTransparent = opts.reserveTransparent
  let maxOpaque = if opts.maxColors > 0: opts.maxColors
                  elif reserveTransparent: OpaqueColorsPerPalette
                  else: 16
  let total = img.width * img.height
  let progressEvery = max(1, 1 shl 20)   # fire the callback ~every MiB

  var counts: array[32768, int32]
  var slotLut: array[32768, int32]
  for k in 0 ..< 32768: slotLut[k] = -1
  var colors = newSeq[GbaColor](0)
  var keys = newSeq[int](0)
  var indexed = newSeq[uint8](total)
  var isTrans = newSeq[uint8](total)
  var transparentCount = 0

  # pass 1: histogram of opaque 15-bit colors (fixed LUTs, no hashing)
  var p = 0
  while p < total:
    let i = p * 4
    let r = img.data[i].ord
    let g = img.data[i + 1].ord
    let b = img.data[i + 2].ord
    let a = img.data[i + 3].ord
    if reserveTransparent and isTransparentPixel(r, g, b, a):
      isTrans[p] = 1
      inc transparentCount
      inc p
      continue
    let k = key15(r, g, b)
    let s = slotLut[k]
    if s < 0:
      slotLut[k] = colors.len.int32
      keys.add k
      colors.add rgb8ToGba(r, g, b)
      counts[k] = 1
    else:
      inc counts[k]
    inc p
    if not progress.isNil and (p and (progressEvery - 1)) == 0:
      progress(p, total)
  if not progress.isNil: progress(total, total)

  # exact path keeps every 15-bit color verbatim, sorted by frequency
  var opaqueColors = newSeq[GbaColor](0)
  let overPalette = colors.len > maxOpaque
  if not overPalette:
    var order = newSeq[tuple[c: GbaColor, n: int]](colors.len)
    for i in 0 ..< colors.len:
      order[i] = (colors[i], counts[keys[i]])
    order.sort(proc(x, y: tuple[c: GbaColor, n: int]): int = y.n - x.n)
    for o in order: opaqueColors.add o.c
  elif opts.topExact:
    # raw mode: the most frequent `maxOpaque` colours VERBATIM (frequency
    # order, like the exact path); everything else nearest-maps onto them
    var order = newSeq[tuple[c: GbaColor, n: int]](colors.len)
    for i in 0 ..< colors.len:
      order[i] = (colors[i], counts[keys[i]])
    order.sort(proc(x, y: tuple[c: GbaColor, n: int]): int = y.n - x.n)
    for i in 0 ..< min(maxOpaque, order.len):
      opaqueColors.add order[i].c
  else:
    var weights = newSeq[int](keys.len)
    for i in 0 ..< keys.len:
      weights[i] = counts[keys[i]]
    opaqueColors = medianCut(keys, colors, weights, maxOpaque)

  # palette size: 16 for the classic GBA shape; maxOpaque(+1) when the raw
  # mode asked for a bigger one. Defaults produce the exact old bytes.
  let palLen = max(16, maxOpaque + (if reserveTransparent: 1 else: 0))
  var palette = newSeqWith(palLen, TransparentColor)
  if reserveTransparent: palette[0] = TransparentColor
  for i in 0 ..< min(maxOpaque, opaqueColors.len):
    palette[if reserveTransparent: i + 1 else: i] = opaqueColors[i]

  # pass 2: map pixels through a 15-bit-key → palette-index LUT
  let searchFrom = if reserveTransparent: 1 else: 0
  var lut: array[32768, int16]
  for k in 0 ..< 32768: lut[k] = -1
  let palLut = makePaletteLut(palette, searchFrom, searchFrom + opaqueColors.len)

  if not overPalette:
    # exact-match mode: every histogram color resolves to its nearest entry
    for ci in 0 ..< colors.len:
      let (r, g, b) = gbaToRgb8(colors[ci])
      lut[keys[ci]] = int16(nearestIndex(palLut, r, g, b))

  # which source colours survived verbatim (for the kept/approx stats):
  # mark the 15-bit keys of every palette entry, then walk the histogram
  var keptLut: array[32768, bool]
  for c in opaqueColors: keptLut[bgr15(c)] = true
  var keptColors = 0
  var approxPixels = 0
  for ci in 0 ..< keys.len:
    if keptLut[keys[ci]]: inc keptColors
    else: approxPixels += counts[keys[ci]]

  p = 0
  while p < total:
    if reserveTransparent and isTrans[p] == 1:
      indexed[p] = 0
      inc p
      continue
    let i = p * 4
    let r = img.data[i].ord
    let g = img.data[i + 1].ord
    let b = img.data[i + 2].ord
    let k = key15(r, g, b)
    var idx = lut[k].int
    if idx < 0:
      # miss path (≤ once per unique color): exact semantics via gbaToRgb8
      let snapped = rgb8ToGba(r, g, b)
      let (r8, g8, b8) = gbaToRgb8(snapped)
      idx = nearestIndex(palLut, r8, g8, b8)
      lut[k] = int16(idx)
    indexed[p] = uint8(idx)
    inc p
    if not progress.isNil and (p and (progressEvery - 1)) == 0:
      progress(p, total)
  if not progress.isNil: progress(total, total)

  result = QuantizeResult(
    palette: palette,
    indexed: indexed,
    width: img.width,
    height: img.height,
    transparentCount: transparentCount,
    keptColors: keptColors,
    approxPixels: approxPixels,
    uniqueColors: keys.len,
  )
