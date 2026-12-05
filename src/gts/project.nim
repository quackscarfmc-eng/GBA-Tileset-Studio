## .tilesetproj — GBA Tileset Studio project files (Nim port of
## `src/lib/gba/project.ts`). JSON container with EMBEDDED BINARY tile data:
## every block layer (256 palette indices) is stored base64-encoded
## (`bottomB64`/`topB64`). The parser also accepts plain `bottom`/`top`
## arrays for forward compatibility and hand-edited files. Format and field
## order match the TypeScript engine so files round-trip between the web app
## and this native port.
import std/[json, base64, times, strutils, sequtils]
import types, color, sheet

const
  ProjectFormat* = "gba-tileset-studio/project"
  ProjectVersion* = 3
  ProjectExtension* = ".tilesetproj"

type
  ProjectFileError* = object of ValueError

  SerializedProjectUi* = object
    zoom*: int
    showGrid*: bool
    activeColor*: int
    activeLayer*: int      ## 0 = bottom, 1 = top
    tool*: int             ## ToolKind ord

  ParsedProject* = object
    name*: string
    sheet*: Tilesheet
    ui*: SerializedProjectUi ## zoom < 0 when the file had no valid ui block
    sourceFile*: string
    savedAt*: string

proc raiseProj(msg: string) {.noinline.} =
  raise newException(ProjectFileError, msg)

proc isoNow*(): string =
  ## JS `new Date().toISOString()` equivalent (UTC, milliseconds).
  now().utc.format("yyyy-MM-dd'T'HH:mm:ss'.'fff'Z'")

# ------------------------------------------------------------------
# Serialization
# ------------------------------------------------------------------

proc serializeProject*(name: string, sheet: Tilesheet, ui: SerializedProjectUi,
                       sourceFile: string): string =
  ## Write the whole editable state (sheet + groups + ui + provenance) as a
  ## versioned JSON project. Layer indices are packed VERBATIM (0..255).
  var sheetObj = newJObject()
  sheetObj["name"] = %sheet.name
  sheetObj["columns"] = %sheet.columns
  sheetObj["rows"] = %sheet.rows
  sheetObj["palette"] = %sheet.palette.mapIt(%*{"r": it.r, "g": it.g, "b": it.b})
  if sheet.groups.len > 0:
    sheetObj["groups"] = %sheet.groups.mapIt(%*{
      "id": it.id,
      "name": it.name,
      "palette": it.palette.mapIt(%*{"r": it.r, "g": it.g, "b": it.b}),
      "blockIds": it.blockIds,
    })
  var blocksArr = newJArray()
  for b in sheet.blocks:
    blocksArr.add %*{
      "id": b.id,
      "label": b.label,
      "behavior": b.behavior,
      "layerType": b.layerType,
      "encounter": b.encounter,
      "terrain": b.terrain,
      "priority": b.priority,
      "background": b.background,
    }
    if b.palette != 0:
      blocksArr[^1]["palette"] = %b.palette
    blocksArr[^1]["bottomB64"] = %(encode(b.bottom))
    blocksArr[^1]["topB64"] = %(encode(b.top))
  sheetObj["blocks"] = blocksArr

  let file = %*{
    "format": ProjectFormat,
    "version": ProjectVersion,
    "name": name,
    "savedAt": isoNow(),
    "generator": "GBA Tileset Studio",
    "sourceFile": sourceFile,
    "ui": {
      "zoom": ui.zoom,
      "showGrid": ui.showGrid,
      "activeColor": ui.activeColor,
      "activeLayer": if ui.activeLayer == 1: "top" else: "bottom",
      "tool": case ui.tool
              of 1: "eraser"
              of 2: "picker"
              of 3: "fill"
              else: "pencil",
    },
    "sheet": sheetObj,
    "prefabs": newJArray(),
  }
  result = $file

# ------------------------------------------------------------------
# Parsing
# ------------------------------------------------------------------

proc parseGbaColor(raw: JsonNode, what: string): GbaColor =
  if raw.isNil or raw.kind != JObject: raiseProj(what & " is not a 5-bit GBA color.")
  let r = raw{"r"}
  let g = raw{"g"}
  let b = raw{"b"}
  if r.isNil or g.isNil or b.isNil or r.kind != JInt or g.kind != JInt or b.kind != JInt:
    raiseProj(what & " is not a 5-bit GBA color.")
  let ri = r.getInt(); let gi = g.getInt(); let bi = b.getInt()
  if ri < 0 or ri > 31 or gi < 0 or gi > 31 or bi < 0 or bi > 31:
    raiseProj(what & " is not a 5-bit GBA color.")
  result = GbaColor(r: ri, g: gi, b: bi)

proc parsePalette16(raw: JsonNode, what: string): seq[GbaColor] =
  if raw.isNil or raw.kind != JArray or raw.len != 16:
    raiseProj(what & " must have exactly 16 entries.")
  for i in 0 ..< raw.len:
    result.add parseGbaColor(raw[i], what & "[" & $i & "]")

proc parseGroupPalette(raw: JsonNode, what: string): seq[GbaColor] =
  ## Colour-GROUP palettes are EXACT and variable-length: 1..256 entries.
  if raw.isNil or raw.kind != JArray or raw.len < 1 or raw.len > 256:
    raiseProj(what & " must have 1-256 entries.")
  for i in 0 ..< raw.len:
    result.add parseGbaColor(raw[i], what & "[" & $i & "]")
  while result.len < 16:
    result.add TransparentColor

proc parseLayer(raw: JsonNode, what: string): seq[uint8] =
  result = blankLayer()
  if raw.isNil:
    raiseProj(what & " is missing (expected base64 or index array).")
  if raw.kind == JArray:
    if raw.len != LayerPixels:
      raiseProj(what & " must have " & $LayerPixels & " entries.")
    for i in 0 ..< raw.len:
      let v = raw[i]
      if v.kind == JInt:
        let n = v.getInt()
        result[i] = if n >= 0 and n <= 255: uint8(n) else: 0'u8
      else:
        result[i] = 0'u8
  elif raw.kind == JString:
    let decoded = decode(raw.getStr())
    if decoded.len != LayerPixels:
      raiseProj("Embedded layer data is " & $decoded.len &
        " bytes, expected " & $LayerPixels & ".")
    for i in 0 ..< LayerPixels:
      result[i] = uint8(decoded[i].ord)
  else:
    raiseProj(what & " is missing (expected base64 or index array).")

proc parseBlock(raw: JsonNode, index: int): Block =
  let o = if raw.isNil or raw.kind != JObject: newJObject() else: raw
  var b = newBlankBlock(index)
  let id = o{"id"}
  if not id.isNil and id.kind == JInt and id.getInt() >= 0:
    b.id = id.getInt()
  let label = o{"label"}
  if not label.isNil and label.kind == JString: b.label = label.getStr()
  let behavior = o{"behavior"}
  b.behavior = if not behavior.isNil and behavior.kind == JString and behavior.getStr().len > 0:
      behavior.getStr() else: "MB_NORMAL"
  let lt = o{"layerType"}
  if not lt.isNil and lt.kind == JInt and (lt.getInt() == 1 or lt.getInt() == 2):
    b.layerType = lt.getInt()
  b.encounter = (not o{"encounter"}.isNil) and o{"encounter"}.getBool()
  let terrain = o{"terrain"}
  if not terrain.isNil and terrain.kind == JInt and terrain.getInt() >= 0 and terrain.getInt() <= 7:
    b.terrain = terrain.getInt()
  b.priority = (not o{"priority"}.isNil) and o{"priority"}.getBool()
  b.background = (not o{"background"}.isNil) and o{"background"}.getBool()
  let palette = o{"palette"}
  if not palette.isNil and palette.kind == JInt and palette.getInt() >= 0 and palette.getInt() <= 255:
    b.palette = palette.getInt()
  b.bottom = parseLayer(if not o{"bottomB64"}.isNil: o{"bottomB64"} else: o{"bottom"},
                        "block " & $index & ".bottom")
  b.top = parseLayer(if not o{"topB64"}.isNil: o{"topB64"} else: o{"top"},
                     "block " & $index & ".top")
  result = b

proc parseGroups(raw: JsonNode): seq[ColorGroup] =
  if raw.isNil: return
  if raw.kind != JArray: raiseProj("sheet.groups must be an array.")
  if raw.len == 0: return
  for i in 0 ..< raw.len:
    let g = raw[i]
    let o = if g.isNil or g.kind != JObject: newJObject() else: g
    var group = ColorGroup(id: i)
    let id = o{"id"}
    if not id.isNil and id.kind == JInt and id.getInt() >= 0 and id.getInt() <= 255:
      group.id = id.getInt()
    let name = o{"name"}
    group.name = if not name.isNil and name.kind == JString and name.getStr().len > 0:
        name.getStr() else: "Palette " & $(i + 1)
    group.palette = parseGroupPalette(o{"palette"}, "groups[" & $i & "].palette")
    let ids = o{"blockIds"}
    if not ids.isNil and ids.kind == JArray:
      for v in ids:
        if v.kind == JInt and v.getInt() >= 0:
          group.blockIds.add v.getInt()
    result.add group

proc parseProject*(text: string): ParsedProject =
  ## Parse a .tilesetproj payload. Raises ProjectFileError with a
  ## UI-friendly message on structural problems.
  var root: JsonNode
  try:
    root = parseJson(text)
  except CatchableError:
    raiseProj("Project file is not valid JSON.")
  if root.isNil or root.kind != JObject:
    raiseProj("Project file is not valid JSON.")

  let format = root{"format"}
  if format.isNil or format.kind != JString or format.getStr() != ProjectFormat:
    let what = if not format.isNil and format.kind == JString: format.getStr() else: "unknown"
    raiseProj("Not a GBA Tileset Studio project (format: " & what & ").")
  let version = root{"version"}
  if version.isNil or version.kind != JInt or version.getInt() < 1 or version.getInt() > ProjectVersion:
    raiseProj("Unsupported project version: " &
      (if not version.isNil: $version else: "missing") & ".")

  let sheetRaw = root{"sheet"}
  if sheetRaw.isNil or sheetRaw.kind != JObject:
    raiseProj("Project file is missing the sheet.")
  let columns = sheetRaw{"columns"}
  let rows = sheetRaw{"rows"}
  let blocksRaw = sheetRaw{"blocks"}
  if columns.isNil or columns.kind != JInt or columns.getInt() <= 0 or
      rows.isNil or rows.kind != JInt or rows.getInt() <= 0 or
      blocksRaw.isNil or blocksRaw.kind != JArray:
    raiseProj("Project sheet has invalid geometry.")
  if blocksRaw.len != columns.getInt() * rows.getInt():
    raiseProj("Project sheet block count (" & $blocksRaw.len &
      ") does not match " & $columns.getInt() & "x" & $rows.getInt() & ".")

  var sheet = Tilesheet(columns: columns.getInt(), rows: rows.getInt())
  for i in 0 ..< blocksRaw.len:
    sheet.blocks.add parseBlock(blocksRaw[i], i)
  sheet.palette = parsePalette16(sheetRaw{"palette"}, "sheet.palette")
  sheet.groups = parseGroups(sheetRaw{"groups"})
  let sheetName = sheetRaw{"name"}
  let rootName = root{"name"}
  if not rootName.isNil and rootName.kind == JString and rootName.getStr().len > 0:
    result.name = rootName.getStr()
  elif not sheetName.isNil and sheetName.kind == JString and sheetName.getStr().len > 0:
    result.name = sheetName.getStr()
  else:
    result.name = "project"
  if not sheetName.isNil and sheetName.kind == JString and sheetName.getStr().len > 0:
    sheet.name = sheetName.getStr()
  else:
    sheet.name = result.name
  result.sheet = sheet

  # ui block (optional)
  result.ui = SerializedProjectUi(zoom: -1)
  let uiRaw = root{"ui"}
  if not uiRaw.isNil and uiRaw.kind == JObject:
    let zoom = uiRaw{"zoom"}
    let activeColor = uiRaw{"activeColor"}
    if not zoom.isNil and zoom.kind == JInt and not activeColor.isNil and activeColor.kind == JInt:
      let al = uiRaw{"activeLayer"}
      let t = uiRaw{"tool"}
      var activeLayerVal = 0
      if not al.isNil and al.kind == JString and al.getStr() == "top":
        activeLayerVal = 1
      var toolVal = 0
      if not t.isNil and t.kind == JString:
        case t.getStr()
        of "eraser": toolVal = 1
        of "picker": toolVal = 2
        of "fill": toolVal = 3
        else: discard
      result.ui = SerializedProjectUi(
        zoom: max(1, min(8, zoom.getInt())),
        showGrid: uiRaw{"showGrid"}.isNil or
                 (uiRaw{"showGrid"}.kind == JBool and uiRaw{"showGrid"}.getBool()),
        activeColor: max(0, min(15, activeColor.getInt())),
        activeLayer: activeLayerVal,
        tool: toolVal,
      )

  let src = root{"sourceFile"}
  if not src.isNil and src.kind == JString: result.sourceFile = src.getStr()
  let savedAt = root{"savedAt"}
  if not savedAt.isNil and savedAt.kind == JString: result.savedAt = savedAt.getStr()

proc saveProjectFile*(path, name: string, sheet: Tilesheet,
                      ui: SerializedProjectUi, sourceFile = "") =
  ## Convenience: serialize + write to disk.
  let payload = serializeProject(name, sheet, ui, sourceFile)
  var f: File
  if not f.open(path, fmWrite):
    raiseProj("cannot write " & path)
  try:
    f.write(payload)
  finally:
    f.close()

proc loadProjectFile*(path: string): ParsedProject =
  var f: File
  if not f.open(path):
    raiseProj("cannot open " & path)
  try:
    result = parseProject(f.readAll())
  finally:
    f.close()
