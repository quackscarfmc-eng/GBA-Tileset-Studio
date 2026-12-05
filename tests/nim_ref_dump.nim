## Nim-side twin of the TS reference dump (same synthetic image, same JSON
## outputs) for byte-level port verification.
import std/[json, os, sequtils]
import gts/[demo, project, exporter, quantize, types, color, image]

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
let sheet = buildDemoSheet()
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
