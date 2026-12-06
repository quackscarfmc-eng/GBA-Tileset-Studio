import std/[json, times, sequtils]
import gts/[types, color, ciede, prefabs, project, sheet, testart]

let sh = buildTestSheet()
let members = [sh.blocks[0], sh.blocks[1], sh.blocks[8], sh.blocks[9]]
var prefab = prefabFromBlocks("Big Tree", 2, members, sh.palette, "demo.png")
let house = [sh.blocks[0], sh.blocks[1], sh.blocks[2],
             sh.blocks[8], sh.blocks[9], sh.blocks[10]]
var pf2 = prefabFromBlocks("House 3x2", 3, house, sh.palette)
let ui = SerializedProjectUi(zoom: 4, showGrid: true, activeColor: 1,
                             activeLayer: 0, tool: 0)
let text = serializeProject("prefab project", sh, ui, "src.png", @[prefab, pf2])
let root = parseJson(text)
echo "root parsed, prefabs len=", root["prefabs"].len
let arr = root["prefabs"]
var one = %[arr[0]]
echo "parse #1 (Big Tree, has source)..."
discard parsePrefabs(one)
echo "  ok"
one = %[arr[1]]
echo "parse #2 (House 3x2, no source)..."
discard parsePrefabs(one)
echo "  ok"
echo "parse both..."
discard parsePrefabs(arr)
echo "  ok"
