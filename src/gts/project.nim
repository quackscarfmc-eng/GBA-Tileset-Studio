## .tilesetproj — GBA Tileset Studio project files (Nim port of
## `src/lib/gba/project.ts`). JSON container with EMBEDDED BINARY tile data:
## every block layer (256 palette indices) is stored base64-encoded
## (`bottomB64`/`topB64`). The parser also accepts plain `bottom`/`top`
## arrays for forward compatibility and hand-edited files. Format and field
## order match the TypeScript engine so files round-trip between the web app
## and this native port.
##
## v2 additions (this port): an OPTIONAL root `subTilesets` array (GBA-sized
## carved tilesets, see gts/subtilesets.nim) and primary palettes longer
## than 16 entries (raw / unindexed imports). Both are additive — files
## without them parse exactly as before, and the web app ignores the extra
## key, so project interchange is unaffected.
import std/[json, base64, times, strutils, sequtils]
import types, color, sheet, prefabs, subtilesets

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
    prefabs*: seq[Prefab]   ## embedded prefab library (preserved verbatim)
    subTilesets*: seq[SubTileset] ## carved GBA-sized tilesets (optional key)

proc raiseProj(msg: string) {.noinline.} =
  raise newException(ProjectFileError, msg)

proc isoNow*(): string =
  ## JS `new Date().toISOString()` equivalent (UTC, milliseconds).
  now().utc.format("yyyy-MM-dd'T'HH:mm:ss'.'fff'Z'")

# ------------------------------------------------------------------
# Serialization
# ------------------------------------------------------------------

proc serializeProject*(name: string, sheet: Tilesheet, ui: SerializedProjectUi,
                       sourceFile: string, prefabs: seq[Prefab] = @[],
                       subTilesets: seq[SubTileset] = @[]): string =
  ## Write the whole editable state (sheet + groups + ui + provenance + the
  ## embedded prefab library + sub-tilesets) as a versioned JSON project.
  ## Layer indices are packed VERBATIM (0..255); prefab entries round-trip
  ## exactly as given so a web-app project keeps its library through a save
  ## in this port. `subTilesets` is omitted entirely when empty so projects
  ## without them stay byte-identical to the web-app format.
  var file = newJObject()
  file["format"] = %ProjectFormat
  file["version"] = %ProjectVersion
  file["name"] = %name
  file["savedAt"] = %isoNow()
  file["generator"] = %"GBA Tileset Studio"
  file["sourceFile"] = %sourceFile
  file["ui"] = %*{
    "zoom": ui.zoom,
    "showGrid": ui.showGrid,
    "activeColor": ui.activeColor,
    "activeLayer": if ui.activeLayer == 1: "top" else: "bottom",
    "tool": case ui.tool
            of 1: "eraser"
            of 2: "picker"
            of 3: "fill"
            else: "pencil",
  }
  file["sheet"] = sheetToJson(sheet)
  file["prefabs"] = %(prefabs.mapIt(prefabToJson(it)))
  if subTilesets.len > 0:
    file["subTilesets"] = %(subTilesets.mapIt(subTilesetToJson(it)))
  result = $file

# ------------------------------------------------------------------
# Parsing
# ------------------------------------------------------------------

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

  try:
    result.sheet = sheetFromJson(root{"sheet"}, "sheet")
  except ValueError as e:
    raiseProj(e.msg)

  let sheetName = root{"sheet"}{"name"}
  let rootName = root{"name"}
  if not rootName.isNil and rootName.kind == JString and rootName.getStr().len > 0:
    result.name = rootName.getStr()
  elif not sheetName.isNil and sheetName.kind == JString and sheetName.getStr().len > 0:
    result.name = sheetName.getStr()
  else:
    result.name = "project"
  if result.sheet.name.len == 0:
    result.sheet.name = result.name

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
  result.prefabs = parsePrefabs(root{"prefabs"})
  try:
    result.subTilesets = parseSubTilesets(root{"subTilesets"})
  except ValueError as e:
    raiseProj("Project subTilesets are invalid: " & e.msg)

proc saveProjectFile*(path, name: string, sheet: Tilesheet,
                      ui: SerializedProjectUi, sourceFile = "",
                      prefabs: seq[Prefab] = @[],
                      subTilesets: seq[SubTileset] = @[]) =
  ## Convenience: serialize + write to disk.
  let payload = serializeProject(name, sheet, ui, sourceFile, prefabs,
                                 subTilesets)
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
