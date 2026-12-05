## Headless engine test suite — also runnable from the built binary via
## `gba-tileset-studio --selftest`. Covers the ported engine end-to-end:
## color math, quantizer, demo sheet, project round-trip, subtile dedup,
## metatiles.bin/attributes bytes, ZIP export layout, PNG import round-trip
## and Porymap segmentation.
import std/[os, json, strutils, tables, sequtils]
import types, color, behaviors, quantize, image, demo, sheet, project,
    exporter, importer, ciede
import zippy/ziparchives

var
  checks = 0
  failures = newSeq[string]()

template check(cond: bool, name: string) =
  inc checks
  if not cond:
    failures.add name
    echo "FAIL: ", name

proc testColor =
  let c = GbaColor(r: 31, g: 0, b: 31)
  check bgr15(c) == 0x7C1F, "bgr15(magenta) == 0x7C1F"
  check isMagenta(c), "magenta detection"
  check rgb8ToGba(255, 0, 255) == c, "rgb8ToGba(255,0,255)"
  let (r, g, b) = gbaToRgb8(GbaColor(r: 31, g: 31, b: 31))
  check r == 255 and g == 255 and b == 255, "gbaToRgb8(31,31,31) == white"
  # JS Math.round parity on .5 cases (round half up for positives)
  check rgb8ToGba(4, 4, 4) == GbaColor(r: 0, g: 0, b: 0), "rgb8(4) rounds to 0"
  check rgb8ToGba(5, 5, 5) == GbaColor(r: 1, g: 1, b: 1), "rgb8(5) rounds to 1 (0.61)"
  check rgb8ToGba(123, 45, 210) == GbaColor(r: 15, g: 5, b: 26), "rgb8 rounding parity"
  check key15(255, 0, 255) == bgr15(rgb8ToGba(255, 0, 255)), "key15 bit-exact"
  check formatBgr15(GbaColor(r: 1, g: 2, b: 3)) == "0x0C41", "formatBgr15"
  check isTransparentPixel(255, 0, 255, 255), "magenta pixel transparent"
  check isTransparentPixel(10, 10, 10, 100), "alpha < 128 transparent"
  check not isTransparentPixel(10, 10, 10, 255), "opaque pixel not transparent"

proc testBehaviors =
  check resolveBehavior("MB_NORMAL") == 0, "MB_NORMAL == 0"
  check resolveBehavior("MB_TALL_GRASS") == 2, "MB_TALL_GRASS == 2"
  check resolveBehavior("MB_POND_WATER") == 16, "MB_POND_WATER == 16"
  check resolveBehavior("0x2F") == 0x2F, "hex behavior"
  check resolveBehavior("42") == 42, "decimal behavior"
  check resolveBehavior("MB_NOPE_UNKNOWN") == 0, "unknown -> 0"
  check METATILE_BEHAVIORS.len == 240, "240 behaviors"
  check behaviorByValue(0) == "MB_NORMAL", "behaviorByValue(0)"
  check TERRAIN_NAMES.len == 8, "8 terrains"
  check LAYER_TYPE_NAMES.len == 3, "3 layer types"

proc testQuantize =
  # 16 distinct opaque colors + transparency → exact palette, ≤15 colors used
  var img = RgbaImage(width: 16, height: 16, data: newString(16 * 16 * 4))
  for y in 0 ..< 16:
    for x in 0 ..< 16:
      let o = (y * 16 + x) * 4
      if x == 0:
        img.data[o] = char(255); img.data[o + 1] = char(0); img.data[o + 2] = char(255); img.data[o + 3] = char(255)
      else:
        # 15 distinct opaque colors, one per column 1..15
        let c = rgb8ToGba(x * 16, 31, 128)
        let (r, g, b) = gbaToRgb8(c)
        img.data[o] = char(r); img.data[o + 1] = char(g); img.data[o + 2] = char(b); img.data[o + 3] = char(255)
  let q = quantizeToGba(img)
  check q.transparentCount == 16, "transparent count"
  check q.palette.len == 16, "palette has 16 slots"
  check opaqueCount(q.palette) == 15, "exact path keeps all 15 colors"
  check q.indexed[0] == 0, "transparent pixels -> index 0"
  # every opaque pixel must map to a palette entry with the SAME 15-bit color
  var exact = true
  for y in 0 ..< 16:
    for x in 1 ..< 16:
      let px = q.indexed[y * 16 + x]
      let src = rgb8ToGba(x * 16, 31, 128)
      if px == 0 or q.palette[int(px)] != src: exact = false
  check exact, "exact-match mode is lossless"

  # > 15 colors → median cut to 15, still 16 slots, index 0 transparent
  var big = RgbaImage(width: 64, height: 64, data: newString(64 * 64 * 4))
  var rng = uint32(12345)
  for i in 0 ..< 64 * 64:
    rng = rng * 1103515245'u32 + 12345'u32
    let o = i * 4
    big.data[o] = char((rng shr 16) and 0xFF)
    big.data[o + 1] = char((rng shr 8) and 0xFF)
    big.data[o + 2] = char(rng and 0xFF)
    big.data[o + 3] = char(255)
  let q2 = quantizeToGba(big)
  check opaqueCount(q2.palette) <= 15, "median cut caps at 15"
  var allValid = true
  for px in q2.indexed:
    if int(px) >= 16: allValid = false
  check allValid, "median-cut indices stay in 0..15"

proc testDemo =
  let sheet = buildDemoSheet()
  check sheet.blocks.len == 32, "demo has 32 blocks"
  check sheet.columns == 8 and sheet.rows == 4, "demo is 8x4"
  check sheet.palette.len == 16, "demo palette has 16 entries"
  let grass = sheet.blocks[0]
  check grass.label == "GRASS", "block 0 label"
  var allOpaque = true
  for p in grass.bottom:
    if p == 0: allOpaque = false
  check allOpaque, "GRASS bottom fully opaque"
  let tree = sheet.blocks[24]
  check tree.label == "TREE" and tree.layerType == 2 and tree.priority, "TREE attributes"
  var topHasPixels = false
  for p in tree.top:
    if p != 0: topHasPixels = true
  check topHasPixels, "TREE top layer has pixels"
  check resolveBehavior(tree.behavior) == resolveBehavior("MB_IMPASSABLE_NORTH"), "TREE behavior"
  # determinism: rebuilt sheet is identical
  let sheet2 = buildDemoSheet()
  check sheet2.blocks[7].bottom == sheet.blocks[7].bottom, "demo deterministic"

proc testProjectRoundTrip =
  var sheet = buildDemoSheet()
  let ui = SerializedProjectUi(zoom: 4, showGrid: true, activeColor: 3,
                               activeLayer: 1, tool: 2)
  let text = serializeProject("demo project", sheet, ui, "source.png")
  let parsed = parseProject(text)
  check parsed.name == "demo project", "project name round-trip"
  check parsed.sheet.blocks.len == sheet.blocks.len, "block count round-trip"
  check parsed.sheet.palette == sheet.palette, "palette round-trip"
  var pixelsEqual = true
  for i in 0 ..< sheet.blocks.len:
    if parsed.sheet.blocks[i].bottom != sheet.blocks[i].bottom: pixelsEqual = false
    if parsed.sheet.blocks[i].top != sheet.blocks[i].top: pixelsEqual = false
    if parsed.sheet.blocks[i].label != sheet.blocks[i].label: pixelsEqual = false
    if parsed.sheet.blocks[i].behavior != sheet.blocks[i].behavior: pixelsEqual = false
    if parsed.sheet.blocks[i].layerType != sheet.blocks[i].layerType: pixelsEqual = false
    if parsed.sheet.blocks[i].terrain != sheet.blocks[i].terrain: pixelsEqual = false
    if parsed.sheet.blocks[i].priority != sheet.blocks[i].priority: pixelsEqual = false
  check pixelsEqual, "blocks round-trip bit-exact"
  check parsed.ui.zoom == 4 and parsed.ui.activeLayer == 1 and parsed.ui.tool == 2, "ui round-trip"
  check parsed.sourceFile == "source.png", "sourceFile round-trip"
  # versioned JSON structure
  let j = parseJson(text)
  check j["format"].getStr() == "gba-tileset-studio/project", "format key"
  check j["version"].getInt() == 3, "version 3"
  check j["sheet"]["blocks"][0].hasKey("bottomB64"), "base64 layers"
  # plain-array layers also parse (forward compat)
  var j2 = parseJson(text)
  var arr = newJArray()
  for p in sheet.blocks[0].bottom: arr.add %int(p)
  j2["sheet"]["blocks"][0]["bottom"] = arr
  j2["sheet"]["blocks"][0].delete("bottomB64")
  let parsed2 = parseProject($j2)
  check parsed2.sheet.blocks[0].bottom == sheet.blocks[0].bottom, "array layer parses"
  # corrupt file must raise
  try:
    discard parseProject("{\"format\": \"nope\"}")
    check false, "bad format rejected"
  except ProjectFileError:
    check true, "bad format rejected"
  try:
    discard parseProject("not json at all")
    check false, "bad json rejected"
  except ProjectFileError:
    check true, "bad json rejected"

proc testSubtileDedupAndBins =
  # two identical blocks + one blank-top block → dedup keeps patterns once
  var sheet = buildDemoSheet()
  # make block 1 identical to block 0
  sheet.blocks[1].bottom = sheet.blocks[0].bottom
  let table = buildSubtileTableFromBlocks(sheet.blocks)
  check table.refs.len == sheet.blocks.len * 8, "refs count = blocks*8"
  # all-blank quadrants dedup to a single tile: far fewer than 32*8 tiles
  check table.patches.len < sheet.blocks.len * 8, "dedup reduces tile count"
  # block 1's words must equal block 0's words (identical pixels + slot)
  var sameRefs = true
  for w in 0 ..< 8:
    if table.refs[0 * 8 + w] != table.refs[1 * 8 + w]: sameRefs = false
  check sameRefs, "identical blocks share tile refs"

  # hand-crafted 2-block sheet for exact byte checks
  var mini = Tilesheet(name: "mini", columns: 2, rows: 1, palette: newSeqWith(16, TransparentColor))
  mini.palette[1] = GbaColor(r: 10, g: 20, b: 30)
  for i in 0 ..< 2:
    var b = newBlankBlock(i)
    if i == 0:
      for y in 0 ..< BlockPx:
        for x in 0 ..< BlockPx:
          b.bottom[y * BlockPx + x] = if x < SubtilePx and y < SubtilePx: 1'u8 else: 0'u8
    mini.blocks.add b
  let t2 = buildSubtileTableFromBlocks(mini.blocks)
  # block 0 bottom: TL unique, TR/BL/BR = blank; top: 4 blanks
  # block 1: all blanks — refs point at the same blank tile
  check t2.patches.len == 2, "mini sheet has 2 unique subtiles"
  let bin = buildMetatilesBin(mini.blocks, t2)
  check bin.len == 2 * 16, "metatiles.bin = 16 bytes/metatile"
  # block 0 word 0 = tile 0 | palette 0; word 1 = blank tile 1
  check bin[0] == 0 and bin[1] == 0, "word0 = tile0 le"
  check bin[2] == 1 and bin[3] == 0, "word1 = tile1 le"
  # block 1 all words point at the blank tile (tile 1)
  check bin[16] == 1 and bin[17] == 0, "block1 word0 = tile1"

  # attributes: MB_TALL_GRASS(2) | layerType 2<<9 | encounter 1<<11 | terrain 3<<12
  var b = newBlankBlock(0)
  b.behavior = "MB_TALL_GRASS"
  b.layerType = 2
  b.encounter = true
  b.terrain = 3
  let attrs = buildAttributesBin([b])
  let v = int(attrs[0]) or (int(attrs[1]) shl 8)
  check v == (2 or (2 shl 9) or (1 shl 11) or (3 shl 12)), "attribute packing"

proc testExportZip =
  let sheet = buildDemoSheet()
  let res = buildPorymapZip("Demo Outdoor", sheet)
  check res.fileName == "demo_outdoor_porymap.zip", "zip name sanitized"
  check res.segments == 1, "demo fits one segment"
  check res.lossless, "single-palette export is lossless"
  check res.warnings.len == 0, "no warnings in single-palette mode"
  # parse the ZIP back and verify the layout
  var f: File
  let tmp = getTempDir() / "gts_test.zip"
  if f.open(tmp, fmWrite):
    f.write(res.zipBytes)
    f.close()
  let reader = openZipArchive(tmp)
  var names = newSeq[string]()
  for name in reader.walkFiles: names.add name
  reader.close()
  check "tiles.png" in names, "zip has tiles.png"
  check "palettes.json" in names, "zip has palettes.json"
  check "metatiles.bin" in names, "zip has metatiles.bin"
  check "metatile_attributes.bin" in names, "zip has metatile_attributes.bin"
  check "metatile_labels.json" in names, "zip has metatile_labels.json"
  check "studio_meta.json" in names, "zip has studio_meta.json"
  check "README.md" in names, "zip has README.md"
  check "palettes/00.pal" in names, "zip has palettes/00.pal"
  check "palettes/15.pal" in names, "zip has palettes/15.pal"

  let reader2 = openZipArchive(tmp)
  let metatiles = reader2.extractFile("metatiles.bin")
  check metatiles.len == 32 * 16, "metatiles.bin sized 32*16"
  let pal00 = reader2.extractFile("palettes/00.pal")
  check pal00.startsWith("JASC-PAL\n0100\n16\n"), "JASC-PAL header"
  let labels = reader2.extractFile("metatile_labels.json")
  check labels.contains("\"DEMO_OUTDOOR_00_GRASS\""), "labels prefixed with segment name"
  check labels.contains("\"id\": 0"), "label id 0"
  let meta = reader2.extractFile("studio_meta.json")
  let mj = parseJson(meta)
  check mj["version"].getInt() == 2, "studio_meta version 2"
  check mj["sheet"]["blocks"].len == 32, "studio_meta has all blocks"
  let tilesPng = reader2.extractFile("tiles.png")
  let img = decodePngBytes(tilesPng)
  check img.width == SubtileColumns * SubtilePx, "tiles.png is 128px wide"
  # tiles.png must decode losslessly through the palette (magenta transparent slot)
  check img.pixel(0, 0)[3] == 255, "tiles.png opaque"
  reader2.close()
  removeFile(tmp)

proc testImportRoundTrip =
  # encode a synthetic 32x32 RGBA PNG (2x2 blocks), import it, verify slicing
  var img = RgbaImage(width: 32, height: 32, data: newString(32 * 32 * 4))
  for y in 0 ..< 32:
    for x in 0 ..< 32:
      let o = (y * 32 + x) * 4
      let quadrant = (x >= 16).int + 2 * (y >= 16).int # 0..3
      let cols = [(30, 20, 10), (10, 30, 20), (20, 10, 30), (25, 25, 5)]
      img.data[o] = char(cols[quadrant][0])
      img.data[o + 1] = char(cols[quadrant][1])
      img.data[o + 2] = char(cols[quadrant][2])
      img.data[o + 3] = char(255)
  let pngBytes = encodePngRgba(img)
  let decoded = decodePngBytes(pngBytes)
  check decoded.width == 32 and decoded.height == 32, "png encode/decode geometry"
  check decoded.data == img.data, "png encode/decode is lossless"

  let outcome = importPngSheet(decoded, "test_sheet", removeEmpty = false)
  check outcome.metatiles == 4, "32x32 imports as 4 blocks"
  check outcome.sheet.columns == 2, "narrow sheet keeps 2 columns"
  check outcome.sheet.blocks.len == 4, "4 blocks"
  check outcome.paletteSize == 4, "4 unique colors"
  # each block must be uniformly its quadrant color
  var uniform = true
  for bi in 0 ..< 4:
    let b = outcome.sheet.blocks[bi]
    let idx = int(b.bottom[0])
    if idx == 0: uniform = false
    for p in b.bottom:
      if int(p) != idx: uniform = false
  check uniform, "import slices quadrants uniformly"
  # a fully transparent top-right block gets removed with removeEmpty
  var img2 = RgbaImage(width: 32, height: 16, data: newString(32 * 16 * 4))
  for y in 0 ..< 16:
    for x in 0 ..< 32:
      let o = (y * 32 + x) * 4
      if x >= 16:
        img2.data[o + 3] = char(0) # right block transparent
      else:
        img2.data[o] = char(30); img2.data[o + 1] = char(20); img2.data[o + 2] = char(10)
        img2.data[o + 3] = char(255)
  let outcome2 = importPngSheet(img2, "test2", removeEmpty = true)
  check outcome2.metatiles == 1, "empty metatile removed"
  check outcome2.removedEmptyIds == @[1], "removed id logged"

proc testSegmentation =
  var sheet = Tilesheet(name: "big", columns: 8, rows: 65,
                        palette: newSeqWith(16, TransparentColor))
  # 520 blocks of unique noise → must split (512 metatile cap)
  var rng = uint32(7)
  for i in 0 ..< 520:
    var b = newBlankBlock(i)
    rng = rng * 1103515245'u32 + 12345'u32
    for q in 0 ..< LayerPixels:
      b.bottom[q] = uint8((rng shr 13) and 0x0F) # 16 distinct patterns, mostly unique
      rng = rng * 1103515245'u32 + 12345'u32
    sheet.blocks.add b
  let segments = computeSegments(sheet)
  check segments.len >= 2, "520 unique metatiles split into >= 2 segments"
  check segments[0].blocks.len <= 512, "segment 0 respects 512 cap"
  var total = 0
  for seg in segments: total += seg.blocks.len
  check total == 520, "all blocks covered by segments"

proc testCiede =
  check gbaDeltaE(GbaColor(r: 31, g: 0, b: 31), GbaColor(r: 31, g: 0, b: 31)) == 0.0,
    "deltaE(x, x) == 0"
  let d1 = gbaDeltaE(GbaColor(r: 0, g: 0, b: 0), GbaColor(r: 31, g: 31, b: 31))
  let d2 = gbaDeltaE(GbaColor(r: 0, g: 0, b: 0), GbaColor(r: 2, g: 2, b: 2))
  check d1 > d2, "black/white further than black/dark grey"
  check gbaDeltaE(GbaColor(r: 10, g: 20, b: 30), GbaColor(r: 10, g: 20, b: 30)) >= 0.0,
    "deltaE non-negative"

proc testSlotMapping =
  # groups with ≤15 colors fit their own slots 1:1 — lossless
  var sheet = buildDemoSheet()
  var g1 = ColorGroup(id: 1, name: "water", blockIds: @[16, 17, 18, 19, 20, 21, 22, 23])
  var g2 = ColorGroup(id: 2, name: "trees", blockIds: @[24, 25, 26, 27, 30, 31])
  # each group's palette must contain its members' colors verbatim
  proc paletteOfBlocks(sheet: Tilesheet, ids: openArray[int]): seq[GbaColor] =
    var outp = @[TransparentColor]
    for b in sheet.blocks:
      if ids.contains(b.id):
        for p in b.bottom:
          let c = sheet.palette[int(p)]
          if p != 0 and not outp.anyIt(it == c): outp.add c
        for p in b.top:
          let c = sheet.palette[int(p)]
          if p != 0 and not outp.anyIt(it == c): outp.add c
    while outp.len < 16: outp.add TransparentColor
    outp
  g1.palette = paletteOfBlocks(sheet, g1.blockIds)
  g2.palette = paletteOfBlocks(sheet, g2.blockIds)
  sheet.groups = @[g1, g2]
  for b in sheet.blocks.mitems:
    if g1.blockIds.contains(b.id): b.palette = 1
    elif g2.blockIds.contains(b.id): b.palette = 2
  let plan = planSlotMapping(sheet)
  check plan.lossless, "two small groups map losslessly"
  check plan.warnings.len == 0, "no warnings for 2 groups"
  check plan.blocks[16].palette == 1, "water block keeps slot 1"
  # hi-colour group (>15) degrades with a warning, studio copy untouched
  var hi = ColorGroup(id: 3, name: "hicol", blockIds: @[0])
  var hiPal = newSeq[GbaColor](256)
  for i in 0 ..< 256: hiPal[i] = GbaColor(r: i and 31, g: (i shr 2) and 31, b: (i shr 5) and 31)
  hi.palette = hiPal
  sheet.groups.add hi
  sheet.blocks[0].palette = 3
  let plan2 = planSlotMapping(sheet)
  check not plan2.lossless, "hi-colour group forces lossy export view"
  check plan2.warnings.len >= 1, "hi-colour group warned"
  check plan2.blocks[0].palette <= 15, "hi-colour block lands on a real slot"
  check sheet.blocks[0].palette == 3, "studio state never mutated"

proc runSelfTests*(): int =
  ## Returns the number of failures (0 = all green).
  echo "GBA Tileset Studio (Nim) engine self-test"
  testColor()
  testBehaviors()
  testQuantize()
  testDemo()
  testProjectRoundTrip()
  testSubtileDedupAndBins()
  testExportZip()
  testImportRoundTrip()
  testSegmentation()
  testCiede()
  testSlotMapping()
  echo "  ", checks, " checks, ", failures.len, " failures"
  if failures.len > 0:
    echo "  FAILED:"
    for f in failures: echo "    - ", f
  else:
    echo "  ALL GREEN"
  failures.len
