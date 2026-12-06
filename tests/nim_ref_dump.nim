## Nim-side twin of the TS reference dump (same synthetic image, same JSON
## outputs) for byte-level port verification.
import std/[json, os, sequtils, strutils]
import gts/[testart, project, exporter, quantize, types, color, image,
               prefabs, importzip]
import zippy/ziparchives

# ---------------- 1. quantizer reference ----------------
const W = 48
const H = 32
var img = RgbaImage(width: W, height: H, data: newString(W * H * 4))
for y in 0 ..< H:
  for x in 0 ..< W:
    let i = (y * W + x) * 4
    let mode = (x * 7 + y * 13) mod 40
    if mode == 0:
      img.data[i] = char(255); img.data[i + 1] = char(0)
      img.data[i + 2] = char(255); img.data[i + 3] = char(255)
    elif mode == 1:
      img.data[i] = char(9); img.data[i + 1] = char(9)
      img.data[i + 2] = char(9); img.data[i + 3] = char(40)
    else:
      img.data[i] = char((mode * 29) and 255)
      img.data[i + 1] = char((mode * 67 + x * 3) and 255)
      img.data[i + 2] = char((mode * 13 + y * 5) and 255)
      img.data[i + 3] = char(255)

let q = quantizeToGba(img)
var qj = %*{
  "transparentCount": q.transparentCount,
  "width": q.width,
  "height": q.height,
  "indexed": q.indexed.mapIt(%int(it)),
}
var palArr = newJArray()
for c in q.palette:
  palArr.add %*{"r": c.r, "g": c.g, "b": c.b}
qj["palette"] = palArr
writeFile(getEnv("REF_DIR", ".") / "nim_quantize.json", $qj)
echo "quantize ok: ", q.transparentCount, " transparent"

# ---------------- 2. project serialization ----------------
let sheet = buildTestSheet()
let ui = SerializedProjectUi(zoom: 4, showGrid: true, activeColor: 3,
                             activeLayer: 1, tool: 2)
let projText = serializeProject("demo project", sheet, ui, "source.png")
writeFile(getEnv("REF_DIR", ".") / "nim_project.json", $parseJson(projText))
echo "project ok: ", projText.len, " bytes"

# ---------------- 3. ZIP export ----------------
let res = buildPorymapZip("Demo Outdoor", sheet)
writeFile(getEnv("REF_DIR", ".") / "nim_export.zip", res.zipBytes)
echo "export ok: ", res.segments, " segment(s), lossless = ", res.lossless

# ---------------- 4. demo block data ----------------
var blocksArr = newJArray()
for b in sheet.blocks:
  blocksArr.add %*{
    "id": b.id, "label": b.label, "behavior": b.behavior,
    "layerType": b.layerType, "encounter": b.encounter,
    "terrain": b.terrain, "priority": b.priority,
    "bottom": b.bottom.mapIt(%int(it)),
    "top": b.top.mapIt(%int(it)),
  }
writeFile(getEnv("REF_DIR", ".") / "nim_demo_blocks.json", $blocksArr)
echo "demo blocks ok: ", sheet.blocks.len


# ---------------- 5. prefab-carrying project (twin of the TS dump) ----------------
var pf1Blocks = @[sheet.blocks[0], sheet.blocks[1], sheet.blocks[8], sheet.blocks[9]]
var pf1 = prefabFromBlocks("Big Tree", 2, pf1Blocks, sheet.palette, "demo.png")
pf1.id = "fixed-prefab-1"
pf1.createdAt = 1700000000000'i64
var pf2Blocks = @[sheet.blocks[0], sheet.blocks[1], sheet.blocks[2],
                  sheet.blocks[8], sheet.blocks[9], sheet.blocks[10]]
var pf2 = prefabFromBlocks("House 3x2", 3, pf2Blocks, sheet.palette)
pf2.id = "fixed-prefab-2"
pf2.createdAt = 1700000000001'i64
let prefabUi = SerializedProjectUi(zoom: 2, showGrid: false, activeColor: 5,
                                   activeLayer: 0, tool: 3)
let prefabText = serializeProject("prefab project", sheet, prefabUi, "src.png",
                                  @[pf1, pf2])
let parsedPf = parseProject(prefabText)
let stamp = planPrefabStamp(pf1, sheet.palette)
var parsedNames = newSeq[string]()
var parsedIds = newSeq[string]()
for p in parsedPf.prefabs:
  parsedNames.add p.name
  parsedIds.add p.id
var stampPixels = newSeq[int]()
for v in stamp.blocks[0].bottom: stampPixels.add int(v)
writeFile(getEnv("REF_DIR", ".") / "nim_prefabs.json", $ %*{
  "serialized": parseJson(prefabText),
  "parsedCount": parsedPf.prefabs.len,
  "parsedNames": parsedNames,
  "parsedIds": parsedIds,
  "parsedPixels": parsedPf.prefabs[0].blocks[0].bottom.mapIt(%int(it)),
  "stampLabels": stamp.labels,
  "stampPixels": stampPixels,
})
echo "prefabs ok: ", parsedPf.prefabs.len, " prefabs round-trip"

# ---------------- 6. ZIP re-import (twin of the TS dump) ----------------
let rtTmp = getEnv("REF_DIR", ".") / "nim_rt_input.zip"
writeFile(rtTmp, res.zipBytes)
let rt = parsePorymapZipFile(rtTmp)
var rtBlocks = newSeq[JsonNode]()
for b in rt.sheet.blocks:
  rtBlocks.add %*{
    "id": b.id, "label": b.label, "behavior": b.behavior,
    "layerType": b.layerType, "encounter": b.encounter, "terrain": b.terrain,
    "priority": b.priority, "background": b.background, "palette": b.palette,
    "bottom": b.bottom.mapIt(%int(it)), "top": b.top.mapIt(%int(it)),
  }
writeFile(getEnv("REF_DIR", ".") / "nim_zip_reimport.json", $ %*{
  "name": rt.name,
  "source": (case rt.source
              of studioMeta: "studio_meta"
              of porymap: "porymap"),
  "palette": rt.sheet.palette.mapIt(%*{"r": it.r, "g": it.g, "b": it.b}),
  "blocks": rtBlocks,
})
echo "zip re-import ok: ", rt.sheet.blocks.len, " blocks via ", rt.source


# ---------------- 8. export options: groupSplit + prefabs.json ----------------
proc fnv1a(s: string): string =
  var h = 0xcbf29ce484222325'u64
  for c in s:
    h = h xor uint64(c.ord)
    h = h * 0x100000001b3'u64
  result = h.toHex(16).toLowerAscii()

proc paletteOf(sh: Tilesheet, ids: openArray[int]): seq[GbaColor] =
  var outp = @[sh.palette[0]]
  for b in sh.blocks:
    if not ids.contains(b.id): continue
    for p in b.bottom:
      if p == 0: continue
      let c = sh.palette[int(p)]
      if not outp.anyIt(it == c): outp.add c
    for p in b.top:
      if p == 0: continue
      let c = sh.palette[int(p)]
      if not outp.anyIt(it == c): outp.add c
  while outp.len < 16: outp.add sh.palette[0]
  outp

proc buildGroupedRefSheet(sh: Tilesheet): Tilesheet =
  const waterIds = [16, 17, 18, 19, 20, 21, 22, 23]
  const treeIds = [24, 25, 26, 27, 30, 31]
  result = sh
  result.groups = @[
    ColorGroup(id: 1, name: "water", palette: paletteOf(sh, waterIds),
               blockIds: @waterIds),
    ColorGroup(id: 2, name: "trees", palette: paletteOf(sh, treeIds),
               blockIds: @treeIds),
  ]
  for b in result.blocks.mitems:
    if waterIds.contains(b.id): b.palette = 1
    elif treeIds.contains(b.id): b.palette = 2

let gsheet = buildGroupedRefSheet(sheet)
var pfX = prefabFromBlocks("Tree Pair", 2,
                           @[gsheet.blocks[24], gsheet.blocks[25]], gsheet.palette)
pfX.id = "fixed-export-prefab"
pfX.createdAt = 1700000000002'i64
let optRes = buildPorymapZip("grouped demo", gsheet,
                             PorymapExportOptions(groupSplit: true, prefabs: @[pfX]))
let optTmp = getEnv("REF_DIR", ".") / "nim_opts_input.zip"
writeFile(optTmp, optRes.zipBytes)
let optReader = openZipArchive(optTmp)
let optReader2 = openZipArchive(optTmp)
writeFile(getEnv("REF_DIR", ".") / "nim_opts_readme.md", optReader2.extractFile("README.md"))
writeFile(getEnv("REF_DIR", ".") / "nim_opts_studio_meta.json", optReader2.extractFile("studio_meta.json"))
optReader2.close()
type KV = tuple[name: string, hash: string]
var kvs = newSeq[KV]()
for name in optReader.walkFiles:
  if name.endsWith("tiles.png"): continue
  kvs.add (name, fnv1a(optReader.extractFile(name)))
optReader.close()
var entriesObj = newJObject()
for kv in kvs: entriesObj[kv.name] = %kv.hash
writeFile(getEnv("REF_DIR", ".") / "nim_export_opts.json", $ %*{
  "fileName": optRes.fileName,
  "groups": optRes.groups,
  "segments": optRes.segments,
  "lossless": optRes.lossless,
  "warnings": optRes.warnings,
  "entries": entriesObj,
})
echo "export opts ok: ", optRes.groups, " groups, ", kvs.len, " hashed entries"

# ---------------- 9. grouping engine (twin of the TS dump) ----------------
import gts/grouping
import std/base64

proc unionJson(g: RawGroup): JsonNode =
  var arr = newJArray()
  for i in 0 ..< g.union.keys.len:
    arr.add %[g.union.keys[i], g.union.counts[i]]
  arr

proc reportJson(r: GroupingReport): JsonNode =
  var groupsArr = newJArray()
  for g in r.groups:
    groupsArr.add %*{"memberIds": g.memberIds, "union": unionJson(g)}
  var logArr = newJArray()
  for l in r.mergeLog: logArr.add %l
  %*{
    "groups": groupsArr,
    "overflow": r.overflow,
    "mergeLog": logArr,
    "lastMergeCost": (if r.hasLastMergeCost: %r.lastMergeCost else: newJNull()),
  }

proc palJson(p: seq[GbaColor]): JsonNode =
  var arr = newJArray()
  for c in p: arr.add %[c.r, c.g, c.b]
  arr

proc groupsJson(gs: openArray[ColorGroup]): JsonNode =
  var arr = newJArray()
  for g in gs:
    arr.add %*{"id": g.id, "name": g.name,
               "palette": palJson(g.palette), "blockIds": g.blockIds}
  arr

# 9a: sheet-level clustering of the demo sheet (single primary palette)
let gstats = blockColorStats(sheet.blocks,
                             proc(b: Block): seq[GbaColor] = sheet.palette)
let greport = groupBlocks(gstats, DefaultGroupingThreshold, MaxColorGroups)
let gpalettes = buildGroupPalettes(greport)
let ggroups = colorGroupsFromReport(greport, gpalettes)
writeFile(getEnv("REF_DIR", ".") / "nim_grouping.json", $ %*{
  "report": reportJson(greport),
  "palettes": block:
    var arr = newJArray()
    for p in gpalettes: arr.add palJson(p)
    arr,
  "groups": groupsJson(ggroups),
})
echo "grouping ok: ", greport.groups.len, " groups from ", sheet.blocks.len,
     " blocks, overflow = ", greport.overflow

# 9b: stress image grouped quantization (6,144 metatiles = 128x48 cells) —
# identical bytes to the TS twin: 28 normal families (9 shades), 64
# hi-colour cells in 2 fixed pattern classes (signatures differ only via
# per-cell transparent pixels), sparse transparency.
const SW = 2048
const SH = 768
var simg = RgbaImage(width: SW, height: SH, data: newString(SW * SH * 4))
for y in 0 ..< SH:
  for x in 0 ..< SW:
    let i = (y * SW + x) * 4
    let cell = (y div 16) * 128 + (x div 16)
    if (x * 31 + y * 17) mod 251 == 0: continue  # alpha stays 0
    let lx = x mod 16
    let ly = y mod 16
    if cell mod 97 == 0:
      if cell mod 194 == 0:
        simg.data[i] = char((lx * 17) and 255)
        simg.data[i + 1] = char((ly * 13) and 255)
        simg.data[i + 2] = char(((lx + ly) * 7) and 255)
      else:
        simg.data[i] = char((lx * 5 + 40) and 255)
        simg.data[i + 1] = char((ly * 23 + 60) and 255)
        simg.data[i + 2] = char(((lx * 2 + ly * 3) * 9) and 255)
    else:
      let fam = cell mod 28
      let shade = (lx + ly * 3) mod 9
      simg.data[i] = char((fam * 9 + shade * 3) and 255)
      simg.data[i + 1] = char((fam * 5 + shade * 7) and 255)
      simg.data[i + 2] = char((fam * 13 + shade * 11) and 255)
    simg.data[i + 3] = char(255)
let sstats = cellColorStats(simg, BlockPx)
let sreport = groupBlocks(sstats, DefaultGroupingThreshold, MaxColorGroups)
let sq = assembleGroupedQuantize(simg, BlockPx, sreport)
writeFile(getEnv("REF_DIR", ".") / "nim_grouping_stress.json", $ %*{
  "report": reportJson(sreport),
  "groups": groupsJson(sq.groups),
  "indexedB64": base64.encode(sq.indexed),
  "transparentCount": sq.transparentCount,
  "lossless": sq.lossless,
  "lossPixels": sq.lossPixels,
})
echo "grouping stress ok: ", sreport.groups.len, " groups, ",
     sq.transparentCount, " transparent, lossless = ", sq.lossless,
     " (", sq.lossPixels, " loss pixels )"
