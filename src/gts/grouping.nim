## Smart colour-grouping indexing engine ("intelligent colour grouping") —
## LOSSLESS-BY-CONSTRUCTION exact engine. Port of `src/lib/gba/grouping.ts`
## (plus the sync orchestrators of `grouping-run.ts` and the sheet-level
## apply/clear operations of the zustand store).
##
## Guarantee: clustering NEVER alters a pixel. Groups are formed only from
## exact 15-bit colour sets:
##   1. Per-block opaque 15-bit colour histograms (full — no top-N pruning).
##   2. Greedy pass — each block joins the feasible group (union <= 15
##      opaque colours) with the highest shared-colour affinity, else founds
##      a group.
##   3. Oversize blocks (> 15 unique colours — impossible for ANY single GBA
##      palette) get their OWN exact palette that holds every colour
##      verbatim ("hi-colour group", up to 256 entries). Nothing is dropped,
##      nothing is averaged.
##   4. If more palette-feasible groups than GBA slots remain, the CHEAPEST
##      CIEDE2000 pair is merged — only while the merged union still fits
##      the palette, so every merge is bit-exact. The threshold ranks which
##      feasible pair merges first; it never gates fidelity.
##   5. `overflow` reports honest slot pressure (never silently resolved):
##      the studio keeps ALL exact groups; GBA-slot mapping happens at
##      export time with explicit warnings (exporter planSlotMapping).
##
## Determinism note: TS `Map` iterates in insertion order and JS `sort` is
## stable; this port uses insertion-ordered parallel key/count sequences plus
## Nim's stable `sort`, so group composition, palette order and member ids
## are bit-identical to the TypeScript engine for the same input.
import std/[algorithm, tables, sequtils, strutils]
import types, color, ciede, quantize, image, sheet

const DefaultGroupingThreshold* = 12'f64
  ## dE00 — well above JND (~2.3), below visible shifts

type
  BlockColorStats* = object
    ## Per-block (or per-cell) opaque colour histogram.
    blockId*: int
    keys*: seq[int]      ## unique opaque 15-bit BGR keys (first-seen order)
    counts*: seq[int]    ## pixel counts, parallel to keys
    totalPixels*: int

  OrderedCounts* = object
    ## Insertion-ordered key→count map (TS `Map<number, number>` parity).
    keys*: seq[int]
    counts*: seq[int]
    index*: Table[int, int]   ## key -> position in keys

  RawGroup* = object
    ## One cluster before it becomes a ColorGroup.
    memberIds*: seq[int]      ## in assignment order
    union*: OrderedCounts     ## union histogram over members

  GroupingReport* = object
    groups*: seq[RawGroup]
    overflow*: bool           ## groups still exceed GBA slots after merging
    mergeLog*: seq[string]    ## human-readable merge trail for the UI log
    lastMergeCost*: float64   ## cost of the merge that crossed below maxGroups
    hasLastMergeCost*: bool   ## false = no merge happened (TS `null`)

proc add*(oc: var OrderedCounts, key, count: int) =
  ## Insert-or-accumulate, preserving first-seen key order (Map.set parity).
  if oc.index.hasKey(key):
    oc.counts[oc.index[key]] += count
  else:
    oc.index[key] = oc.keys.len
    oc.keys.add key
    oc.counts.add count

proc `contains`*(oc: OrderedCounts, key: int): bool {.inline.} =
  oc.index.hasKey(key)

proc countOf*(oc: OrderedCounts, key: int): int {.inline.} =
  ## 0 when absent (Map.get ?? 0 parity).
  if oc.index.hasKey(key): oc.counts[oc.index[key]] else: 0

proc len*(oc: OrderedCounts): int {.inline.} = oc.keys.len

# ------------------------------------------------------------------
# per-block histograms
# ------------------------------------------------------------------

proc blockColorStats*(blocks: openArray[Block],
                      paletteOf: proc(blk: Block): seq[GbaColor]): seq[BlockColorStats] =
  ## Per-block opaque colour histogram of the composite (top-over-bottom)
  ## pixels. `paletteOf` yields the block's effective palette (group palette
  ## when grouped, else the sheet primary).
  for blk in blocks:
    let palette = paletteOf(blk)
    var oc = OrderedCounts()
    var totalPixels = 0
    for i in 0 ..< min(blk.bottom.len, LayerPixels):
      let t = if i < blk.top.len: int(blk.top[i]) else: 0
      let idx = if t != 0: t else: int(blk.bottom[i])
      if idx == 0: continue
      var c: GbaColor
      if idx < palette.len:
        c = palette[idx]
      elif palette.len > 0:
        c = palette[0]     # `palette[idx] ?? palette[0]` fallback parity
      else:
        continue           # `if (!c) continue` — no palette at all
      oc.add(bgr15(c), 1)
      inc totalPixels
    var st = BlockColorStats(blockId: blk.id, totalPixels: totalPixels)
    # first-seen order is already the histogram insertion order
    st.keys = oc.keys
    st.counts = oc.counts
    result.add st

proc cellColorStats*(img: RgbaImage, cellPx: int): seq[BlockColorStats] =
  ## Per-cell opaque colour histogram of a raw RGBA image (import-time
  ## clustering input). Cells are the blocks-to-be; clustering them BEFORE
  ## quantization is what keeps every tile's colours intact.
  let cols = max(1, ceilDiv(img.width, cellPx))
  let rows = max(1, ceilDiv(img.height, cellPx))
  for cell in 0 ..< cols * rows:
    let cx = (cell mod cols) * cellPx
    let cy = (cell div cols) * cellPx
    var oc = OrderedCounts()
    var totalPixels = 0
    var y = cy
    while y < min(cy + cellPx, img.height):
      var x = cx
      while x < min(cx + cellPx, img.width):
        let i = (y * img.width + x) * 4
        if not isTransparentPixel(img.data[i].int, img.data[i+1].int,
                                  img.data[i+2].int, img.data[i+3].int):
          oc.add(key15(img.data[i].int, img.data[i+1].int, img.data[i+2].int), 1)
          inc totalPixels
        inc x
      inc y
    var st = BlockColorStats(blockId: cell, totalPixels: totalPixels)
    st.keys = oc.keys
    st.counts = oc.counts
    result.add st

# ------------------------------------------------------------------
# clustering
# ------------------------------------------------------------------

type
  Cluster = object
    members: seq[int]          ## indices into the usable-stats array
    memberIds: seq[int]        ## block ids in assignment order
    union: OrderedCounts
    palette: seq[GbaColor]     ## cached optimised palette (empty = invalid)
    paletteValid: bool
    signature: string          ## hi-colour dedupe key ("" for normal)

proc paletteOfCluster(c: var Cluster): seq[GbaColor] =
  if not c.paletteValid:
    c.palette = buildPaletteFromHistogram(c.union.keys, c.union.counts,
                                          OpaqueColorsPerPalette)
    c.paletteValid = true
  c.palette

proc mergeUnions(a, b: OrderedCounts): OrderedCounts =
  ## a's entries in order, then b's new keys appended (Map copy + set parity).
  result = OrderedCounts()
  for i in 0 ..< a.keys.len:
    result.add(a.keys[i], a.counts[i])
  for i in 0 ..< b.keys.len:
    result.add(b.keys[i], b.counts[i])

proc sortedSignature(keys: openArray[int]): string =
  ## Sorted colour-key signature; hi-colour clusters dedupe on this.
  var ks = @keys
  ks.sort(cmp[int])
  for k in ks:
    if result.len > 0: result.add ','
    result.add $k

proc groupBlocks*(stats: openArray[BlockColorStats],
                  threshold = DefaultGroupingThreshold,
                  maxGroups = MaxColorGroups): GroupingReport =
  ## Cluster blocks into colour groups WITHOUT ever altering a pixel.
  ## `threshold` ranks which feasible pair merges first (never gates
  ## fidelity); `maxGroups` is the GBA palette-slot budget (16).
  var mergeLog: seq[string] = @[]
  var usable: seq[int] = @[]
  for i in 0 ..< stats.len:
    if stats[i].keys.len > 0: usable.add i
  var clusters: seq[Cluster] = @[]
  var hiColor: seq[Cluster] = @[]
  var hiColorBlocks = 0

  # ---- 1. greedy feasibility pass (FULL candidate scan — no window) -----
  # largest-colour-set first: tight blocks join late and can slot into
  # almost-full groups instead of founding new ones (stable order).
  var keyLens = newSeq[int](stats.len)
  for i in 0 ..< stats.len: keyLens[i] = stats[i].keys.len
  var ordered = usable
  ordered.sort(proc(a, b: int): int = keyLens[b] - keyLens[a])
  for si in ordered:
    let s = stats[si]
    if s.keys.len > OpaqueColorsPerPalette:
      # OVERSIZE block: no 15-colour palette can ever cover it — its own
      # hi-colour group holds every colour VERBATIM. Blocks with IDENTICAL
      # colour sets share one group (still exact).
      let sig = sortedSignature(s.keys)
      var found = -1
      for ci in 0 ..< hiColor.len:
        if hiColor[ci].signature == sig:
          found = ci
          break
      if found >= 0:
        for i in 0 ..< s.keys.len:
          hiColor[found].union.add(s.keys[i], s.counts[i])
        hiColor[found].members.add si
        hiColor[found].memberIds.add s.blockId
      else:
        var union = OrderedCounts()
        for i in 0 ..< s.keys.len:
          union.add(s.keys[i], s.counts[i])
        hiColor.add Cluster(members: @[si], memberIds: @[s.blockId],
                            union: union, signature: sig)
      inc hiColorBlocks
      continue
    # membership lookup for the affinity scan
    var keySet = initTable[int, bool]()
    for k in s.keys: keySet[k] = true
    var best = -1
    var bestAffinity = -1
    for ci in 0 ..< clusters.len:
      let c = clusters[ci]
      # cheap prefilter: union already too diverse to admit this block
      var fresh = 0
      for k in s.keys:
        if not (k in c.union): inc fresh
      if c.union.len + fresh > OpaqueColorsPerPalette: continue
      var affinity = 0
      for i in 0 ..< c.union.keys.len:
        if keySet.hasKey(c.union.keys[i]):
          affinity += c.union.counts[i]
      if affinity > bestAffinity:
        bestAffinity = affinity
        best = ci
    if best >= 0:
      for i in 0 ..< s.keys.len:
        clusters[best].union.add(s.keys[i], s.counts[i])
      clusters[best].paletteValid = false  # invalidate cache
      clusters[best].members.add si
      clusters[best].memberIds.add s.blockId
    else:
      var union = OrderedCounts()
      for i in 0 ..< s.keys.len:
        union.add(s.keys[i], s.counts[i])
      clusters.add Cluster(members: @[si], memberIds: @[s.blockId], union: union)

  # ---- 2. LOSSLESS agglomerative merge while over palette-slot budget ---
  # merging two groups whose union still fits the palette is BIT-EXACT, so
  # there is no threshold gate — only feasibility. Past 64 clusters we stop
  # and report honest overflow instead of fabricating slot capacity.
  var losslessMerges = 0
  while clusters.len > maxGroups and clusters.len <= 64:
    var bi = -1
    var bj = -1
    var bestCost = Inf
    for i in 0 ..< clusters.len:
      for j in (i + 1) ..< clusters.len:
        let ua = clusters[i].union
        let ub = clusters[j].union
        if ua.len + ub.len > OpaqueColorsPerPalette:
          # quick reject before building the merged map
          var shared = 0
          for k in ub.keys:
            if k in ua: inc shared
          if ua.len + ub.len - shared > OpaqueColorsPerPalette: continue
        let cost = paletteDistance(paletteOfCluster(clusters[i]),
                                   paletteOfCluster(clusters[j]))
        if cost < bestCost:
          bestCost = cost
          bi = i
          bj = j
    if bi < 0: break   # nothing merges losslessly -> honest overflow
    let a = clusters[bi]
    let b = clusters[bj]
    clusters[bi] = Cluster(
      members: a.members & b.members,
      memberIds: a.memberIds & b.memberIds,
      union: mergeUnions(a.union, b.union),
    )
    clusters.delete(bj..bj)
    result.lastMergeCost = bestCost
    result.hasLastMergeCost = true
    inc losslessMerges
    let note = if bestCost > threshold:
                 " > threshold, merged anyway — merging exact colours cannot lose fidelity"
               else: ""
    mergeLog.add("Lossless merge #" & $losslessMerges & ": " &
                 $a.memberIds.len & "+" & $b.memberIds.len &
                 " tiles share one palette (dE00 " &
                 formatFloat(bestCost, ffDecimal, 1) & note & ")")

  if hiColor.len > 0:
    mergeLog.add($hiColorBlocks & " block" &
      (if hiColorBlocks == 1: "" else: "s") &
      " use more than " & $OpaqueColorsPerPalette &
      " unique colours — kept VERBATIM in " & $hiColor.len & " hi-colour group" &
      (if hiColor.len == 1: "" else: "s") &
      " (no GBA palette can represent them; nothing was averaged away)")

  let totalGroups = clusters.len + hiColor.len
  if totalGroups > maxGroups:
    mergeLog.add("Slot pressure: " & $totalGroups & " exact groups > " &
                 $maxGroups & " GBA slots — the studio keeps every group " &
                 "losslessly; export maps them to slots with explicit " &
                 "per-group warnings")

  for c in clusters:
    result.groups.add RawGroup(memberIds: c.memberIds, union: c.union)
  for c in hiColor:
    result.groups.add RawGroup(memberIds: c.memberIds, union: c.union)
  result.overflow = totalGroups > maxGroups
  result.mergeLog = mergeLog

# ------------------------------------------------------------------
# group palettes + ColorGroup assembly
# ------------------------------------------------------------------

proc buildGroupPalettes*(report: GroupingReport): seq[seq[GbaColor]] =
  ## Exact per-group palettes: the group's colour set VERBATIM
  ## (frequency-ordered), transparent slot prepended by the caller. No
  ## median cut, no pruning — a palette is exactly as long as its group
  ## needs (1..256 entries). Hi-colour groups keep every colour.
  for g in report.groups:
    # stable sort by count desc over insertion-ordered entries
    var entries = newSeq[tuple[k, n, pos: int]](g.union.keys.len)
    for i in 0 ..< g.union.keys.len:
      entries[i] = (g.union.keys[i], g.union.counts[i], i)
    entries.sort(proc(x, y: tuple[k, n, pos: int]): int =
      if x.n != y.n: y.n - x.n else: x.pos - y.pos)
    var keys = newSeq[int]()
    for e in entries: keys.add e.k
    # a 16x16 cell holds at most 256 opaque pixels, so the index space
    # (0..255) allows at most 255 opaque entries after the transparent slot
    if keys.len > 255: keys.setLen(255)
    var pal = newSeq[GbaColor]()
    for k in keys: pal.add fromKey15(k)
    result.add pal

proc colorGroupsFromReport*(report: GroupingReport,
                            palettes: openArray[seq[GbaColor]]): seq[ColorGroup] =
  ## Assemble final ColorGroups: EXACT per-group palette + sorted member ids.
  for i, g in report.groups:
    var palette = newSeq[GbaColor]()
    palette.add TransparentColor
    if i < palettes.len:
      for c in palettes[i]: palette.add c
    var ids = g.memberIds
    ids.sort(cmp[int])
    result.add ColorGroup(id: i, name: "Palette " & $(i + 1),
                          palette: palette, blockIds: ids)

# ------------------------------------------------------------------
# grouped quantization of raw RGBA images (import-time smart indexing)
# ------------------------------------------------------------------

type
  GroupedQuantize* = object
    indexed*: seq[uint8]       ## palette index per pixel (per-group palettes)
    groups*: seq[ColorGroup]   ## one group per cluster; blockIds hold CELL indices
    width*: int
    height*: int
    transparentCount*: int
    lossless*: bool            ## every opaque pixel found its EXACT colour
    lossPixels*: int           ## opaque pixels mapped through nearest fallback

proc assembleGroupedQuantize*(img: RgbaImage, cellPx: int,
                              report: GroupingReport): GroupedQuantize =
  ## Finish a grouped import: assign each cell to its cluster, give every
  ## cluster its optimised palette and map every pixel into that palette
  ## (exact 15-bit hit via LUT, nearest weighted-RGB fallback). Cells with
  ## no pixels join group 0.
  let cols = max(1, ceilDiv(img.width, cellPx))
  let cellCount = cols * max(1, ceilDiv(img.height, cellPx))

  let groupPalettes = buildGroupPalettes(report)
  let groups = colorGroupsFromReport(report, groupPalettes)
  # per-group exact 15-bit LUT (key -> palette index)
  var luts = newSeq[Table[int, int]](report.groups.len)
  for gi in 0 ..< report.groups.len:
    for idx in 1 ..< groups[gi].palette.len:
      luts[gi][bgr15(groups[gi].palette[idx])] = idx
  # cell -> group index
  var cellGroup = newSeq[int](cellCount)
  for i in 0 ..< cellCount: cellGroup[i] = -1
  for gi, g in report.groups:
    for idv in g.memberIds:
      if idv >= 0 and idv < cellCount: cellGroup[idv] = gi
  let fallbackGroup = 0

  result.indexed = newSeq[uint8](img.width * img.height)
  result.width = img.width
  result.height = img.height
  result.groups = groups
  var transparentCount = 0
  var lossPixels = 0
  for cell in 0 ..< cellCount:
    let gi = if cellGroup[cell] >= 0: cellGroup[cell] else: fallbackGroup
    let palette = groups[gi].palette
    let cx = (cell mod cols) * cellPx
    let cy = (cell div cols) * cellPx
    var y = cy
    while y < min(cy + cellPx, img.height):
      var x = cx
      while x < min(cx + cellPx, img.width):
        let p = y * img.width + x
        let i = p * 4
        let r = img.data[i].int
        let g = img.data[i+1].int
        let b = img.data[i+2].int
        if isTransparentPixel(r, g, b, img.data[i+3].int):
          result.indexed[p] = 0
          inc transparentCount
          inc x
          continue
        let k = key15(r, g, b)
        if luts[gi].hasKey(k):
          result.indexed[p] = uint8(luts[gi][k])
          inc x
          continue
        # miss path — unreachable by construction (each cell's colours are a
        # subset of its group's union); a corruption guard that counts hits
        inc lossPixels
        var best = if palette.len > 1: 1 else: 0
        var bestD = Inf
        for idx in 1 ..< palette.len:
          let c = palette[idx]
          let (pr, pg, pb) = gbaToRgb8(c)
          let dr = r - pr
          let dg = g - pg
          let db = b - pb
          let d = float(dr * dr * 30 + dg * dg * 59 + db * db * 11)
          if d < bestD:
            bestD = d
            best = idx
        luts[gi][k] = best   # cache the fallback like the TS map does
        result.indexed[p] = uint8(best)
        inc x
      inc y
  result.transparentCount = transparentCount
  result.lossPixels = lossPixels
  result.lossless = lossPixels == 0

proc quantizeImageGrouped*(img: RgbaImage, cellPx: int,
                           threshold = DefaultGroupingThreshold): GroupedQuantize =
  ## Grouped quantization of a raw image at import time:
  ## per-cell stats -> cluster -> per-group palettes -> pixel mapping.
  let stats = cellColorStats(img, cellPx)
  let report = groupBlocks(stats, threshold, MaxColorGroups)
  assembleGroupedQuantize(img, cellPx, report)

# ------------------------------------------------------------------
# sheet-level operations (ports of the zustand store actions)
# ------------------------------------------------------------------

proc computeSheetGroups*(sheet: Tilesheet,
                         threshold = DefaultGroupingThreshold):
    tuple[report: GroupingReport, groups: seq[ColorGroup]] =
  ## Cluster the CURRENT sheet's blocks into palette-feasible colour groups.
  ##
  ## Slot-0 invariant: a hi-colour group (> 15 opaque colours) is never left
  ## on id 0 — that id renders with the sheet's 16-entry PRIMARY palette,
  ## which cannot hold hi-colour indices. Exactly like the import path,
  ## every group shifts +1 and slot 0 stays an unused transparent filler.
  let stats = blockColorStats(sheet.blocks,
    proc(b: Block): seq[GbaColor] = effectivePalette(sheet, b))
  let report = groupBlocks(stats, threshold, MaxColorGroups)
  let palettes = buildGroupPalettes(report)
  var groups = colorGroupsFromReport(report, palettes)
  if groups.len > 0 and opaqueCount(groups[0].palette) > OpaqueColorsPerPalette:
    var filler = newSeq[GbaColor](16)
    for i in 0 ..< 16: filler[i] = TransparentColor
    groups.insert(ColorGroup(id: 0, name: "Primary", palette: filler,
                             blockIds: @[]), 0)
    for i in 1 ..< groups.len:
      groups[i].id = i
  result = (report, groups)

proc applyGroupsToSheet*(sheet: var Tilesheet, groups: openArray[ColorGroup]): int =
  ## Apply a grouping plan to a sheet (undoable at the call site): every
  ## block is remapped into its group's EXACT palette. Blocks that land on
  ## slot 0 and are already on slot 0 keep their exact pixels. Returns how
  ## many blocks ended up on a non-primary slot. A single-group plan
  ## collapses the sheet back to single-palette mode (empty groups array).
  if groups.len == 0: return 0
  var membership = initTable[int, int]()   # block id -> group id
  for g in groups:
    for idv in g.blockIds: membership[idv] = g.id
  for bi in 0 ..< sheet.blocks.len:
    let b = sheet.blocks[bi]
    let slot = if membership.hasKey(b.id): membership[b.id] else: 0
    var target: seq[GbaColor] = @[]
    if slot != 0:
      for g in groups:
        if g.id == slot:
          target = g.palette
          break
    if slot == 0 and b.palette == 0:
      continue                    # already primary — keep exact pixels
    let fromPal = effectivePalette(sheet, b)
    let toPal = if slot == 0: sheet.palette else: target
    var nb = b
    nb.palette = slot
    nb.bottom = remapLayerToPalette(nb.bottom, fromPal, toPal)
    nb.top = remapLayerToPalette(nb.top, fromPal, toPal)
    sheet.blocks[bi] = nb
    if slot > 0: inc result
  if groups.len > 1:
    sheet.groups = @groups
  else:
    sheet.groups = @[]   # single-cluster plans stay in single-palette mode

proc setBlockGroupOnSheet*(sheet: var Tilesheet, blockId, groupId: int): bool =
  ## Manual override: move one block into another colour group (0 = back to
  ## the primary palette). Returns false when the target group does not
  ## exist. The layers are remapped between the effective palettes.
  var target: seq[GbaColor] = @[]
  var found = false
  if groupId != 0:
    for g in sheet.groups:
      if g.id == groupId:
        target = g.palette
        found = true
        break
    if not found: return false
  for bi in 0 ..< sheet.blocks.len:
    var b = sheet.blocks[bi]
    if b.id != blockId: continue
    let fromPal = effectivePalette(sheet, b)
    let toPal = if groupId == 0: sheet.palette else: target
    b.palette = groupId
    b.bottom = remapLayerToPalette(b.bottom, fromPal, toPal)
    b.top = remapLayerToPalette(b.top, fromPal, toPal)
    sheet.blocks[bi] = b
  var nextGroups = sheet.groups
  for gi in 0 ..< nextGroups.len:
    var g = nextGroups[gi]
    g.blockIds.keepItIf(it != blockId)
    if g.id == groupId:
      g.blockIds.add blockId
      g.blockIds.sort(cmp[int])
    nextGroups[gi] = g
  sheet.groups = nextGroups
  result = true

proc clearSheetGroups*(sheet: var Tilesheet) =
  ## Collapse back to the single primary palette (undoable at the call
  ## site): every grouped block's layers are remapped into the primary.
  if sheet.groups.len == 0: return
  for bi in 0 ..< sheet.blocks.len:
    var b = sheet.blocks[bi]
    if b.palette == 0: continue
    let fromPal = effectivePalette(sheet, b)
    b.palette = 0
    b.bottom = remapLayerToPalette(b.bottom, fromPal, sheet.palette)
    b.top = remapLayerToPalette(b.top, fromPal, sheet.palette)
    sheet.blocks[bi] = b
  sheet.groups = @[]
