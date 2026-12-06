## Headless conversion verb (`gba-tileset-studio convert input -o out.zip`)
## for build pipelines: PNG / .tilesetproj project / Porymap ZIP (or tileset
## folder) in, options-aware Porymap ZIP out — through the SAME import
## pipeline and exporter the GUI uses, so CLI and GUI can never drift apart
## (P2-6). Pure engine code, no raylib; prints a one-line summary.
import std/[os, strutils]
import types, sheet, importer, project, exporter, importzip, prefabs, rescale, grouping

type
  ConvertOptions* = object
    output*: string          ## -o / --output ("" -> input basename + .zip)
    removeEmpty*: bool       ## drop fully-transparent metatiles after import
    sourceTile*: int         ## PNG: source grid (0 = auto-detect, 16 = native)
    resample*: ResizeMethod  ## PNG: area | nearest | auto
    grouped*: bool           ## PNG: exact colour-group indexing (lossless)
    groupThreshold*: float64 ## grouped: dE00 merge threshold
    noIndex*: bool           ## PNG: raw import — don't index colours for now
    groupSplit*: bool        ## export: colour groups as separate tilesets
    includePrefabs*: bool    ## export: root prefabs.json

proc defaultConvertOptions*(): ConvertOptions =
  result.resample = rmAuto
  result.groupThreshold = DefaultGroupingThreshold
  result.sourceTile = 16

proc detectInputKind*(path: string): tuple[kind: char, err: string] =
  ## 'p' = PNG, 'j' = .tilesetproj project, 'z' = ZIP / tileset folder.
  if not fileExists(path) and not dirExists(path):
    return ('?', "input not found: " & path)
  if dirExists(path):
    return ('z', "")
  case path.splitFile().ext.toLowerAscii()
  of ".png": ('p', "")
  of ".tilesetproj", ".json": ('j', "")
  of ".zip": ('z', "")
  else: ('?', "unsupported input type (want .png, .tilesetproj or .zip): " & path)

proc convertPath*(input: string, opts: ConvertOptions):
    tuple[ok: bool, summary: string, err: string] =
  ## Convert `input` to a Porymap ZIP at `opts.output`. Returns a one-line
  ## summary on success (also the exit message for the CLI verb).
  let (kind, kerr) = detectInputKind(input)
  if kerr.len > 0: return (false, "", kerr)
  if opts.output.len == 0:
    return (false, "", "no output path (pass -o <file.zip>)")
  var sheet: Tilesheet
  var prefabs: seq[Prefab] = @[]
  var groupNote = ""
  try:
    case kind
    of 'p':
      let outcome =
        if opts.grouped:
          importPngFileGroupedStaged(input, opts.removeEmpty, nil,
                                     opts.sourceTile, opts.resample,
                                     opts.groupThreshold)
        elif opts.noIndex:
          importPngFileRawStaged(input, opts.removeEmpty, nil,
                                 opts.sourceTile, opts.resample)
        else:
          importPngFileStaged(input, opts.removeEmpty, nil,
                              opts.sourceTile, opts.resample)
      sheet = outcome.sheet
      if outcome.raw:
        groupNote = ", raw/unindexed (" & $outcome.uniqueColors & " colours" &
          (if outcome.approxPixels > 0:
             ", " & $outcome.approxPixels & " px shifted" else: ", lossless") & ")"
      elif outcome.groups > 1:
        groupNote = ", " & $outcome.groups & " colour groups"
        if outcome.hiColorGroups > 0:
          groupNote.add " (" & $outcome.hiColorGroups & " hi-colour)"
      if opts.includePrefabs:
        prefabs = loadPrefabLibrary(prefabLibraryPath())
    of 'j':
      let parsed = loadProjectFile(input)
      sheet = parsed.sheet
      prefabs = parsed.prefabs   # embedded library rides the project
    of 'z':
      let imported = parsePorymapZipFile(input)
      sheet = imported.sheet
      if opts.includePrefabs:
        prefabs = loadPrefabLibrary(prefabLibraryPath())
    else:
      return (false, "", "unsupported input")
    if sheet.blocks.len == 0:
      return (false, "", "input has no metatiles")
    var exOpts = PorymapExportOptions(groupSplit: opts.groupSplit)
    if opts.includePrefabs and prefabs.len > 0:
      exOpts.prefabs = prefabs
    let res = buildPorymapZip(sheet.name, sheet, exOpts)
    writeFile(opts.output, res.zipBytes)
    var s = input & " -> " & opts.output & ": " &
      $sheet.blocks.len & " metatiles"
    if res.groups > 1:
      s.add ", " & $res.groups & " colour-group tileset folders"
    elif res.segments > 1:
      s.add ", " & $res.segments & " segments"
    s.add groupNote
    if not res.lossless:
      s.add " (lossy)"
    if res.warnings.len > 0:
      s.add ", " & $res.warnings.len & " warning" &
        (if res.warnings.len == 1: "" else: "s")
    (true, s, "")
  except CatchableError as e:
    (false, "", e.msg)
