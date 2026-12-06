## Smart tile-grid detection ("smart tile indexer") + grid normalization.
##
## The legacy detector (rescale.detectTileSize) scored six fixed candidate
## sizes on an origin-aligned grid. This module replaces it with a full scan:
##
##  - every pitch from 4 to 64 px (not just 8/16/24/32/48/64),
##  - every grid origin offset (0 ..< pitch) per axis — sheets whose art does
##    not start at pixel (0,0) are detected correctly,
##  - separator bands (1..4 px of solid colour/transparency between tiles,
##    pitch = tile + separator) via a second-peak analysis on the per-class
##    boundary-energy profile, confirmed by internal-uniformity: a separator
##    column is nearly constant down the sheet, so its self-energy is far
##    below the art's,
##  - a 0..1 confidence score so the UI can show how sure the detection is.
##
## `normalizeGrid` then repacks a detected (offset / separator) grid into a
## tightly packed tile grid, which is what the import pipeline slices. The
## legacy `detectTileSize` delegates here, so every auto path (GUI + CLI
## `--tile auto`) becomes smart without changing its contract: it still
## returns 0 for "nothing stood out / ambiguous" and callers fall back to 16.
import std/[math]
import types, image, color

const
  SmartMinPitch* = 4        ## smallest grid pitch considered (px)
  SmartMaxPitch* = 64       ## largest grid pitch considered (px)
  SmartMaxSep = 4           ## separator bands wider than this are not bands
  SmartMargin = 1.15'f64    ## boundary/interior ratio must clear this ...
  SmartPeak2 = 0.45'f64     ## ... and the 2nd peak must reach this fraction
  SmartSelfRatio = 0.25'f64 ## separator self-energy vs content self-energy
  SmartOriginDomination = 1.5'f64 ## offset class vs runner-up class mean
  SmartEps = 1e-6'f64

type
  SmartGrid* = object
    found*: bool            ## a grid stood out (score cleared the margin)
    tileX*: int             ## detected tile width (px)
    tileY*: int             ## detected tile height (px)
    pitchX*: int            ## full grid period horizontally (tile + gap)
    pitchY*: int            ## full grid period vertically
    offX*: int              ## first tile's content starts at this column
    offY*: int              ## first tile's content starts at this row
    sepX*: int              ## separator width between tiles horizontally
    sepY*: int              ## separator width between tiles vertically
    confidence*: float      ## 0..1 (1 - 1/score, weakest axis)
    note*: string           ## one-line human summary for the UI / toast

func smartEdge(d: string, i, j: int): float64 {.inline.} =
  ## Visible edge strength between the neighbouring pixels at byte offsets
  ## i and j: 0 when both sides are transparent (incl. the magenta key),
  ## otherwise RGB distance plus an alpha-difference term.
  let a1 = d[i + 3].ord
  let a2 = d[j + 3].ord
  if a1 < 128 and a2 < 128: return 0.0
  if isTransparentPixel(d[i].ord, d[i + 1].ord, d[i + 2].ord, a1) and
     isTransparentPixel(d[j].ord, d[j + 1].ord, d[j + 2].ord, a2): return 0.0
  let dr = float64(d[i].ord - d[j].ord)
  let dg = float64(d[i + 1].ord - d[j + 1].ord)
  let db = float64(d[i + 2].ord - d[j + 2].ord)
  result = sqrt(dr * dr + dg * dg + db * db) + float64(abs(a1 - a2)) * 0.5

proc colProfiles*(img: RgbaImage, stride: int):
    tuple[edge, selfE: seq[float64]] =
  ## Per-column boundary energy (sum over sampled rows of the edge between
  ## (x-1,y) and (x,y)) and per-column self energy (edge between (x,y) and
  ## (x,y+1) — near zero for a solid separator column).
  result.edge.newSeq(img.width)
  result.selfE.newSeq(img.width)
  if img.height < 2 or img.width < 2: return
  var y = 0
  while y < img.height:
    let row = y * img.width * 4
    let nxt = (if y + 1 < img.height: row + img.width * 4 else: row)
    for x in 1 ..< img.width:
      let i = row + x * 4
      result.edge[x] += smartEdge(img.data, i - 4, i)
      result.selfE[x] += smartEdge(img.data, i, nxt + x * 4)
    inc y, stride

proc rowProfiles*(img: RgbaImage, stride: int):
    tuple[edge, selfE: seq[float64]] =
  ## Per-row boundary energy (edge between (x,y-1) and (x,y)) and per-row
  ## self energy (edge between (x,y) and (x+1,y) — near zero for a solid
  ## separator row).
  result.edge.newSeq(img.height)
  result.selfE.newSeq(img.height)
  if img.width < 2 or img.height < 2: return
  for y in 1 ..< img.height:
    let row = y * img.width * 4
    let prev = row - img.width * 4
    var x = 0
    while x < img.width:
      let i = row + x * 4
      result.edge[y] += smartEdge(img.data, prev + x * 4, i)
      let nxt = i + (if x + 1 < img.width: 4 else: 0)
      result.selfE[y] += smartEdge(img.data, i, nxt)
      inc x, stride

proc buildKey*(edgeP: seq[float64], p, o1, o2: int): seq[int] =
  ## Sorted line positions of a grid hypothesis (the columns belonging to
  ## class o1 and o2 at pitch p, x >= 1). Hypotheses covering the same
  ## lines are the same grid at coarser pitches — grouped to the finest.
  for x in 1 ..< edgeP.len:
    let k = x mod p
    if k == o1 or k == o2: result.add x

proc evalAxisPitch*(edgeP: seq[float64], p: int):
    tuple[score: float64, cnt: int, o1, o2: int, valid: bool] =
  ## Best grid hypothesis for one axis at ONE pitch. Grid lines live at
  ## x ≡ o (mod p), x >= 1. Scores both single-class hypotheses (a plain
  ## grid) and two-class hypotheses (a separator sheet: the art|gap and
  ## gap|art transitions are BOTH strong periodic lines, so counting only
  ## one leaves the other polluting the interior mean and hides the pitch).
  ## `cnt` is the winning hypothesis' line-sample count; o2 = -1 for a
  ## singleton hypothesis.
  result = (0.0, 0, 0, -1, false)
  let n = edgeP.len
  if n < SmartMinPitch * 2: return
  var clsSum = newSeq[float64](p)
  var clsCnt = newSeq[int](p)
  var totSum = 0.0'f64
  var totCnt = 0
  for x in 1 ..< n:
    let k = x mod p
    clsSum[k] += edgeP[x]
    inc clsCnt[k]
    totSum += edgeP[x]
    inc totCnt
  if totCnt < 4: return
  # singleton hypotheses
  var sScore = 0.0'f64
  var sOff = -1
  var sCnt = 0
  for o in 0 ..< p:
    let lineCnt = clsCnt[o]
    let interiorCnt = totCnt - lineCnt
    if lineCnt < 1 or interiorCnt < 2: continue
    let lineMean = clsSum[o] / float64(lineCnt)
    let interiorMean = (totSum - clsSum[o]) / float64(interiorCnt)
    let score = lineMean / (interiorMean + SmartEps)
    if score > sScore:
      sScore = score
      sOff = o
      sCnt = lineCnt
  if sOff >= 0:
    result = (sScore, sCnt, sOff, -1, true)
  # two-class hypotheses (separator grids): o1 < o2, combined line set
  for o1 in 0 ..< p:
    if clsCnt[o1] < 1: continue
    for o2 in (o1 + 1) ..< p:
      if clsCnt[o2] < 1: continue
      let lineCnt = clsCnt[o1] + clsCnt[o2]
      let interiorCnt = totCnt - lineCnt
      if interiorCnt < 2: continue
      let lineMean = (clsSum[o1] + clsSum[o2]) / float64(lineCnt)
      let interiorMean = (totSum - clsSum[o1] - clsSum[o2]) / float64(interiorCnt)
      let score = lineMean / (interiorMean + SmartEps)
      if score > result.score:
        result = (score, lineCnt, o1, o2, true)

proc classMeans*(edgeP, selfP: seq[float64], p: int):
    tuple[m, selfM: seq[float64]] =
  ## Per-class mean boundary and self energies for the winning pitch.
  result.m.newSeq(p)
  result.selfM.newSeq(p)
  var cnt = newSeq[int](p)
  for x in 1 ..< edgeP.len:
    let k = x mod p
    result.m[k] += edgeP[x]
    result.selfM[k] += selfP[x]
    inc cnt[k]
  for k in 0 ..< p:
    if cnt[k] > 0:
      result.m[k] /= float64(cnt[k])
      result.selfM[k] /= float64(cnt[k])

proc refineSeparator*(m, selfM: seq[float64], p, peak1: int):
    tuple[tile, off, sep: int, ok: bool] =
  ## Second-peak separator analysis for one axis. A real separator shows up
  ## as a second strong peak one tile-width away from the primary; the band
  ## between the peaks (exclusive) is the separator column(s). Note the two
  ## peaks of a 1px-separator sheet ARE adjacent in class space (tile 16 +
  ## gap 1 -> classes 0 and 16 at pitch 17), so only the primary itself is
  ## excluded from the peak2 search.
  result = (p, peak1, 0, false)
  if p < SmartMinPitch * 2: return
  var peak2 = -1
  var best2 = 0.0'f64
  for j in 0 ..< p:
    if j == peak1: continue
    if m[j] > best2:
      best2 = m[j]
      peak2 = j
  if peak2 < 0: return
  let p1 = m[peak1]
  if p1 <= 0.0 or best2 < SmartPeak2 * p1: return
  # two candidate splits: content starts at peak1 (width d1, the band up to
  # peak2 is the separator) or content starts at peak2 (width d2). For
  # pitch >= 9 at most one of them can carry a 1..4 px separator.
  let d1 = (peak2 - peak1 + p) mod p
  let d2 = p - d1
  type
    Split = tuple[tile, origin: int]
  var cands: seq[Split] = @[]
  for cand in [(d1, peak1), (d2, peak2)]:
    let (tile, origin) = cand
    let sep = p - tile
    if tile < SmartMinPitch or sep < 1 or sep > SmartMaxSep: continue
    cands.add (tile, origin)
  if cands.len == 0: return
  if cands.len == 1:
    # sole geometric interpretation: accept it when the excluded band is
    # separator-like OR the content carries no self-energy signal at all
    # (flat art); otherwise the "peak2" was likely just art structure
    var uSep = 0.0'f64
    var nSep = 0
    var uCon = 0.0'f64
    var nCon = 0
    for j in 0 ..< p:
      if ((j - cands[0].origin + p) mod p) < cands[0].tile:
        uCon += selfM[j]
        inc nCon
      else:
        uSep += selfM[j]
        inc nSep
    if nSep == 0 or nCon == 0: return
    let uSepM = uSep / float64(nSep)
    let uConM = uCon / float64(nCon)
    if uConM > 0.0 and uSepM > SmartSelfRatio * uConM: return
    result = (cands[0].tile, cands[0].origin, p - cands[0].tile, true)
    return
  # ambiguous split: pick the candidate whose excluded band is most
  # separator-like (near-constant columns -> low self-energy)
  var bestU = 0.0'f64
  var bestI = -1
  for i in 0 ..< cands.len:
    let cand = cands[i]
    var uSep = 0.0'f64
    var nSep = 0
    var uCon = 0.0'f64
    var nCon = 0
    for j in 0 ..< p:
      if ((j - cand.origin + p) mod p) < cand.tile:
        uCon += selfM[j]
        inc nCon
      else:
        uSep += selfM[j]
        inc nSep
    if nSep == 0 or nCon == 0: continue
    let uSepM = uSep / float64(nSep)
    let uConM = uCon / float64(nCon)
    if uConM <= 0.0: continue
    if uSepM <= SmartSelfRatio * uConM:
      if bestI < 0 or uSepM < bestU:
        bestU = uSepM
        bestI = i
  if bestI >= 0:
    result = (cands[bestI].tile, cands[bestI].origin,
              p - cands[bestI].tile, true)

proc smartDetectGrid*(img: RgbaImage): SmartGrid =
  ## Detect the tile grid of a tileset image: tile size, grid pitch (tile +
  ## separator), origin offset per axis, confidence and a summary note.
  ## found = false for flat images or ambiguous grids (the caller falls back
  ## to the native 16 px grid), matching detectTileSize's contract.
  if img.width < SmartMinPitch or img.height < SmartMinPitch or
      img.width * img.height < SmartMinPitch * SmartMinPitch * 2:
    return SmartGrid()
  let stride = if img.width * img.height > 262144: 2 else: 1
  let (colE, colS) = colProfiles(img, stride)
  let (rowE, rowS) = rowProfiles(img, stride)

  # ------------------------------------------------------------------
  # hypothesis scan: per pitch keep the best singleton/pair hypothesis
  # with its score and the exact line set it claims
  # ------------------------------------------------------------------
  type Hyp = object
    pitch: int
    score: float64
    keyX, keyY: seq[int]
    xValid, yValid: bool

  var hyps: seq[Hyp] = @[]
  for p in SmartMinPitch .. SmartMaxPitch:
    let ex = evalAxisPitch(colE, p)
    let ey = evalAxisPitch(rowE, p)
    var s = 0.0'f64
    if ex.valid and ey.valid:
      s = min(ex.score, ey.score)
    elif ex.valid: s = ex.score
    elif ey.valid: s = ey.score
    else: continue
    hyps.add Hyp(pitch: p, score: s,
                 keyX: buildKey(colE, p, ex.o1, ex.o2),
                 keyY: buildKey(rowE, p, ey.o1, ey.o2),
                 xValid: ex.valid, yValid: ey.valid)
  var bestScore = 0.0'f64
  for h in hyps:
    if h.score > bestScore: bestScore = h.score
  if bestScore < SmartMargin:
    return SmartGrid()   # nothing stood out -> caller uses 16

  # ------------------------------------------------------------------
  # selection among hypotheses (all scores >= margin):
  #
  #  * "thin" hypotheses claim at most 2 lines per axis. A single strong
  #    boundary confirms every pitch larger than its position equally
  #    (the degenerate 48..64 family on a 64px sheet), so a thin winner
  #    must beat the best multi-line ("thick") hypothesis by a wide
  #    factor — which only happens when the sheet genuinely has just one
  #    interior line per axis (e.g. a 2x2 sheet of 32px tiles).
  #  * hypotheses covering the SAME line set are the same grid expressed
  #    at coarser pitches; each set collapses to its finest pitch, and
  #    the group score is that pitch's score.
  #  * the winner is the group with the best score.
  # ------------------------------------------------------------------
  const SmartThinFactor = 1.5'f64
  proc isThin(h: Hyp): bool = h.keyX.len <= 2 and h.keyY.len <= 2

  proc bestGroup(hs: seq[Hyp]): Hyp =
    ## collapse same-line-set hypotheses to their finest pitch, then take
    ## the group with the highest score (ties: the smaller pitch)
    var keysX: seq[seq[int]] = @[]
    var keysY: seq[seq[int]] = @[]
    var reps: seq[Hyp] = @[]
    for h in hs:
      var found = false
      for gi in 0 ..< keysX.len:
        if keysX[gi] == h.keyX and keysY[gi] == h.keyY:
          found = true
          break
      if not found:
        keysX.add h.keyX
        keysY.add h.keyY
        reps.add h          # first (=> smallest) pitch carrying this set
    for gi in 0 ..< reps.len:
      if gi == 0 or reps[gi].score > result.score:
        result = reps[gi]

  var thick: seq[Hyp] = @[]
  var thin: seq[Hyp] = @[]
  for h in hyps:
    if isThin(h): thin.add h
    else: thick.add h
  let thickBest = bestGroup(thick)
  let thinBest = bestGroup(thin)
  var winner: Hyp
  if thin.len > 0 and (thick.len == 0 or
      thinBest.score >= SmartThinFactor * thickBest.score):
    winner = thinBest
  elif thick.len > 0:
    winner = thickBest
  else:
    return SmartGrid()
  let bestScoreAdj = winner.score
  let p = winner.pitch
  let xValid = winner.xValid
  let yValid = winner.yValid

  var g = SmartGrid(found: true, pitchX: p, pitchY: p)
  var tileX = p
  var tileY = p
  if xValid:
    let (m, sm) = classMeans(colE, colS, p)
    var peak1 = 0
    for j in 1 ..< p:
      if m[j] > m[peak1]: peak1 = j
    var second = 0.0'f64
    for j in 0 ..< p:
      if j != peak1 and m[j] > second: second = m[j]
    let r = refineSeparator(m, sm, p, peak1)
    tileX = r.tile
    if r.ok:
      g.offX = r.off
      g.sepX = r.sep
    elif m[peak1] >= SmartOriginDomination * second:
      # no separator: a genuine offset grid has one clearly dominant
      # boundary class; report its position as the origin
      g.offX = peak1
    else:
      # several comparably strong classes (art structure, outlines) ->
      # trust the image origin rather than risk a shifted crop
      g.offX = 0
  else:
    g.offX = 0
  if yValid:
    let (m, sm) = classMeans(rowE, rowS, p)
    var peak1 = 0
    for j in 1 ..< p:
      if m[j] > m[peak1]: peak1 = j
    var second = 0.0'f64
    for j in 0 ..< p:
      if j != peak1 and m[j] > second: second = m[j]
    let r = refineSeparator(m, sm, p, peak1)
    tileY = r.tile
    if r.ok:
      g.offY = r.off
      g.sepY = r.sep
    elif m[peak1] >= SmartOriginDomination * second:
      g.offY = peak1
    else:
      g.offY = 0
  else:
    g.offY = 0
  # separators are honoured only when both axes agree on the tile size (the
  # engine's blocks are square 16x16); otherwise keep the plain pitched grid
  if g.sepX != g.sepY or tileX != tileY:
    g.sepX = 0
    g.sepY = 0
    tileX = p
    tileY = p
  g.tileX = tileX
  g.tileY = tileY
  g.pitchX = g.tileX + g.sepX
  g.pitchY = g.tileY + g.sepY
  var conf = 1.0 - 1.0 / max(bestScoreAdj, 1.0)
  if not xValid or not yValid: conf *= 0.85
  g.confidence = clamp(conf, 0.0, 0.99)
  var s = "smart detect: " & $g.tileX & "x" & $g.tileY & " px tiles"
  if g.sepX > 0:
    s.add ", " & $g.sepX & " px gaps (pitch " & $g.pitchX & ")"
  if g.offX != 0 or g.offY != 0:
    s.add ", origin (" & $g.offX & "," & $g.offY & ")"
  s.add " - " & $int(g.confidence * 100.0 + 0.5) & "% match"
  g.note = s
  g

proc normalizeGrid*(img: RgbaImage, g: SmartGrid): RgbaImage =
  ## Repack a detected (offset / separator) grid into a tightly packed grid
  ## of tile x tile tiles. Tiles whose source rect runs past the image edge
  ## are padded with transparent pixels. A grid that is already tight
  ## (pitch == tile, zero offsets) returns the image unchanged.
  if not g.found or (g.pitchX == g.tileX and g.pitchY == g.tileY and
                     g.offX == 0 and g.offY == 0):
    return img
  let t = g.tileX
  let th = g.tileY
  let cols = if img.width > g.offX: ceilDiv(img.width - g.offX, g.pitchX) else: 0
  let rows = if img.height > g.offY: ceilDiv(img.height - g.offY, g.pitchY) else: 0
  if cols < 1 or rows < 1: return img
  result = RgbaImage(width: cols * t, height: rows * th,
                     data: newString(cols * t * rows * th * 4))
  for r in 0 ..< rows:
    for c in 0 ..< cols:
      let sx = g.offX + c * g.pitchX
      let sy = g.offY + r * g.pitchY
      for y in 0 ..< th:
        let iy = sy + y
        if iy < 0 or iy >= img.height: continue
        let srcRow = (iy * img.width + sx) * 4
        let dstRow = ((r * th + y) * result.width + c * t) * 4
        for x in 0 ..< t:
          let ix = sx + x
          if ix < 0 or ix >= img.width: continue
          let si = srcRow + x * 4
          let di = dstRow + x * 4
          result.data[di] = img.data[si]
          result.data[di + 1] = img.data[si + 1]
          result.data[di + 2] = img.data[si + 2]
          result.data[di + 3] = img.data[si + 3]

proc cropCellsTight*(img: RgbaImage, g: SmartGrid,
                     c0, r0, cols, rows: int): RgbaImage =
  ## The selected cell range of grid `g` as a TIGHT image: each cell's tile
  ## content (origin + pitch honoured) is copied in order, so separator gaps
  ## between the selected tiles never enter the crop and the result can be
  ## sliced at tile steps directly. Out-of-image tails are transparent.
  ## A plain grid (pitch == tile, zero origin) reduces to the straight
  ## pixel rectangle starting at the first selected cell.
  let t = max(1, g.tileX)
  let th = max(1, g.tileY)
  result = RgbaImage(width: cols * t, height: rows * th,
                     data: newString(cols * t * rows * th * 4))
  for r in 0 ..< rows:
    for c in 0 ..< cols:
      let sx = g.offX + (c0 + c) * g.pitchX
      let sy = g.offY + (r0 + r) * g.pitchY
      for y in 0 ..< th:
        let iy = sy + y
        if iy < 0 or iy >= img.height: continue
        let srcRow = (iy * img.width + sx) * 4
        let dstRow = ((r * th + y) * result.width + c * t) * 4
        for x in 0 ..< t:
          let ix = sx + x
          if ix < 0 or ix >= img.width: continue
          let si = srcRow + x * 4
          let di = dstRow + x * 4
          result.data[di] = img.data[si]
          result.data[di + 1] = img.data[si + 1]
          result.data[di + 2] = img.data[si + 2]
          result.data[di + 3] = img.data[si + 3]
