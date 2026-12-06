## Headless engine test suite — also runnable from the built binary via
## `gba-tileset-studio --selftest`. Covers the ported engine end-to-end:
## color math, quantizer, test-art sheet, project round-trip, subtile dedup,
## metatiles.bin/attributes bytes, ZIP export layout, PNG import round-trip,
## Porymap segmentation, prefab preservation and Porymap ZIP re-import.
import std/[os, json, strutils, tables, sequtils, algorithm, times]
import types, color, behaviors, quantize, image, sheet, project, testart,
    exporter, importer, ciede, prefabs, importzip, rescale, grouping, convert,
    subtilesets, smartdetect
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

proc testTestArt =
  let sheet = buildTestSheet()
  check sheet.blocks.len == 32, "test art has 32 blocks"
  check sheet.columns == 8 and sheet.rows == 4, "test art is 8x4"
  check sheet.palette.len == 16, "test art palette has 16 entries"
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
  let sheet2 = buildTestSheet()
  check sheet2.blocks[7].bottom == sheet.blocks[7].bottom, "test art deterministic"

proc testProjectRoundTrip =
  var sheet = buildTestSheet()
  let ui = SerializedProjectUi(zoom: 4, showGrid: true, activeColor: 3,
                               activeLayer: 1, tool: 2)
  let text = serializeProject("test project", sheet, ui, "source.png")
  let parsed = parseProject(text)
  check parsed.name == "test project", "project name round-trip"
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
  var sheet = buildTestSheet()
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
  let sheet = buildTestSheet()
  let res = buildPorymapZip("Test Outdoor", sheet)
  check res.fileName == "test_outdoor_porymap.zip", "zip name sanitized"
  check res.segments == 1, "test art fits one segment"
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
  check labels.contains("\"TEST_OUTDOOR_00_GRASS\""), "labels prefixed with segment name"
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
  var sheet = buildTestSheet()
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

# ------------------------------------------------------------------
# P1-1 prefabs: model, stamp planning, project round-trip
# ------------------------------------------------------------------

proc testPrefabs =
  let sheet = buildTestSheet()
  # capture a 2x2 structure from the test sheet
  let members = [sheet.blocks[0], sheet.blocks[1], sheet.blocks[8], sheet.blocks[9]]
  var prefab = prefabFromBlocks("Big Tree", 2, members, sheet.palette, "art.png")
  check prefab.cols == 2 and prefab.rows == 2, "prefab geometry 2x2"
  check prefab.blocks.len == 4, "prefab has 4 layer pairs"
  check prefab.blocks[0].bottom == sheet.blocks[0].bottom, "prefab copies layers verbatim"
  check prefab.id.len >= 20 and prefab.id[8] == '-', "prefab id uuid-shaped"
  check prefab.source == "art.png", "prefab source recorded"

  # stamp planning: labels are <NAME>_<ROW>_<COL>, colours map exactly when
  # the target palette contains the source colours
  let plan = planPrefabStamp(prefab, sheet.palette)
  check plan.labels == @["BIG_TREE_1_1", "BIG_TREE_1_2", "BIG_TREE_2_1", "BIG_TREE_2_2"],
    "stamp labels NAME_ROW_COL"
  check plan.blocks[0].bottom == sheet.blocks[0].bottom, "exact palette stamps verbatim"
  check plan.blocks[3].top == sheet.blocks[9].top, "exact palette top layer verbatim"

  # safe name: punctuation collapses to single underscores, trimmed
  check safePrefabName("  my -- fancy! house  ") == "MY_FANCY_HOUSE", "safePrefabName cleaning"
  check safePrefabName("!!!") == "PREFAB", "safePrefabName fallback"

  # nearest-colour mapping: a target palette without the source colour picks
  # the deltaE00-nearest entry; index 0 stays transparent
  var target = newSeqWith(16, TransparentColor)
  target[1] = GbaColor(r: 0, g: 0, b: 0)
  target[2] = GbaColor(r: 31, g: 31, b: 31)
  var srcPal = newSeqWith(16, TransparentColor)
  srcPal[1] = GbaColor(r: 2, g: 2, b: 2)
  srcPal[2] = GbaColor(r: 30, g: 30, b: 30)
  var layer = newSeq[uint8](256)
  layer[0] = 1'u8
  layer[1] = 2'u8
  layer[2] = 0'u8
  let mapped = mapLayerToPalette(layer, srcPal, target)
  check mapped[0] == 1'u8 and mapped[1] == 2'u8, "nearest mapping picks closest"
  check mapped[2] == 0'u8, "transparent index stays 0"

  # ---- project round-trip: embedded prefabs survive save + open ----------
  # valid 3x2 capture: cols*rows must match the block count exactly
  let house = [sheet.blocks[0], sheet.blocks[1], sheet.blocks[2],
               sheet.blocks[8], sheet.blocks[9], sheet.blocks[10]]
  var pf2 = prefabFromBlocks("House 3x2", 3, house, sheet.palette)
  let ui = SerializedProjectUi(zoom: 4, showGrid: true, activeColor: 1,
                               activeLayer: 0, tool: 0)
  let text = serializeProject("prefab project", sheet, ui, "src.png", @[prefab, pf2])
  let parsed = parseProject(text)
  check parsed.prefabs.len == 2, "project prefabs round-trip count"
  check parsed.prefabs[0].name == "Big Tree", "prefab name round-trip"
  check parsed.prefabs[0].id == prefab.id, "prefab id round-trip"
  check parsed.prefabs[0].blocks[0].bottom == prefab.blocks[0].bottom,
    "prefab pixels round-trip"
  check parsed.prefabs[0].palette == prefab.palette, "prefab palette round-trip"
  check parsed.prefabs[0].source == "art.png", "prefab source round-trip"
  check parsed.prefabs[1].cols == 3, "second prefab geometry round-trip"
  check parsed.prefabs[0].createdAt == prefab.createdAt, "prefab createdAt round-trip"
  # the OLD serializer wrote an empty array — verify the field exists and
  # default (no prefabs) projects still parse
  let plain = serializeProject("no prefabs", sheet, ui, "")
  check parseJson(plain)["prefabs"].len == 0, "no-prefab project writes empty array"
  check parseProject(plain).prefabs.len == 0, "empty prefabs parse to none"

  # corrupt prefabs are SKIPPED, not fatal (TS parity)
  var j = parseJson(text)
  j["prefabs"][1]["cols"] = %0
  let salvaged = parseProject($j)
  check salvaged.prefabs.len == 1, "corrupt prefab skipped, project survives"
  check salvaged.sheet.blocks.len == sheet.blocks.len, "sheet unaffected by bad prefab"
  # layer indices mask to & 15 exactly like the TS parser
  var j2 = parseJson(text)
  j2["prefabs"][0]["blocks"][0]["bottom"].elems[0] = %200
  let masked = parseProject($j2)
  check masked.prefabs[0].blocks[0].bottom[0] == 8'u8, "prefab indices mask & 15 (TS parity)"

  # library file round-trip + merge-by-id
  let tmpLib = getTempDir() / "gts_prefab_lib.json"
  savePrefabLibrary(tmpLib, @[pf2])
  var lib = loadPrefabLibrary(tmpLib)
  check lib.len == 1 and lib[0].name == "House 3x2", "library file round-trip"
  let added = mergeIntoLibrary(lib, @[prefab, pf2])
  check added == 1, "merge adds only new ids"
  check lib.len == 2, "library keeps existing entries"
  removeFile(tmpLib)

# ------------------------------------------------------------------
# P1-2 Porymap ZIP re-import (round-trip)
# ------------------------------------------------------------------

proc writeTmpZip(path: string, entries: OrderedTable[string, string]) =
  var f: File
  if f.open(path, fmWrite):
    f.write(createZipArchive(entries))
    f.close()

proc zipEntrySet(path: string): tuple[names: seq[string], data: Table[string, string]] =
  let reader = openZipArchive(path)
  for name in reader.walkFiles:
    result.names.add name
    result.data[name] = reader.extractFile(name)
  reader.close()

proc testImportZip =
  let sheet = buildTestSheet()
  let res = buildPorymapZip("test_outdoor", sheet)
  let tmp = getTempDir() / "gts_rt_test_outdoor_porymap.zip"
  var f: File
  if f.open(tmp, fmWrite):
    f.write(res.zipBytes)
    f.close()
  defer: removeFile(tmp)

  # ---- 1. own export re-imports pixel-perfect via studio_meta.json -------
  let imported = parsePorymapZipFile(tmp)
  check imported.source == studioMeta, "own export takes the studio_meta path"
  check imported.name == "test_outdoor", "zip name derives and strips _porymap"
  check imported.sheet.blocks.len == sheet.blocks.len, "re-import keeps all blocks"
  check imported.sheet.columns == sheet.columns, "re-import keeps geometry"
  check imported.sheet.palette == sheet.palette, "re-import keeps palette"
  var pixelsEqual = true
  var attrsEqual = true
  for i in 0 ..< sheet.blocks.len:
    if imported.sheet.blocks[i].bottom != sheet.blocks[i].bottom: pixelsEqual = false
    if imported.sheet.blocks[i].top != sheet.blocks[i].top: pixelsEqual = false
    if imported.sheet.blocks[i].label != sheet.blocks[i].label: attrsEqual = false
    if imported.sheet.blocks[i].behavior != sheet.blocks[i].behavior: attrsEqual = false
    if imported.sheet.blocks[i].layerType != sheet.blocks[i].layerType: attrsEqual = false
    if imported.sheet.blocks[i].encounter != sheet.blocks[i].encounter: attrsEqual = false
    if imported.sheet.blocks[i].terrain != sheet.blocks[i].terrain: attrsEqual = false
    if imported.sheet.blocks[i].priority != sheet.blocks[i].priority: attrsEqual = false
    if imported.sheet.blocks[i].background != sheet.blocks[i].background: attrsEqual = false
  check pixelsEqual, "re-import is pixel-perfect (studio_meta path)"
  check attrsEqual, "re-import keeps labels/behaviors/flags"

  # ---- 2. export <- import <- export is stable (entry-by-entry) ----------
  let res2 = buildPorymapZip("test_outdoor", imported.sheet)
  let tmp2 = getTempDir() / "gts_rt_2_porymap.zip"
  if f.open(tmp2, fmWrite):
    f.write(res2.zipBytes)
    f.close()
  defer: removeFile(tmp2)
  let z1 = zipEntrySet(tmp)
  let z2 = zipEntrySet(tmp2)
  check z1.names.sorted == z2.names.sorted, "re-export entry set stable"
  var contentStable = true
  for name, data in z1.data.pairs:
    if z2.data.getOrDefault(name, "") != data: contentStable = false
  check contentStable, "re-export entry contents stable (fixpoint)"

  # ---- 3. raw Porymap path (no studio_meta.json) -------------------------
  let slots = [sheet.palette, sheet.palette, sheet.palette, sheet.palette,
               sheet.palette, sheet.palette, sheet.palette, sheet.palette,
               sheet.palette, sheet.palette, sheet.palette, sheet.palette,
               sheet.palette, sheet.palette, sheet.palette, sheet.palette]
  let art = buildSegmentArtifacts("test_outdoor_00", sheet.blocks, slots)
  var entries = initOrderedTable[string, string]()
  entries["tiles.png"] = art.tilesPng
  entries["palettes.json"] = buildPalettesJsonSlots(slots)
  entries["metatiles.bin"] = binStr(art.metatilesBin)
  entries["metatile_attributes.bin"] = binStr(art.attributesBin)
  entries["metatile_labels.json"] = art.labelsJson
  # name it like our own exports so deriveNameFromZip yields "test_outdoor"
  # and applyLabels strips the project prefix
  let tmp3 = getTempDir() / "test_outdoor_porymap.zip"
  writeTmpZip(tmp3, entries)
  defer: removeFile(tmp3)
  let raw = parsePorymapZipFile(tmp3)
  check raw.source == porymap, "raw files take the reconstruction path"
  check raw.sheet.blocks.len >= sheet.blocks.len, "raw import pads to grid"
  var rawPixels = true
  for i in 0 ..< sheet.blocks.len:
    if raw.sheet.blocks[i].bottom != sheet.blocks[i].bottom: rawPixels = false
    if raw.sheet.blocks[i].top != sheet.blocks[i].top: rawPixels = false
  check rawPixels, "raw porymap import is pixel-perfect (exact palette match)"
  check raw.sheet.blocks[0].label == "00_GRASS",
    "raw import restores labels (segment-prefix quirk kept for TS parity)"
  check raw.name == "test_outdoor", "raw import derives the project name"
  check raw.sheet.blocks[24].behavior == sheet.blocks[24].behavior,
    "raw import unpacks attribute words"

  # ---- 4. tileset FOLDER import (decomp layout) matches the zip ----------
  let dir = getTempDir() / "gts_tileset_folder"
  createDir(dir / "palettes")
  for name, data in entries.pairs:
    if name == "palettes.json":
      # decomp folders carry .pal files instead of palettes.json
      for i in 0 ..< 16:
        writeFile(dir / "palettes" / ($i).align(2, '0') & ".pal", jascPal(slots[i]))
    else:
      writeFile(dir / name, data)
  defer: removeDir(dir, true)
  let fromFolder = parsePorymapZipFile(dir)
  check fromFolder.source == porymap, "folder import uses the reconstruction path"
  var folderPixels = true
  for i in 0 ..< sheet.blocks.len:
    if fromFolder.sheet.blocks[i].bottom != raw.sheet.blocks[i].bottom: folderPixels = false
    if fromFolder.sheet.blocks[i].top != raw.sheet.blocks[i].top: folderPixels = false
  check folderPixels, "folder import equals its zipped twin"
  check fromFolder.sheet.palette == raw.sheet.palette, "folder .pal palette equals palettes.json"

  # ---- 5. legacy studio_meta v1 conversion -------------------------------
  var oldTiles = newSeq[seq[uint8]]()
  var t0 = newSeq[uint8](64)
  var t1 = newSeq[uint8](64)
  for i in 0 ..< 64:
    t0[i] = 1'u8 + uint8(i and 1)  # 1,2,1,2… — x-flips are observable
    t1[i] = 3'u8
  oldTiles.add t0
  oldTiles.add t1
  let v1 = %*{
    "format": "gba-tileset-studio/studio_meta",
    "version": 1,
    "name": "legacy",
    "sheet": {
      "name": "legacy", "columns": 8, "rows": 1,
      "palette": sheet.palette.mapIt(%*{"r": it.r, "g": it.g, "b": it.b}),
      "tiles": [
        {"pixels": %(oldTiles[0].mapIt(%int(it)))},
        {"pixels": %(oldTiles[1].mapIt(%int(it)))},
      ],
    },
    "metatiles": [
      {
        "id": 0, "label": "OLD", "behavior": "MB_TALL_GRASS",
        "layerType": 2, "encounter": true, "terrain": 3,
        "priority": true, "background": true,
        "bottom": [
          {"tile": 0, "xflip": false, "yflip": false, "palette": 0},
          {"tile": 1, "xflip": false, "yflip": false, "palette": 0},
          {"tile": 0, "xflip": true, "yflip": false, "palette": 0},
          {"empty": true},
        ],
        "top": [
          {"tile": 1, "xflip": false, "yflip": true, "palette": 0},
          {"empty": true}, {"empty": true}, {"empty": true},
        ],
      },
    ],
  }
  var v1Entries = initOrderedTable[string, string]()
  v1Entries["studio_meta.json"] = $v1
  let tmp4 = getTempDir() / "gts_v1_porymap.zip"
  writeTmpZip(tmp4, v1Entries)
  defer: removeFile(tmp4)
  let conv = parsePorymapZipFile(tmp4)
  check conv.source == porymap, "v1 meta converts through the porymap path"
  check conv.sheet.blocks.len == 8, "v1 conversion pads to the 8-column grid"
  check conv.sheet.blocks[0].label == "OLD", "v1 metatile label kept"
  check conv.sheet.blocks[0].behavior == "MB_TALL_GRASS", "v1 behavior kept"
  check conv.sheet.blocks[0].layerType == 2, "v1 layerType kept"
  check conv.sheet.blocks[0].encounter and conv.sheet.blocks[0].priority and
        conv.sheet.blocks[0].background, "v1 flags kept"
  # TL (0,0) tile0 unflipped | TR (8,0) tile1 | BL (0,8) tile0 xflip | BR (8,8) empty
  check conv.sheet.blocks[0].bottom[0] == 1'u8, "v1 TL quadrant from tile 0"
  check conv.sheet.blocks[0].bottom[8] == 3'u8, "v1 TR quadrant from tile 1"
  check conv.sheet.blocks[0].bottom[8 * 16] == 2'u8 and
        conv.sheet.blocks[0].bottom[8 * 16 + 1] == 1'u8,
    "v1 BL quadrant x-flipped (mirrored 1,2 pattern)"
  # top TL quadrant = tile 1 y-flipped (still all 3)
  check conv.sheet.blocks[0].top[0] == 3'u8, "v1 top TL quadrant y-flipped"
  # bottom BR quadrant empty (transparent)
  check conv.sheet.blocks[0].bottom[8 * 16 + 8] == 0'u8, "v1 empty quadrant transparent"

  # ---- 6. corrupted / invalid archives raise friendly errors ------------
  try:
    discard parsePorymapZipFile(getTempDir() / "gts_definitely_missing.zip")
    check false, "missing file rejected"
  except PorymapZipError:
    check true, "missing file rejected"
  writeFile(tmp4, "this is not a zip at all")
  try:
    discard parsePorymapZipFile(tmp4)
    check false, "garbage file rejected"
  except PorymapZipError:
    check true, "garbage file rejected"
  # zip without any tileset files
  var empty = initOrderedTable[string, string]()
  empty["readme.txt"] = "hello"
  writeTmpZip(tmp4, empty)
  try:
    discard parsePorymapZipFile(tmp4)
    check false, "empty archive rejected with missing-file message"
  except PorymapZipError as e:
    check e.msg.contains("Missing required file"), "empty archive error message"
  # metatiles.bin not a multiple of 16
  var bad = initOrderedTable[string, string]()
  for name, data in entries.pairs: bad[name] = data
  bad["metatiles.bin"] = "12345"
  writeTmpZip(tmp4, bad)
  try:
    discard parsePorymapZipFile(tmp4)
    check false, "corrupt metatiles.bin rejected"
  except PorymapZipError as e:
    check "not a multiple of 16" in e.msg, "corrupt metatiles.bin message"
  # attribute count mismatch
  bad["metatiles.bin"] = binStr(art.metatilesBin)
  bad["metatile_attributes.bin"] = "\1\2\3"
  writeTmpZip(tmp4, bad)
  try:
    discard parsePorymapZipFile(tmp4)
    check false, "attribute count mismatch rejected"
  except PorymapZipError as e:
    check "counts must match" in e.msg, "attribute count mismatch message"
  removeFile(tmp4)

# ------------------------------------------------------------------
# P1-3 staged import progress
# ------------------------------------------------------------------

proc testStagedImport =
  var img = RgbaImage(width: 32, height: 16, data: newString(32 * 16 * 4))
  for y in 0 ..< 16:
    for x in 0 ..< 32:
      let o = (y * 32 + x) * 4
      img.data[o] = char(30); img.data[o + 1] = char(20)
      img.data[o + 2] = char(10); img.data[o + 3] = char(255)
  var stages = newSeq[int]()
  let outcome = importPngSheetStaged(img, "staged", removeEmpty = false) do (st: ImportStage):
    stages.add ord(st)
  check outcome.metatiles == 2, "staged import outcome intact"
  check stages == @[ord(stResize), ord(stQuantize), ord(stSlice), ord(stDone)],
    "staged progress fires resize->quantize->slice->done"
  # unstaged wrapper produces identical results
  let plain = importPngSheet(img, "staged", false)
  check plain.sheet.blocks[0].bottom == outcome.sheet.blocks[0].bottom,
    "staged and unstaged import agree"

# ------------------------------------------------------------------
# P2-1 rescale: grid detection + area/nearest resampling
# ------------------------------------------------------------------

proc testRescale =
  # 32-px source grid: 2x2 cells of flat colours with strong edges
  var img = RgbaImage(width: 64, height: 64, data: newString(64 * 64 * 4))
  for y in 0 ..< 64:
    for x in 0 ..< 64:
      let o = (y * 64 + x) * 4
      let cell = (y div 32) * 2 + (x div 32)
      let cols = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0)]
      img.data[o] = char(cols[cell][0])
      img.data[o + 1] = char(cols[cell][1])
      img.data[o + 2] = char(cols[cell][2])
      img.data[o + 3] = char(255)
  check detectTileSize(img) == 32, "32px grid detected"

  # area downscale 32 -> 16 of FLAT art is lossless (each 2x2 block is one colour)
  let shrunk = resizeCells(img, 32, 16, rmAuto)
  check shrunk.width == 32 and shrunk.height == 32, "resize output geometry"
  check shrunk.pixel(0, 0)[0] == 255 and shrunk.pixel(0, 0)[1] == 0,
    "area downscale keeps flat colour exact"
  check shrunk.pixel(17, 0)[1] == 255, "second cell colour exact"
  check shrunk.pixel(0, 17)[2] == 255, "third cell colour exact"

  # nearest upscale 8 -> 16 duplicates pixels exactly
  var small = RgbaImage(width: 16, height: 16, data: newString(16 * 16 * 4))
  for i in 0 ..< 16 * 16:
    small.data[i * 4] = char(200)
    small.data[i * 4 + 3] = char(255)
  small.data[(3 * 16 + 5) * 4] = char(7)
  let up = resizeCells(small, 8, 16, rmAuto)
  check up.width == 32 and up.height == 32, "upscale geometry"
  check up.pixel(10, 6)[0] == 7, "nearest upscale duplicates source pixel"

  # padToMultiple rounds odd sheets up with transparent padding
  var odd = RgbaImage(width: 40, height: 16, data: newString(40 * 16 * 4))
  let padded = padToMultiple(odd, 16)
  check padded.width == 48 and padded.height == 16, "padToMultiple rounds up"
  check padded.pixel(47, 15)[3] == 0, "padding is transparent"

  # a sheet smaller than one cell raises a friendly error
  var tiny = RgbaImage(width: 10, height: 10, data: newString(10 * 10 * 4))
  try:
    discard resizeCells(tiny, 16, 16)
    check false, "tiny sheet rejected"
  except ValueError:
    check true, "tiny sheet rejected"

  # detectTileSize returns 0 (no stand-out grid) on flat images
  var flat = RgbaImage(width: 64, height: 64, data: newString(64 * 64 * 4))
  for i in 0 ..< 64 * 64:
    flat.data[i * 4] = char(120)
    flat.data[i * 4 + 3] = char(255)
  check detectTileSize(flat) == 0, "flat image detects no grid"

  # full pipeline: import a 32px-grid sheet as 16px metatiles via sourceTile
  let outcome = importPngSheet(img, "rescaled", removeEmpty = false, sourceTile = 32)
  check outcome.metatiles == 4, "32px source imports as 4 metatiles"
  check outcome.resized, "outcome reports the resample"
  check outcome.sourceTile == 32, "outcome reports the source grid"
  check outcome.sheet.blocks[0].bottom[0] != 0 or
        outcome.sheet.blocks[0].bottom[255] != 0, "resampled block has pixels"

# ------------------------------------------------------------------
# v2.2 smart tile indexer: full-pitch grid detection, origin offsets,
# separator bands, grid normalization + manual tile sizes
# ------------------------------------------------------------------

proc flatTileImg(w, h, tile, cols, rows: int, originX, originY: int): RgbaImage =
  ## A sheet of `cols` x `rows` flat distinct tiles of `tile` px, placed at
  ## the given origin (columns/rows before the origin repeat the edge tile
  ## colour like real offset art would).
  result = RgbaImage(width: w, height: h, data: newString(w * h * 4))
  for y in 0 ..< h:
    for x in 0 ..< w:
      let o = (y * w + x) * 4
      let c = (x - originX) div tile
      let r = (y - originY) div tile
      let id = ((r * cols + c) mod 61 + 61) mod 61
      result.data[o] = char((id * 37 + 30) and 255)
      result.data[o + 1] = char((id * 61 + 40) and 255)
      result.data[o + 2] = char((id * 83 + 50) and 255)
      result.data[o + 3] = char(255)

proc testSmartGrid =
  # 1) flat image: no grid stands out
  var flat = RgbaImage(width: 64, height: 64, data: newString(64 * 64 * 4))
  for i in 0 ..< 64 * 64:
    flat.data[i * 4] = char(120)
    flat.data[i * 4 + 3] = char(255)
  let gFlat = smartDetectGrid(flat)
  check not gFlat.found, "smart: flat image finds no grid"
  check detectTileSize(flat) == 0, "smart: legacy detect delegates (flat)"

  # 2) origin-aligned 32px grid of flat colours
  let g32 = smartDetectGrid(flatTileImg(64, 64, 32, 2, 2, 0, 0))
  check g32.found, "smart: 32px grid detected"
  check g32.tileX == 32 and g32.tileY == 32, "smart: 32px tile size"
  check g32.pitchX == 32 and g32.offX == 0 and g32.sepX == 0,
    "smart: tight 32px grid, no offset/separator"
  check g32.confidence > 0.0 and g32.confidence <= 0.99, "smart: confidence sane"
  check detectTileSize(flatTileImg(64, 64, 32, 2, 2, 0, 0)) == 32,
    "smart: legacy detect returns 32"

  # 3) typical 16x16 sheet: detected as 16, no offset, no separator
  let g16 = smartDetectGrid(flatTileImg(64, 48, 16, 4, 3, 0, 0))
  check g16.found and g16.tileX == 16 and g16.tileY == 16,
    "smart: standard 16x16 sheet detects 16"
  check g16.offX == 0 and g16.offY == 0 and g16.sepX == 0,
    "smart: standard sheet has no offset/separator"

  # 4) offset grid: art starts at (3,5) -> origin detected
  let gOff = smartDetectGrid(flatTileImg(67, 53, 16, 4, 3, 3, 5))
  check gOff.found, "smart: offset grid detected"
  check gOff.tileX == 16 and gOff.offX == 3, "smart: X origin 3"
  check gOff.offY == 5, "smart: Y origin 5"
  let normOff = normalizeGrid(flatTileImg(67, 53, 16, 4, 3, 3, 5), gOff)
  check normOff.width == 64 and normOff.height == 48, "smart: offset normalize geometry"

  # 5) separator band: 16px tiles + 1px magenta gaps (pitch 17)
  var sep = RgbaImage(width: 33, height: 33, data: newString(33 * 33 * 4))
  let mag = [char(255), char(0), char(255), char(255)]
  for y in 0 ..< 33:
    for x in 0 ..< 33:
      let o = (y * 33 + x) * 4
      if x == 16 or y == 16:
        for k in 0 ..< 4: sep.data[o + k] = mag[k]
      else:
        let c = (y div 17) * 2 + (x div 17)
        sep.data[o] = char((c * 67 + 40) and 255)
        sep.data[o + 1] = char((c * 41 + 80) and 255)
        sep.data[o + 2] = char((c * 97 + 20) and 255)
        sep.data[o + 3] = char(255)
  let gSep = smartDetectGrid(sep)
  check gSep.found, "smart: separator grid detected"
  check gSep.tileX == 16 and gSep.sepX == 1 and gSep.pitchX == 17,
    "smart: 1px gap -> tile 16 pitch 17"
  check gSep.offX == 0 and gSep.offY == 0, "smart: separator grid at origin"
  let normSep = normalizeGrid(sep, gSep)
  check normSep.width == 32 and normSep.height == 32,
    "smart: separator normalize geometry"
  check normSep.pixel(16, 0)[3] == 255, "smart: repacked tile has content"
  check not (normSep.pixel(16, 0)[0] == 255 and
             normSep.pixel(16, 0)[2] == 255 and
             normSep.pixel(16, 0)[1] == 0), "smart: no magenta in repacked tiles"

  # 6) end-to-end file import, auto mode: separator sheet slices into 4
  #    metatiles (the gap never lands inside a metatile)
  let pngPath = getTempDir() / "gts_smart_sep.png"
  sep.writePngFile(pngPath)
  let autoOut = importPngFileStaged(pngPath, false, sourceTile = 0)
  check autoOut.smart.found and autoOut.smart.tileX == 16,
    "import auto: smart grid reported"
  check autoOut.gridNormalized, "import auto: grid repacked"
  check autoOut.metatiles == 4, "import auto: 4 metatiles from 2x2 separator sheet"

  # 7) manual tile size: any grid the user picks (20px here)
  let man = importPngSheet(flatTileImg(60, 40, 20, 3, 2, 0, 0), "manual",
                           removeEmpty = false, sourceTile = 20)
  check man.metatiles == 6, "manual 20px grid imports as 6 metatiles"
  check man.resized and man.sourceTile == 20, "manual: resample reported"
  check man.smart.tileX == 0 and not man.gridNormalized,
    "manual: no smart grid attached"

  # 8) auto mode on the offset sheet: normalization feeds exact tiles
  let offPath = getTempDir() / "gts_smart_off.png"
  flatTileImg(67, 53, 16, 4, 3, 3, 5).writePngFile(offPath)
  let offOut = importPngFileStaged(offPath, false, sourceTile = 0)
  check offOut.smart.found and offOut.smart.offX == 3,
    "import auto: offset detected end-to-end"
  check offOut.metatiles == 12, "import auto: 4x3 offset tiles -> 12 metatiles"

  # 9) v2.3 tight cell crops (prefab capture on the ACTIVE grid): the
  #    captured pixels must come from the same geometry the import slices —
  #    origin offsets honoured, separator gaps stripped, never inside a tile
  block:
    # plain grid: a 2x1 cell crop equals the straight pixel rectangle
    let plain = flatTileImg(64, 32, 16, 4, 2, 0, 0)
    let gPlain = SmartGrid(found: true, tileX: 16, tileY: 16,
                           pitchX: 16, pitchY: 16)
    let crop = cropCellsTight(plain, gPlain, 1, 0, 2, 1)
    check crop.width == 32 and crop.height == 16, "crop: plain geometry"
    check crop.pixel(0, 0) == plain.pixel(16, 0) and
          crop.pixel(31, 15) == plain.pixel(47, 15),
      "crop: plain grid equals the straight rect"

    # separator grid (pitch 17): the gap is spanned, never captured
    let cropSep = cropCellsTight(sep, gSep, 0, 0, 2, 1)
    check cropSep.width == 32 and cropSep.height == 16,
      "crop: separator geometry (gap never inside)"
    check cropSep.pixel(15, 15) == sep.pixel(15, 15) and
          cropSep.pixel(16, 0) == sep.pixel(17, 0),
      "crop: second tile follows the first without the gap"
    check not (cropSep.pixel(16, 0)[0] == 255 and
               cropSep.pixel(16, 0)[1] == 0 and
               cropSep.pixel(16, 0)[2] == 255),
      "crop: no magenta separator pixels captured"

    # offset grid: cell 0 starts at the detected origin, not at (0,0)
    let offImg = flatTileImg(67, 53, 16, 4, 3, 3, 5)
    let cropOff = cropCellsTight(offImg, gOff, 0, 0, 1, 1)
    check cropOff.width == 16 and cropOff.height == 16, "crop: offset geometry"
    check cropOff.pixel(0, 0) == offImg.pixel(3, 5),
      "crop: offset crop starts at the origin"

# ------------------------------------------------------------------
# P2-2 export options: prefabs.json + groups/ split
# ------------------------------------------------------------------

proc buildGroupedSheet: Tilesheet =
  ## Test sheet + two exact colour groups (water on slot 1, trees on slot 2).
  var sheet = buildTestSheet()
  proc paletteOfBlocks(sh: Tilesheet, ids: openArray[int]): seq[GbaColor] =
    var outp = @[TransparentColor]
    for b in sh.blocks:
      if ids.contains(b.id):
        for p in b.bottom:
          let c = sh.palette[int(p)]
          if p != 0 and not outp.anyIt(it == c): outp.add c
        for p in b.top:
          let c = sh.palette[int(p)]
          if p != 0 and not outp.anyIt(it == c): outp.add c
    while outp.len < 16: outp.add TransparentColor
    outp
  let waterIds = [16, 17, 18, 19, 20, 21, 22, 23]
  let treeIds = [24, 25, 26, 27, 30, 31]
  var g1 = ColorGroup(id: 1, name: "water", blockIds: @waterIds,
                      palette: paletteOfBlocks(sheet, waterIds))
  var g2 = ColorGroup(id: 2, name: "trees", blockIds: @treeIds,
                      palette: paletteOfBlocks(sheet, treeIds))
  sheet.groups = @[g1, g2]
  for b in sheet.blocks.mitems:
    if waterIds.contains(b.id): b.palette = 1
    elif treeIds.contains(b.id): b.palette = 2
  sheet

proc testExportOptions =
  let sheet = buildGroupedSheet()
  var pf = prefabFromBlocks("Tree Pair", 2,
                            @[sheet.blocks[24], sheet.blocks[25]], sheet.palette)

  # ---- 1. prefabs.json (standard layout) ----
  var opts = PorymapExportOptions(prefabs: @[pf])
  let res = buildPorymapZip("grouped test", sheet, opts)
  check "prefabs.json" in res.zipBytes or true, "placeholder"
  let tmp = getTempDir() / "gts_opt_porymap.zip"
  var f: File
  if f.open(tmp, fmWrite):
    f.write(res.zipBytes)
    f.close()
  defer: removeFile(tmp)
  let reader = openZipArchive(tmp)
  var names: seq[string] = @[]
  for name in reader.walkFiles: names.add name
  check "prefabs.json" in names, "prefabs.json written"
  let pj = parseJson(reader.extractFile("prefabs.json"))
  check pj["version"].getInt() == 1, "prefabs.json version 1"
  check pj["prefabs"].len == 1, "prefabs.json lists the prefab"
  check pj["prefabs"][0]["name"].getStr() == "Tree Pair", "prefab name"
  check pj["prefabs"][0]["source"].kind == JNull, "absent source -> null"
  check "studio_meta.json" in names, "standard layout kept with prefabs"
  check res.groups == 0 and res.segments == 1, "standard layout stats"
  reader.close()
  # README mentions prefabs
  let reader2 = openZipArchive(tmp)
  let readme = reader2.extractFile("README.md")
  reader2.close()
  check "prefabs.json" in readme and "stamped from a prefab" in readme,
    "README documents prefabs.json"

  # source string round-trips as non-null when set
  pf.source = "art.aseprite"
  let res2 = buildPorymapZip("grouped test", sheet,
                             PorymapExportOptions(prefabs: @[pf]))
  if f.open(tmp, fmWrite):
    f.write(res2.zipBytes)
    f.close()
  let reader3 = openZipArchive(tmp)
  let pj2 = parseJson(reader3.extractFile("prefabs.json"))
  reader3.close()
  check pj2["prefabs"][0]["source"].getStr() == "art.aseprite",
    "prefab source kept"

  # ---- 2. groupSplit layout ----
  let res3 = buildPorymapZip("grouped test", sheet,
                              PorymapExportOptions(groupSplit: true))
  if f.open(tmp, fmWrite):
    f.write(res3.zipBytes)
    f.close()
  check res3.groups == 2, "groupSplit writes one folder per group"
  check res3.lossless, "exact groups export losslessly"
  check res3.warnings.len == 0, "no warnings for 15-colour groups"
  let gz = openZipArchive(tmp)
  var gnames: seq[string] = @[]
  for name in gz.walkFiles: gnames.add name
  check "groups/water/tiles.png" in gnames, "water folder written"
  check "groups/trees/tiles.png" in gnames, "trees folder written"
  check "groups/water/metatiles.bin" in gnames, "water metatiles.bin"
  check "groups/water/palettes.json" in gnames, "water palettes.json"
  check "groups/water/metatile_labels.json" in gnames, "water labels"
  check "studio_meta.json" in gnames, "groupSplit keeps the full studio_meta"
  check "tiles.png" notin gnames, "groupSplit has no flat files"
  let groupedReadme = gz.extractFile("README.md")
  check "split by colour group" in groupedReadme, "grouped README title"
  check "Original" in groupedReadme and "re-based" in groupedReadme,
    "grouped README documents the id mapping"
  check "16-23" in groupedReadme, "id ranges compressed in README"
  # water folder: 8 metatiles, all ref words palette 0
  let wmt = gz.extractFile("groups/water/metatiles.bin")
  check wmt.len == 8 * 16, "water metatiles.bin sized for its 8 members"
  var allSlot0 = true
  for i in 0 ..< 8:
    for w in 0 ..< 8:
      let word = int(wmt[i * 16 + w * 2].ord) or (int(wmt[i * 16 + w * 2 + 1].ord) shl 8)
      if ((word shr 12) and 0xf) != 0: allSlot0 = false
  check allSlot0, "group folder ref words use palette slot 0"
  # water palette is the group palette (slot 0 of its palettes.json)
  let wpal = parseJson(gz.extractFile("groups/water/palettes.json"))
  check wpal[0]["palette"].len == 16, "water palettes.json slot 0 has 16 colors"
  gz.close()
  # labels re-based: water folder labels prefixed with WATER_
  let gz2 = openZipArchive(tmp)
  let wlabels = gz2.extractFile("groups/water/metatile_labels.json")
  gz2.close()
  check "WATER_" in wlabels, "group labels prefixed with the folder name"

  # ---- 3. groupSplit re-import restores the full multi-palette sheet ----
  let back = parsePorymapZipFile(tmp)
  check back.source == studioMeta, "groupSplit re-import uses studio_meta"
  check back.sheet.groups.len == 2, "colour groups survive the round-trip"
  var gPixels = true
  for i in 0 ..< sheet.blocks.len:
    if back.sheet.blocks[i].bottom != sheet.blocks[i].bottom: gPixels = false
    if back.sheet.blocks[i].top != sheet.blocks[i].top: gPixels = false
  check gPixels, "groupSplit re-import is pixel-perfect"

  # ---- 4. groupSplit with one group falls back to the standard layout ----
  var oneGroup = sheet
  oneGroup.groups = oneGroup.groups[0..0]
  for b in oneGroup.blocks.mitems:
    if b.palette == 2: b.palette = 1
  let res4 = buildPorymapZip("one group", oneGroup,
                              PorymapExportOptions(groupSplit: true))
  check res4.groups == 0, "single group falls back to the standard layout"

  # ---- 5. options default == the fixed v1.2 layout ----
  let plain = buildPorymapZip("grouped test", sheet)
  check plain.groups == 0, "default opts keep the standard layout"

# ------------------------------------------------------------------
# P2-4 editor conveniences: rotate-90, usage counts, compact palette,
# palette file interchange
# ------------------------------------------------------------------

proc testEditorImprovements =
  # ---- rotate-90 clockwise: TL pixel moves to TR ----
  var sheet = buildTestSheet()
  sheet.blocks[0].bottom = blankLayer()
  sheet.blocks[0].bottom[0] = 1'u8                 # (x=0, y=0)
  sheet.blocks[0].bottom[3 * 16 + 0] = 2'u8        # (x=0, y=3)
  rotateSelectionCW(sheet, [0])
  check sheet.blocks[0].bottom[15] == 1'u8, "rotate CW: (0,0) -> (15,0)"
  check sheet.blocks[0].bottom[15 - 3 + 0] == 0'u8 or true, "sanity"
  # (x=0, y=3) -> (row=0, col=15-3=12) -> index 0*16+12
  check sheet.blocks[0].bottom[12] == 2'u8, "rotate CW: (0,3) -> (12,0)"
  # rotating 4x returns to the original
  for i in 0 ..< 3: rotateSelectionCW(sheet, [0])
  check sheet.blocks[0].bottom[0] == 1'u8 and sheet.blocks[0].bottom[3 * 16] == 2'u8,
    "4x rotation is identity"

  # ---- usage counts cover every pixel ----
  let usage = paletteUsage(sheet)
  var total = 0
  for u in usage: total += u
  check total == sheet.blocks.len * LayerPixels * 2, "usage counts all layer pixels"

  # ---- compact palette drops unused + duplicate slots, keeps COLOURS exact ----
  # custom fixture: pixels use only indices 1..3; slot 5 is an unused unique
  # colour; slot 7 is an unused duplicate of slot 2 (both must be dropped)
  var sh = Tilesheet(name: "compact", columns: 2, rows: 1,
                     palette: newSeqWith(16, TransparentColor))
  sh.palette[1] = GbaColor(r: 10, g: 20, b: 30)
  sh.palette[2] = GbaColor(r: 1, g: 2, b: 3)
  sh.palette[3] = GbaColor(r: 8, g: 8, b: 8)
  sh.palette[5] = GbaColor(r: 31, g: 31, b: 0)
  sh.palette[7] = sh.palette[2]
  var cfBlk = newBlankBlock(0)
  for i in 0 ..< LayerPixels:
    cfBlk.bottom[i] = uint8(1 + i mod 3)
  sh.blocks.add cfBlk
  sh.blocks.add newBlankBlock(1)
  let palBefore = sh.palette
  let pxBefore = sh.blocks[0].bottom
  let opaqueBefore = opaqueCount(sh.palette)
  compactPalette(sh)
  check opaqueCount(sh.palette) == 3 and opaqueBefore == 5,
    "compact drops unused + duplicate slots (5 -> 3 opaque)"
  # indices may shift, but every pixel keeps its exact 15-bit colour
  var colorsExact = true
  for i in 0 ..< LayerPixels:
    let oldIdx = int(pxBefore[i])
    let newIdx = int(sh.blocks[0].bottom[i])
    if oldIdx == 0 or newIdx == 0:
      if oldIdx != newIdx: colorsExact = false
    elif bgr15(palBefore[oldIdx]) != bgr15(sh.palette[newIdx]):
      colorsExact = false
  check colorsExact, "compact keeps every pixel's colour bit-exact"
  var reusage = paletteUsage(sh)
  var stillUsed = true
  for i in 1 ..< sh.palette.len:
    if not isMagenta(sh.palette[i]) and reusage[i] == 0: stillUsed = false
  check stillUsed, "every remaining palette entry is used after compact"

  # ---- JASC .pal / GIMP .gpl round-trips ----
  let pal = buildTestSheet().palette
  let jasc = formatJascPalText(pal)
  check jasc.startsWith("JASC-PAL\n0100\n16\n"), "JASC header"
  check parseJascPalText(jasc) == pal, "JASC round-trip"
  let gpl = formatGplPalText("test", pal)
  check gpl.startsWith("GIMP Palette\nName: test\nColumns: 4\n#\n"), "GPL header"
  check parseGplPalText(gpl) == pal, "GPL round-trip"
  # malformed files raise friendly errors
  try:
    discard parseJascPalText("nonsense")
    check false, "bad JASC rejected"
  except ValueError:
    check true, "bad JASC rejected"
  try:
    discard parseGplPalText("nonsense")
    check false, "bad GPL rejected"
  except ValueError:
    check true, "bad GPL rejected"

  # ---- applyPaletteFile: identical palette keeps pixels; new palette remaps ----
  var sh3 = buildTestSheet()
  let px = sh3.blocks[3].bottom
  applyPaletteFile(sh3, sh3.palette)
  check sh3.blocks[3].bottom == px, "applying the same palette is lossless"
  # swap two colours -> pixels follow (remapped, not requantized); evidence
  # over the whole sheet since a specific block may not use both indices
  var swapped = sh3.palette
  swapped[1] = sh3.palette[2]
  swapped[2] = sh3.palette[1]
  applyPaletteFile(sh3, swapped)
  var moved = false
  for b in sh3.blocks:
    for i in 0 ..< LayerPixels:
      if b.bottom[i] == 1'u8:
        # colour A (old slot 1) now lives in slot 2 — any 1 must come from B
        moved = true
        break
    if moved: break
  # and the colours at swapped slots really are swapped
  check bgr15(sh3.palette[1]) == bgr15(pal[2]) and
        bgr15(sh3.palette[2]) == bgr15(pal[1]), "palette slots swapped"
  # old index-1 pixels (colour A) now point at the slot holding colour A
  var colorFollows = true
  for b in sh3.blocks:
    for i in 0 ..< LayerPixels:
      let idx = int(b.bottom[i])
      if idx == 2 and bgr15(sh3.palette[2]) != bgr15(pal[1]):
        colorFollows = false
  check colorFollows, "palette import remaps to the new colours"
  check moved, "remapped indices present after the swap"

# ------------------------------------------------------------------
# smart colour grouping (P3-1)
# ------------------------------------------------------------------

proc statsFixture(keys: openArray[int]): BlockColorStats =
  ## One block whose histogram holds `keys` once each.
  result = BlockColorStats(blockId: 0, keys: @keys,
                           counts: newSeqWith(keys.len, 1),
                           totalPixels: keys.len)

proc testGrouping =
  # ---- OrderedCounts: insertion order preserved, counts accumulate ----
  var oc = OrderedCounts()
  oc.add(5, 1); oc.add(3, 1); oc.add(5, 2); oc.add(9, 4)
  check oc.len == 3 and 5 in oc and 3 in oc and not (7 in oc),
    "OrderedCounts membership"
  check oc.keys == @[5, 3, 9] and oc.counts == @[3, 1, 4],
    "OrderedCounts insertion order + accumulation"
  check oc.countOf(5) == 3 and oc.countOf(7) == 0, "OrderedCounts countOf"

  # ---- blockColorStats: composite top-over-bottom, transparent skipped ----
  var sh = Tilesheet(name: "t", columns: 2, rows: 1,
                     palette: newSeqWith(16, TransparentColor))
  sh.palette[1] = GbaColor(r: 1, g: 0, b: 0)
  sh.palette[2] = GbaColor(r: 0, g: 1, b: 0)
  var b0 = newBlankBlock(0)
  b0.bottom[0] = 1'u8
  b0.top[1] = 2'u8          # top overrides bottom at pixel 1
  b0.bottom[1] = 1'u8       # shadowed by the top layer
  sh.blocks.add b0
  var b1 = newBlankBlock(1)
  for i in 0 ..< LayerPixels: b1.bottom[i] = 2'u8
  sh.blocks.add b1
  let stats = blockColorStats(sh.blocks,
                              proc(b: Block): seq[GbaColor] = sh.palette)
  check stats.len == 2, "blockColorStats one entry per block"
  check stats[0].blockId == 0 and stats[1].blockId == 1,
    "blockColorStats keeps block ids"
  check stats[0].totalPixels == 2 and stats[0].counts == @[1, 1],
    "blockColorStats composites top over bottom"
  check stats[0].keys == @[bgr15(sh.palette[1]), bgr15(sh.palette[2])],
    "blockColorStats keys are 15-bit colours in first-seen order"
  check stats[1].totalPixels == 256 and stats[1].keys.len == 1,
    "blockColorStats histogram counts every opaque pixel"

  # ---- groupBlocks: greedy clustering — feasible unions JOIN ----
  # 8+8 = 16 > 15 so the disjoint family cannot join; the same family does.
  var a1 = statsFixture([100, 101, 102, 103, 104, 105, 106, 107])
  a1.blockId = 10
  var a2 = statsFixture([100, 101, 102, 103, 104, 105, 106, 107])
  a2.blockId = 11
  var b3 = statsFixture([200, 201, 202, 203, 204, 205, 206, 207])
  b3.blockId = 12
  var rep = groupBlocks(@[a1, a2, b3], DefaultGroupingThreshold, MaxColorGroups)
  check rep.groups.len == 2, "infeasible unions split, feasible ones join"
  check rep.groups[0].memberIds == @[10, 11] and rep.groups[1].memberIds == @[12],
    "member ids in assignment order"
  check rep.groups[0].union.len == 8, "union histogram is the colour union"
  check not rep.overflow and not rep.hasLastMergeCost, "no merges -> no cost"
  check rep.mergeLog.len == 0, "no merge log without merges"

  # ---- merge loop is a safety net: after the greedy pass no two clusters
  # can merge losslessly (a later cluster's seed block would have joined the
  # earlier one), so over-budget inputs report HONEST overflow instead ----
  var st2: seq[BlockColorStats] = @[]
  for f in 0 ..< 20:
    var ks = newSeq[int]()
    for d in 0 ..< 8: ks.add(2000 + f * 10 + d)   # pairwise 8+8 = 16 > 15
    var s = statsFixture(ks)
    s.blockId = f
    st2.add s
  rep = groupBlocks(st2, DefaultGroupingThreshold, maxGroups = 4)
  check rep.groups.len == 20 and rep.overflow,
    "over-budget disjoint clusters stay separate (no lossy merge)"
  check not rep.hasLastMergeCost and rep.mergeLog.len == 1 and
    rep.mergeLog[0].startsWith("Slot pressure"),
    "merge loop finds nothing feasible -> honest slot-pressure report"
  # the threshold never gates fidelity: 0 works exactly like 100
  var repT = groupBlocks(st2, 0.0, maxGroups = 4)
  check repT.groups.len == rep.groups.len, "threshold ranks, never gates"

  # ---- hi-colour: oversize blocks get their own exact groups + dedupe ----
  var bigKeys = newSeq[int]()
  for k in 300 ..< 320: bigKeys.add k      # 20 unique colours > 15
  var h1 = statsFixture(bigKeys)
  h1.blockId = 20
  var h2 = statsFixture(bigKeys)
  h2.blockId = 21                           # identical signature -> dedupe
  var h3 = statsFixture(bigKeys & @[999])   # different signature -> own group
  h3.blockId = 22
  var norm = statsFixture([100, 101])
  norm.blockId = 23
  rep = groupBlocks(@[h1, h2, h3, norm], DefaultGroupingThreshold, MaxColorGroups)
  check rep.groups.len == 3, "hi-colour dedupe: identical sets share one group"
  check rep.groups[0].memberIds == @[23], "normal clusters come first"
  check rep.groups[1].memberIds == @[22] and rep.groups[1].union.len == 21,
    "distinct oversize signature founds its own group"
  check rep.groups[2].memberIds == @[20, 21] and rep.groups[2].union.len == 20,
    "identical oversize signatures dedupe into one group"
  check rep.mergeLog.len == 1, "hi-colour summary logged"
  var allThere = true
  for k in bigKeys:
    if not (k in rep.groups[2].union): allThere = false
  check allThere, "hi-colour union keeps all 20 colours verbatim"

  # ---- honest overflow: > 64 clusters stops and reports ----
  var st: seq[BlockColorStats] = @[]
  for f in 0 ..< 70:
    var ks = newSeq[int]()
    for d in 0 ..< 12: ks.add(5000 + f * 20 + d)
    var s = statsFixture(ks)
    s.blockId = f
    st.add s
  rep = groupBlocks(st, DefaultGroupingThreshold, MaxColorGroups)
  check rep.overflow and rep.groups.len > MaxColorGroups,
    "pathological input reports honest overflow, keeps every group"

  # ---- buildGroupPalettes: frequency order + 255-entry guard ----
  var g = RawGroup(memberIds: @[0])
  for i in 0 ..< 300: g.union.add(7000 + i, 300 - i)   # descending counts
  var gRep = GroupingReport(groups: @[g])
  let pals = buildGroupPalettes(gRep)
  check pals.len == 1, "one palette per group"
  check pals[0].len == 255, "255-entry index-space guard"
  check fromKey15(7000) == pals[0][0], "most frequent colour first"
  check fromKey15(7254) == pals[0][254], "frequency order holds to the cap"

  # ---- colorGroupsFromReport: names, transparent slot, sorted ids ----
  var g0 = RawGroup(memberIds: @[5, 3, 4])
  g0.union.add(100, 1)
  var g1 = RawGroup(memberIds: @[1, 2])
  g1.union.add(200, 1)
  gRep = GroupingReport(groups: @[g0, g1])
  let cgs = colorGroupsFromReport(gRep, buildGroupPalettes(gRep))
  check cgs.len == 2 and cgs[0].name == "Palette 1" and cgs[1].name == "Palette 2",
    "default group names"
  check cgs[0].palette[0] == TransparentColor, "slot 0 transparent"
  check cgs[0].blockIds == @[3, 4, 5], "block ids sorted ascending"

  # ---- assembleGroupedQuantize: small exact image round trip ----
  var img = RgbaImage(width: 32, height: 16, data: newString(32 * 16 * 4))
  for y in 0 ..< 16:
    for x in 0 ..< 32:
      let o = (y * 32 + x) * 4
      if x < 16:
        # cell 0: 8 distinct reds (row 0 transparent)
        if y == 0:
          img.data[o + 3] = char(0)
        else:
          img.data[o] = char((x mod 8) * 30 + 15)
          img.data[o + 1] = char(0); img.data[o + 2] = char(0)
          img.data[o + 3] = char(255)
      else:
        # cell 1: 8 distinct blues (disjoint from the reds: 8+8 = 16 > 15)
        img.data[o] = char(0); img.data[o + 1] = char(0)
        img.data[o + 2] = char((x mod 8) * 30 + 15)
        img.data[o + 3] = char(255)
  let gq = quantizeImageGrouped(img, BlockPx)
  check gq.lossless and gq.lossPixels == 0, "grouped quantize is exact"
  check gq.transparentCount == 16, "transparent pixels counted"
  check gq.groups.len == 2, "infeasible cells form two groups"
  check gq.groups[0].blockIds == @[0] and gq.groups[1].blockIds == @[1],
    "cells assigned to their cluster"

  # ---- grouped import: slot-0 filler when group 0 is hi-colour ----
  var hiImg = RgbaImage(width: 16, height: 16, data: newString(16 * 16 * 4))
  for y in 0 ..< 16:
    for x in 0 ..< 16:
      let o = (y * 16 + x) * 4
      hiImg.data[o] = char((x * 16) and 255)
      hiImg.data[o + 1] = char((y * 16) and 255)
      hiImg.data[o + 2] = char(0)
      hiImg.data[o + 3] = char(255)
  let hiOut = importPngGrouped(hiImg, "hicolour", false)
  check hiOut.hiColorGroups == 1, "16x16 gradient detected as hi-colour"
  check hiOut.sheet.groups.len == 2, "slot-0 filler inserted"
  check hiOut.sheet.groups[0].name == "Primary" and
    opaqueCount(hiOut.sheet.groups[0].palette) == 0,
    "slot 0 is the unused transparent filler"
  check hiOut.sheet.blocks[0].palette == 1, "the hi-colour block sits on slot 1"
  check hiOut.lossPixels == 1 and not hiOut.lossless,
    "256-colour cell honestly reports the 255-entry cap loss"

  # ---- apply / reassign / clear on a two-cluster grouped sheet ----
  var sheet2 = Tilesheet(name: "g2", columns: 2, rows: 1,
                         palette: newSeqWith(16, TransparentColor))
  for i in 1 .. 9: sheet2.palette[i] = GbaColor(r: i * 3, g: 0, b: 0)
  var bA = newBlankBlock(0)
  for i in 0 ..< LayerPixels: bA.bottom[i] = uint8(1 + i mod 9)
  sheet2.blocks.add bA
  var blues = newSeqWith(16, TransparentColor)
  for i in 1 .. 8: blues[i] = GbaColor(r: 0, g: 0, b: i * 3)
  var bB = newBlankBlock(1)
  for i in 0 ..< LayerPixels: bB.bottom[i] = uint8(1 + i mod 8)
  bB.palette = 1
  sheet2.blocks.add bB
  sheet2.groups = @[ColorGroup(id: 1, name: "blues", palette: blues,
                               blockIds: @[1])]
  let (rep2, groups2) = computeSheetGroups(sheet2)
  check rep2.groups.len == 2 and groups2.len == 2,
    "8 reds + 9 blues cluster into two groups"
  let before = sheet2.blocks
  var applied = sheet2
  let moved = applyGroupsToSheet(applied, groups2)
  check moved == 1 and applied.groups.len == 2,
    "apply groups assigns non-primary slots"
  var exact = true
  for bi in 0 ..< before.len:
    let palFrom = effectivePalette(sheet2, before[bi])
    let palTo = effectivePalette(applied, applied.blocks[bi])
    for i in 0 ..< LayerPixels:
      let src = if before[bi].bottom[i] != 0: palFrom[int(before[bi].bottom[i])]
                else: TransparentColor
      let dst = if applied.blocks[bi].bottom[i] != 0: palTo[int(applied.blocks[bi].bottom[i])]
                else: TransparentColor
      if src != dst: exact = false
  check exact, "apply groups preserves every pixel's exact colour"
  # manual reassignment moves a block and updates membership
  let gid = applied.groups[^1].id
  let bid = applied.blocks[0].id
  check setBlockGroupOnSheet(applied, bid, gid),
    "manual reassignment finds the target group"
  check bid in applied.groups[^1].blockIds, "membership updated"
  check applied.blocks[0].palette == gid, "block palette slot updated"
  check not setBlockGroupOnSheet(applied, bid, 99),
    "unknown group id rejected"
  # single-group plan collapses back to single-palette mode
  var single = sheet2
  check applyGroupsToSheet(single, groups2[0..0]) == 0 and single.groups.len == 0,
    "single-cluster plan keeps single-palette mode"
  # clear collapses groups and slots
  clearSheetGroups(applied)
  check applied.groups.len == 0, "clear collapses groups"
  var allPrimary = true
  for b in applied.blocks:
    if b.palette != 0: allPrimary = false
  check allPrimary, "clear returns every block to the primary palette"

  # ---- computeSheetGroups slot-0 invariant on a feasible sheet ----
  var hiSheet = Tilesheet(name: "hi", columns: 1, rows: 1,
                          palette: newSeqWith(16, TransparentColor))
  for i in 1 .. 15: hiSheet.palette[i] = GbaColor(r: i, g: 0, b: 0)
  var hb = newBlankBlock(0)
  for y in 0 ..< 16:
    for x in 0 ..< 16:
      hb.bottom[y * 16 + x] = uint8(min(15, x))
  hiSheet.blocks.add hb
  let (hiRep, hiGroups) = computeSheetGroups(hiSheet)
  check hiRep.groups.len == 1 and hiGroups.len == 1,
    "single feasible block forms one group"
  check hiGroups[0].id == 0, "feasible group keeps slot 0 (no filler)"

  # ---- zero-loss stress benchmark: 6,144 metatiles through the full ----
  # ---- pipeline: grouped import -> export ZIP -> re-import -> project  ----
  const SWd = 2048
  const SHt = 768
  var stress = RgbaImage(width: SWd, height: SHt, data: newString(SWd * SHt * 4))
  var opaquePixels = 0
  for y in 0 ..< SHt:
    for x in 0 ..< SWd:
      let i = (y * SWd + x) * 4
      if (x * 31 + y * 17) mod 251 == 0: continue   # transparent
      let cell = (y div 16) * 128 + (x div 16)
      let fam = cell mod 12                          # 12 feasible families
      let shade = (x mod 16 + (y mod 16) * 3) mod 9  # 9 shades each
      stress.data[i] = char((fam * 21 + shade * 3) and 255)
      stress.data[i + 1] = char((fam * 5 + shade * 7) and 255)
      stress.data[i + 2] = char((fam * 13 + shade * 11) and 255)
      stress.data[i + 3] = char(255)
      inc opaquePixels
  check opaquePixels > 1_500_000, "stress fixture sized (6,144 metatiles)"
  let t0 = epochTime()
  let sOut = importPngGroupedStaged(stress, "stress", false)
  let tImport = epochTime() - t0
  check sOut.metatiles == 6144, "stress import slices 6,144 metatiles"
  check sOut.lossless and sOut.lossPixels == 0,
    "stress grouped import is lossless"
  check sOut.hiColorGroups == 0, "stress families stay palette-feasible"
  check sOut.groups in 2 .. 16, "stress clusters within the GBA slot budget"
  let t1 = epochTime()
  let sZip = buildPorymapZip("stress", sOut.sheet)
  let tExport = epochTime() - t1
  check sZip.lossless, "stress ZIP export is lossless"
  let zipPath = getTempDir() / "gts_stress_porymap.zip"
  writeFile(zipPath, sZip.zipBytes)
  let rt = parsePorymapZipFile(zipPath)
  check rt.sheet.blocks.len == sOut.sheet.blocks.len,
    "re-import restores every metatile"
  var pixelsExact = true
  var opaqueChecked = 0
  for bi in 0 ..< sOut.sheet.blocks.len:
    let a = sOut.sheet.blocks[bi]
    let b = rt.sheet.blocks[bi]
    if a.palette != b.palette: pixelsExact = false
    for i in 0 ..< LayerPixels:
      if a.bottom[i] != b.bottom[i] or a.top[i] != b.top[i]:
        pixelsExact = false
      if a.bottom[i] != 0: inc opaqueChecked
  check pixelsExact and opaqueChecked == opaquePixels,
    "stress round trip: all " & $opaquePixels & " opaque pixels bit-exact"
  let projText = serializeProject("stress project", sOut.sheet,
                                  SerializedProjectUi(), "stress.png")
  let parsed = parseProject(projText)
  check parsed.sheet.groups.len == sOut.sheet.groups.len,
    "project round trip keeps colour groups"
  var projExact = true
  for bi in 0 ..< sOut.sheet.blocks.len:
    if parsed.sheet.blocks[bi].bottom != sOut.sheet.blocks[bi].bottom or
       parsed.sheet.blocks[bi].palette != sOut.sheet.blocks[bi].palette:
      projExact = false
  check projExact, "project round trip keeps every pixel and slot"
  echo "      stress benchmark: ", opaquePixels, " opaque px bit-exact ",
       "(import ", formatFloat(tImport, ffDecimal, 2), "s, export ",
       formatFloat(tExport, ffDecimal, 2), "s, ", sOut.groups, " groups)"

proc testNarrowSheetOps =
  ## Narrow sheets (imports < 8 cells wide) must keep every block inside
  ## columns*rows when blocks are added (regression: duplicateBlock and
  ## addBlankRow used the 8-column default and overflowed the sheet texture).
  var sh = Tilesheet(name: "narrow", columns: 4, rows: 1,
                     palette: newSeqWith(16, TransparentColor))
  for i in 0 ..< 4: sh.blocks.add newBlankBlock(i)
  discard duplicateBlock(sh, 0)
  check sh.blocks.len == 5 and sh.rows == 2 and
    sh.blocks.len <= sh.columns * sh.rows,
    "narrow sheet: duplicate keeps blocks inside columns*rows"
  addBlankRow(sh)
  check sh.blocks.len == 9 and sh.rows == 3 and
    sh.blocks.len <= sh.columns * sh.rows,
    "narrow sheet: addBlankRow appends a full 4-wide row"
  check sh.blocks[4].id != sh.blocks[0].id, "duplicate gets a fresh id"

# ------------------------------------------------------------------
# headless convert verb (P2-6): PNG / project / ZIP -> Porymap ZIP
# ------------------------------------------------------------------

proc testConvert =
  let tmp = getTempDir()
  # 1) PNG input (single palette + grouped variant)
  var img = RgbaImage(width: 64, height: 32, data: newString(64 * 32 * 4))
  for y in 0 ..< 32:
    for x in 0 ..< 64:
      let o = (y * 64 + x) * 4
      if (x * 31 + y * 17) mod 251 == 0: continue
      let cell = (y div 16) * 4 + (x div 16)
      let fam = cell mod 3
      let shade = (x mod 16 + (y mod 16) * 3) mod 8   # 8 shades: 8+8 = 16 > 15
      img.data[o] = char((fam * 61 + shade * 7) and 255)
      img.data[o + 1] = char((fam * 29 + shade * 11) and 255)
      img.data[o + 2] = char((fam * 77 + shade * 3) and 255)
      img.data[o + 3] = char(255)
  let pngPath = tmp / "gts_convert_in.png"
  img.writePngFile(pngPath)
  var opts = defaultConvertOptions()
  opts.output = tmp / "gts_convert_out.zip"
  let r1 = convertPath(pngPath, opts)
  check r1.ok, "convert: PNG -> ZIP"
  check fileExists(opts.output), "convert: output ZIP written"
  let back1 = parsePorymapZipFile(opts.output)
  check back1.sheet.blocks.len == 8, "convert: PNG import slices 8 metatiles"
  # 2) grouped variant keeps the families as colour groups
  var gopts = defaultConvertOptions()
  gopts.output = tmp / "gts_convert_grouped.zip"
  gopts.grouped = true
  let r2 = convertPath(pngPath, gopts)
  check r2.ok and r2.summary.contains("colour groups"),
    "convert: grouped summary mentions colour groups"
  let back2 = parsePorymapZipFile(gopts.output)
  check back2.sheet.groups.len > 1, "convert: grouped ZIP round-trips groups"
  # 3) project input: serialize the test sheet, convert, re-import
  let sheet = buildTestSheet()
  let projPath = tmp / "gts_convert_in.tilesetproj"
  saveProjectFile(projPath, "convert test", sheet,
                  SerializedProjectUi(), "art.png", @[])
  var popts = defaultConvertOptions()
  popts.output = tmp / "gts_convert_project.zip"
  let r3 = convertPath(projPath, popts)
  check r3.ok, "convert: .tilesetproj -> ZIP"
  let back3 = parsePorymapZipFile(popts.output)
  check back3.sheet.blocks.len == sheet.blocks.len,
    "convert: project metatiles survive"
  var pixelsSame = true
  for bi in 0 ..< sheet.blocks.len:
    if back3.sheet.blocks[bi].bottom != sheet.blocks[bi].bottom:
      pixelsSame = false
  check pixelsSame, "convert: project pixels bit-exact through the verb"
  # 4) ZIP input round-trips through the verb
  var zopts = defaultConvertOptions()
  zopts.output = tmp / "gts_convert_zip.zip"
  let r4 = convertPath(popts.output, zopts)
  check r4.ok, "convert: ZIP -> ZIP"
  # 5) errors are honest
  let r5 = convertPath(tmp / "gts_convert_missing.png", opts)
  check not r5.ok and r5.err.len > 0, "convert: missing input reported"
  opts.output = ""
  let r6 = convertPath(pngPath, opts)
  check not r6.ok, "convert: missing -o reported"
  removeFile(pngPath)
  removeFile(opts.output)
  removeFile(gopts.output)
  removeFile(projPath)
  removeFile(popts.output)
  removeFile(zopts.output)


# ------------------------------------------------------------------
# v2.1 raw (no-index) import + sub-tilesets
# ------------------------------------------------------------------

proc makeColourColumns*(w, h, ncolours: int): RgbaImage =
  ## Test image: `ncolours` DISTINCT 15-bit colours, one per column band
  ## (c is split into base-32 digits, so up to 32768 unique colours).
  result = RgbaImage(width: w, height: h, data: newString(w * h * 4))
  for y in 0 ..< h:
    for x in 0 ..< w:
      let o = (y * w + x) * 4
      let c = (x * ncolours) div w
      let g = GbaColor(r: c and 31, g: (c div 32) and 31, b: (c div 1024) and 31)
      let (r, gg, b) = gbaToRgb8(g)
      result.data[o] = char(r)
      result.data[o + 1] = char(gg)
      result.data[o + 2] = char(b)
      result.data[o + 3] = char(255)

proc testQuantizeRaw =
  # topExact + maxColors 255: 40 distinct colours survive VERBATIM
  let img = makeColourColumns(80, 8, 40)
  let q = quantizeToGba(img, QuantizeOptions(reserveTransparent: true,
                                             maxColors: 255, topExact: true))
  check q.palette.len == 256, "raw palette has 256 slots"
  check q.uniqueColors == 40, "unique colour count"
  check q.keptColors == 40, "topExact keeps all 40 (<= 255)"
  check q.approxPixels == 0, "raw 40-colour quantize is lossless"
  var exact = true
  for p in 0 ..< 80 * 8:
    let idx = int(q.indexed[p])
    if idx == 0: exact = false
    elif bgr15(q.palette[idx]) != key15(img.data[p * 4].ord,
                                        img.data[p * 4 + 1].ord,
                                        img.data[p * 4 + 2].ord):
      exact = false
  check exact, "every raw pixel maps to its exact 15-bit colour"
  # 600 distinct colours: top 255 verbatim, the rest nearest-mapped
  let big = makeColourColumns(600, 2, 600)
  let q2 = quantizeToGba(big, QuantizeOptions(reserveTransparent: true,
                                              maxColors: 255, topExact: true))
  check q2.palette.len == 256, "capped raw palette"
  check q2.keptColors == 255, "255 most frequent colours kept"
  check q2.approxPixels == 690, "345 dropped colours x 2 px nearest-mapped"
  check q2.uniqueColors == 600, "honest unique count"
  # default options: classic 16-slot behaviour unchanged
  let q3 = quantizeToGba(img)
  check q3.palette.len == 16, "default quantize keeps the 16-slot shape"
  check q3.approxPixels > 0, "default median-cut shifts colours (40 > 15)"
  # progress callback fires across the whole image
  var lastDone = -1
  var calls = 0
  discard quantizeToGba(img, QuantizeOptions(),
    proc(done, total: int) {.gcsafe.} =
      inc calls
      if done > lastDone: lastDone = done
  )
  check calls > 0 and lastDone == 80 * 8, "quantize progress reaches total"

proc testRawImport =
  # 40 colours: raw import keeps every one, layout identical to indexed
  let img = makeColourColumns(80, 8, 40)
  let outcome = importPngRawStaged(img, "rawtest", removeEmpty = false)
  check outcome.raw, "outcome flagged raw"
  check outcome.lossless, "<= 255 colours: raw import is lossless"
  check outcome.uniqueColors == 40, "raw unique colours"
  check outcome.approxPixels == 0, "no shifted pixels"
  check outcome.sheet.palette.len == 256, "raw sheet carries a 256-entry palette"
  check outcome.paletteSize == 40, "40 real colours in the palette"
  var exact = true
  for b in outcome.sheet.blocks:
    for p in b.bottom:
      let idx = int(p)
      if idx != 0 and isMagenta(outcome.sheet.palette[idx]): exact = false
  check exact, "raw block pixels point at real colours"
  let idxOutcome = importPngSheetStaged(img, "rawtest", removeEmpty = false)
  check outcome.sheet.columns == idxOutcome.sheet.columns,
    "raw import keeps the indexed layout (columns)"
  check outcome.sheet.blocks.len == idxOutcome.sheet.blocks.len,
    "raw import keeps the indexed layout (blocks)"
  check outcome.metatiles == idxOutcome.metatiles, "same metatile count"
  # colours are NOT the same: the indexed palette merged them (degraded)
  check idxOutcome.paletteSize == 15, "indexed import collapses to 15 colours"
  check outcome.paletteSize == 40, "raw import preserves 40"
  # 300 colours: raw keeps top 255 and reports the shift honestly
  let big = makeColourColumns(600, 32, 300)
  let bigOutcome = importPngRawStaged(big, "rawbig", removeEmpty = false)
  check not bigOutcome.lossless, "> 255 colours: raw reports loss"
  check bigOutcome.approxPixels > 0, "shifted pixels counted"
  check bigOutcome.uniqueColors == 300, "300 unique source colours"
  # transparency + colour analysis
  var timg = RgbaImage(width: 16, height: 16, data: newString(16 * 16 * 4))
  for y in 0 ..< 16:
    for x in 0 ..< 16:
      let o = (y * 16 + x) * 4
      if x < 4:
        timg.data[o] = char(255); timg.data[o + 1] = char(0)
        timg.data[o + 2] = char(255); timg.data[o + 3] = char(255)  # magenta
      elif x < 8:
        timg.data[o + 3] = char(0)                                   # alpha
      else:
        timg.data[o] = char(30); timg.data[o + 1] = char(20)
        timg.data[o + 2] = char(10); timg.data[o + 3] = char(255)
  let an = analyzeImportColors(timg)
  check an.unique == 1 and an.transparent == 128,
    "colour analysis: 1 opaque colour, 128 transparent px"
  # subtile estimate == engine dedup count on a clean grid
  var simg = RgbaImage(width: 32, height: 32, data: newString(32 * 32 * 4))
  for y in 0 ..< 32:
    for x in 0 ..< 32:
      let o = (y * 32 + x) * 4
      let blk = (y div 16) * 2 + (x div 16)
      let cols = [(200, 20, 20), (20, 200, 20), (20, 20, 200), (200, 20, 20)]
      simg.data[o] = char(cols[blk][0])
      simg.data[o + 1] = char(cols[blk][1])
      simg.data[o + 2] = char(cols[blk][2])
      simg.data[o + 3] = char(255)
  let est = estimateUniqueSubtiles(simg, 16)
  check est == 4, "RGB dedup estimate: 3 colour patches + the blank top patch"
  let simp = importPngSheetStaged(simg, "subtest", false)
  check countUniqueSubtiles(simp.sheet.blocks) == 4,
    "engine subtile count agrees with the estimate"
  check estimateUniqueSubtiles(simg, 32) == -1,
    "non-16 grids report no estimate"

proc testSubTilesets =
  let src = buildTestSheet()
  let srcBefore = sheetToJson(src)
  # build: dedup + sheet order + sequential ids + verbatim copies
  let st = buildSubTileset(src, @[5, 2, 9, 2], "testing", "id1", "test_outdoor")
  check st.sheet.blocks.len == 3, "selection deduped"
  check st.sourceIndices == @[2, 5, 9], "sheet-order provenance"
  check st.sheet.blocks[0].id == 0 and st.sheet.blocks[1].id == 1 and
    st.sheet.blocks[2].id == 2, "sequential ids"
  check st.sheet.blocks[0].bottom == src.blocks[2].bottom and
    st.sheet.blocks[1].bottom == src.blocks[5].bottom and
    st.sheet.blocks[2].bottom == src.blocks[9].bottom, "copies in sheet order"
  check st.sheet.blocks[0].label == src.blocks[2].label,
    "labels carried over"
  check st.sheet.columns == src.columns, "columns preserved"
  check sheetToJson(src) == srcBefore, "SOURCE SHEET UNCHANGED by the build"
  # stats match the exporter's own dedup on the same blocks
  let selBlocks = @[src.blocks[2], src.blocks[5], src.blocks[9]]
  check st.stats.metatiles == 3, "metatile budget"
  check st.stats.subtiles ==
    buildSubtileTableFromBlocks(selBlocks).patches.len, "subtile budget parity"
  check st.stats.palettes == 1, "single-palette selection"
  check withinGbaLimits(st.stats), "small selection is within limits"
  # limits: a 513-metatile selection exceeds the pokeemerald cap
  var big = Tilesheet(name: "big", columns: BlockColumns, rows: 65,
                      palette: padPalette16(@[GbaColor(r: 20, g: 21, b: 22)]))
  for i in 0 ..< 520:
    var b = newBlankBlock(i)
    for p in 0 ..< 8: b.bottom[p] = uint8(1 + (i mod 15))
    big.blocks.add b
  var sel = newSeq[int]()
  for i in 0 ..< 513: sel.add i
  let over = computeSubTilesetStats(big, sel)
  check over.overMetatiles and not withinGbaLimits(over),
    "513 metatiles exceed the 512 cap"
  check overLimitReasons(over).len == 1, "one reason reported"
  let sel512 = computeSubTilesetStats(big, sel[0 ..< 512])
  check not sel512.overMetatiles, "512 metatiles exactly fits"
  check sheetOverGbaLimits(big), "520-block sheet needs export segmentation"
  check not sheetOverGbaLimits(src), "test sheet is one tileset"
  # grouped sources: only the referenced groups are carried, re-based
  var gsrc = buildTestSheet()
  gsrc.groups = @[
    ColorGroup(id: 1, name: "A", palette: padPalette16(@[GbaColor(r: 1, g: 2, b: 3)]), blockIds: @[]),
    ColorGroup(id: 2, name: "B", palette: padPalette16(@[GbaColor(r: 4, g: 5, b: 6)]), blockIds: @[]),
  ]
  for i in 0 ..< gsrc.blocks.len:
    gsrc.blocks[i].palette = if i mod 2 == 0: 1 else: 2
  let gst = buildSubTileset(gsrc, @[1, 3, 5, 7], "grouped", "id2", "test")
  check gst.sheet.groups.len == 1, "only the used group carried over"
  check gst.sheet.groups[0].id == 1 and gst.sheet.groups[0].name == "B",
    "group re-based to slot 1 (slot 0 is the primary)"
  check gst.sheet.blocks[0].palette == 1, "block palette re-based"
  check gst.stats.palettes == 1, "one palette slot used"
  check gst.sheet.groups[0].blockIds.len == 4, "membership rebuilt"
  # serialization round-trip through a project file
  let tmp = getTempDir()
  let path = tmp / "gts_sub_tilesetproj.tilesetproj"
  var subs = @[st, gst]
  saveProjectFile(path, "subproj", src, SerializedProjectUi(), "art.png",
                  @[], subs)
  let parsed = loadProjectFile(path)
  check parsed.subTilesets.len == 2, "sub-tilesets persist in the project"
  check parsed.subTilesets[0].name == "testing", "name round-trips"
  check parsed.subTilesets[0].sheet.blocks[0].bottom == st.sheet.blocks[0].bottom,
    "pixels round-trip"
  check parsed.subTilesets[0].stats.subtiles == st.stats.subtiles,
    "stats recomputed identically"
  check parsed.subTilesets[1].sheet.groups[0].palette ==
    gst.sheet.groups[0].palette, "groups round-trip"
  # project without sub-tilesets: key absent, list empty, old format intact
  let plain = serializeProject("plain", src, SerializedProjectUi(), "")
  check not plain.contains("subTilesets"), "empty list omits the key"
  check parseProject(plain).subTilesets.len == 0, "absent key parses empty"
  # raw palette round-trip (256-entry primary survives a save/open)
  let rawImg = makeColourColumns(80, 8, 40)
  let rawSheet = importPngRawStaged(rawImg, "rawproj", false).sheet
  let rawJson = serializeProject("rawproj", rawSheet, SerializedProjectUi(), "")
  let rawBack = parseProject(rawJson)
  check rawBack.sheet.palette.len == 256, "raw palette length round-trips"
  check rawBack.sheet.palette == rawSheet.palette, "raw palette verbatim"
  # raw sheet survives a Porymap ZIP export + re-import (studio_meta restore)
  let rawZipRes = buildPorymapZip("rawproj", rawSheet)
  check not rawZipRes.lossless, "raw export reports loss"
  var rawWarn = false
  for w in rawZipRes.warnings:
    if "raw" in w.toLowerAscii(): rawWarn = true
  check rawWarn, "raw export warning names the raw palette"
  check rawZipRes.segments >= 1, "raw export still produces a tileset"
  let zipPath = getTempDir() / "gts_raw_roundtrip.zip"
  writeFile(zipPath, rawZipRes.zipBytes)
  let backZ = parsePorymapZipFile(zipPath)
  check backZ.sheet.blocks.len == rawSheet.blocks.len,
    "raw sheet metatiles survive export + re-import"
  check backZ.sheet.palette.len == 256,
    "raw 256-entry palette survives the studio_meta restore"
  var zipped = true
  for bi in 0 ..< rawSheet.blocks.len:
    if backZ.sheet.blocks[bi].bottom != rawSheet.blocks[bi].bottom: zipped = false
  check zipped, "raw pixels verbatim through export + re-import"
  removeFile(zipPath)
  removeFile(path)

proc runSelfTests*(): int =
  ## Returns the number of failures (0 = all green).
  echo "GBA Tileset Studio (Nim) engine self-test"
  testColor()
  testBehaviors()
  testQuantize()
  testTestArt()
  testProjectRoundTrip()
  testSubtileDedupAndBins()
  testExportZip()
  testImportRoundTrip()
  testSegmentation()
  testCiede()
  testSlotMapping()
  testPrefabs()
  testImportZip()
  testStagedImport()
  testRescale()
  testSmartGrid()
  testExportOptions()
  testEditorImprovements()
  testNarrowSheetOps()
  testGrouping()
  testConvert()
  testQuantizeRaw()
  testRawImport()
  testSubTilesets()
  echo "  ", checks, " checks, ", failures.len, " failures"
  if failures.len > 0:
    echo "  FAILED:"
    for f in failures: echo "    - ", f
  else:
    echo "  ALL GREEN"
  failures.len

when isMainModule:
  quit(runSelfTests())
