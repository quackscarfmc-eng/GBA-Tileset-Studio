## GBA Tileset Studio — native desktop application (raylib UI).
## State + frame loop + all views: header, tools/palette panel, tilesheet
## view, pixel editor, metatile properties, settings view, status bar,
## modals and toasts.
import std/[os, strutils, unicode, sequtils, options, tables, json]
import std/algorithm except fill   # algorithm.fill would shadow ToolKind.fill
import std/atomics  # Thread/Channel come from system with --threads:on
import raylib, theme, widgets, filedlg, settings
import gts/[types, color, behaviors, sheet, project, exporter, importer,
             prefabs, importzip, rescale, grouping, subtilesets, smartdetect]
import gts/[image]

# Single source of truth for the version string (main.nim re-exports it;
# header + settings page read it).
const AppVersion* = "2.4.0"

# group chip colours (mirrors the web app's GROUP_CHIP_COLORS)
const GroupChipColors = [
  "#10b981", "#f59e0b", "#f43f5e", "#06b6d4", "#f97316", "#14b8a6",
  "#d946ef", "#84cc16", "#047857", "#b45309", "#be123c", "#0e7490",
  "#c2410c", "#0f766e", "#a21caf", "#4d7c0f",
]

proc groupChipColor*(index: int): Color =
  let hex = GroupChipColors[((index mod GroupChipColors.len) +
                            GroupChipColors.len) mod GroupChipColors.len]
  var r, g, b: int
  try:
    r = parseHexInt(hex[1..2])
    g = parseHexInt(hex[3..4])
    b = parseHexInt(hex[5..6])
  except ValueError:
    r = 16; g = 185; b = 129
  color(uint8 r, uint8 g, uint8 b, 255)

type
  Toast = object
    msg: string
    born: float64
    bad: bool

  MainView = enum
    mvEditor     # tilesheet + pixel editor (the working view)
    mvSettings   # theme / UI-scale settings page

  ModalKind = enum
    mkNone
    mkImportOpts
    mkExportOpts
    mkExportSummary
    mkMessage
    mkConfirmRestore
    mkColorEditor
    mkBehaviorPicker
    mkGroups
    mkConfirmDeletePrefab
    mkSubTilesets

  ImportMode* {.pure.} = enum
    imIndex = 0    ## one 16-colour GBA palette (classic quantized import)
    imGrouped = 1  ## exact colour-group indexing (lossless when feasible)
    imRaw = 2      ## don't index the colours for now (verbatim palette)

  ImportJobKind* {.pure.} = enum
    ijkPng    ## PNG tilesheet -> quantize + slice
    ijkZip    ## Porymap ZIP / tileset folder -> full project restore

  ImportMsg = object
    ok: bool
    err: string
    case kind: ImportJobKind
    of ijkPng:
      outcome: ImportOutcome
    of ijkZip:
      imported: ImportedProject

  ImportJobState = object
    ## Field of App (a ref object: its heap address is stable, so the worker
    ## can hold a ptr to this state). The thread entry takes a `ptr` — ref
    ## params don't match Nim's thread proc signature under ORC.
    kind: ImportJobKind
    path: string
    removeEmpty: bool
    sourceTile: int                ## 0 = auto-detect, 16 = native
    mode: ImportMode               ## PNG: indexed / grouped / raw
    groupThreshold: float64        ## dE00 merge threshold for grouped imports
    thread: Thread[ptr ImportJobState]
    chan: Channel[ImportMsg]
    stage: Atomic[int32]         # ImportStage ordinal while running
    pct: Atomic[int32]           # quantize progress % (0..100), 0 = n/a
    cancelled: bool              # abandon the result when it lands
    running: bool

  GroupsMsg = object
    ## The analysis result travels as JSON, not as an object graph: holding
    ## worker-allocated ORC objects on the main thread until exit corrupts
    ## Nim's allocator free lists (verified: SIGSEGV in rawDealloc at
    ## teardown, fixed by `-d:useMalloc`). A string payload + main-thread
    ## re-parse keeps every long-lived allocation on the main thread — the
    ## same discipline the web app gets from structured-clone postMessage.
    ok: bool
    err: string
    json: string

  GroupsJobState = object
    ## Worker for the Groups dialog's preview (computeSheetGroups runs on a
    ## background thread like the TS web worker; the slider stays live).
    sheet: Tilesheet             # snapshot copy the worker clusters
    threshold: float64
    token: int                  # stale-run guard (result with an old token is dropped)
    thread: Thread[ptr GroupsJobState]
    chan: Channel[GroupsMsg]
    running: bool

  App = ref object
    ctx: WidgetCtx
    sheet: Tilesheet
    projectName: string
    sourceFile: string
    # project-embedded prefab library (rides project save/open; the global
    # library below is app-level and merges these by id on open)
    prefabs: seq[Prefab]
    prefabLibrary: seq[Prefab]
    prefabLibDirty: bool
    # threaded import (P1-3): the engine is pure, so decode/quantize/slice
    # run off the main thread; textures upload only after the job joins
    importJob: ImportJobState
    # groups dialog (P3-1): preview-then-apply on a worker thread
    groupsJob: GroupsJobState
    groupsThreshold: int           # slider 2..40 (dE00), default 12
    groupsPreview: seq[ColorGroup] # latest worker result (dialog preview)
    groupsReport: GroupingReport
    groupsNames: seq[string]       # rename buffers, parallel to groupsPreview
    groupsHavePreview: bool
    groupsLogOpen: bool
    groupsGridScroll: int         # preview grid scroll offsets (modal-local)
    groupsListScroll: int
    groupsPendingThreshold: int    # -1 none; relaunch when the worker frees
    showGroupChips: bool           # sheet view: overlay group chips
    # P3-2 prefab capture (import dialog) + library dock
    importSelC0: int               # selection rect in SOURCE-CELL units
    importSelR0: int               # (-1 = no selection)
    importSelC1: int
    importSelR1: int
    importSelecting: bool          # left-drag is drawing the rect
    importPrefabName: string       # capture name field
    importStampIds: seq[string]    # prefab ids to stamp after import
    prefabRenameIdx: int           # dock inline rename (-1 = none)
    prefabRenameBuf: string
    pendingDeletePrefab: int       # dock delete confirmation (-1 = none)
    prefabPreviews: seq[tuple[id: string, tex: Texture, w, h: int]]
    # v2.1 GBA sub-tilesets: manual selections copied out of the big sheet
    subTilesets: seq[SubTileset]   # no limit on how many
    subSel: seq[bool]              # builder selection, parallel to sheet.blocks
    subSelCount: int
    subPatchRef: CountTable[string]  # patch key -> selected-block refcount
    subSubtiles: int               # keys with ref > 0 (live budget)
    subSlotRef: CountTable[int]      # palette slot -> selected-block refcount
    subPalettes: int               # slots with ref > 0 (live budget)
    subHiColorSlots: seq[int]      # slots whose palette exceeds 15 opaque
    subDragCell: int               # drag-paint origin cell (-1 = none)
    subDragTarget: bool            # state the drag paints in
    subScroll: int                 # builder grid scroll (vertical)
    subScrollX: int                # builder grid scroll (horizontal, wide sheets)
    subListScroll: int             # sub-tileset list scroll
    subNameBuf: string             # new-sub name field
    subRenameIdx: int              # inline rename (-1 = none)
    subRenameBuf: string
    subPreviews: seq[tuple[id: string, tex: Texture, w, h: int]]
    # selection / clipboard
    selectedBlock: int
    selAnchor: int              # -1 = single selection, else rect anchor
    selActive: int              # rect end (current shift target)
    clipboard: Clipboard
    # history
    past: seq[Tilesheet]
    future: seq[Tilesheet]
    # editor state
    activeColor: int
    activeLayer: BlockLayerKind
    tool: ToolKind
    transparentMode: TransparentMode
    showGrid: bool
    zoomIdx: int                # index into ZoomLevels
    editorZoom: int             # px per pixel
    dirty: bool                 # changed since last AUTOSAVE (throttles writes)
    unsaved: bool               # changed since last explicit save (header dot)
    lastAutosaveAt: float64
    # textures
    sheetTex: Texture
    sheetTexW: int
    sheetTexH: int
    sheetTexData: string
    sheetTexValid: bool
    editTex: Texture
    editTexValid: bool
    editTexData: string
    # view scroll
    scrollX, scrollY: int
    # toasts / modal
    toasts: seq[Toast]
    modal: ModalKind
    modalTitle: string
    modalMsg: string
    modalErr: bool
    pendingImportPath: string
    pendingRemoveEmpty: bool
    pendingGroupSplit: bool
    pendingPrefabsJson: bool
    # import preview (P2-3): decoded source image + zoom/pan + grid choice
    importPreviewData: string      # RGBA bytes ("" = no preview)
    importPreviewW: int
    importPreviewH: int
    importPreviewTex: Texture
    importPreviewTexValid: bool
    importPreviewTexW: int
    importPreviewTexH: int
    importPreviewErr: string
    importZoom: float32            # 0 = fit-to-view
    importPanX: int
    importPanY: int
    importDragLastX: int           # -1 = not panning
    importDragLastY: int
    importDetectedTile: int        # 0 = nothing stood out
    importTileChoice: int          # 0 smart/auto, 1 native 16, 2..: 8/24/32/48/64, last: custom
    importSmart: SmartGrid         # v2.2 smart tile-indexer result for the preview
    importCustomBuf: string        # custom tile-size text field buffer
    importCustomTile: int          # parsed custom tile size (4..128)
    importMode: ImportMode         # indexing choice (v2.1)
    importGroupThreshold: int      # dE00 threshold for grouped imports
    importUniqueColors: int        # distinct 15-bit opaque colours (preview)
    importTransparentPx: int       # transparent pixels (preview)
    importSubtileEstimate: int     # unique-subtile upper bound (-1 unknown)
    importOpenBuilder: bool        # open the sub-tileset builder after import
    # P2-4 editor conveniences
    paletteUsageCache: seq[int]    # pixels per palette index (stats)
    paletteUsageDirty: bool
    recentFiles: seq[string]
    metatileFilter: string         # sheet-view filter (label/behavior match)
    filterFocus: bool
    editorPanX: int                # pixel-editor pan when zoomed past fit
    editorPanY: int
    strokeStartX: int              # shift-constrained strokes anchor
    strokeStartY: int
    editorDragLastX: int           # pixel-editor pan anchor (middle drag)
    editorDragLastY: int
    exportSummaryLines: seq[string]
    colorEditIndex: int
    colorEditOrig: GbaColor
    colorEditR, colorEditG, colorEditB: int
    behaviorFilter: string
    behaviorScroll: int
    statsCache: seq[string]
    statsDirty: bool
    ghostInactive: bool
    strokeActive: bool
    lastFrameDir: string
    frameCount: int
    # view + settings
    view: MainView
    settings: Settings
    # pane sizes (BASE px at 1.0 scale; 0 = follow the theme default).
    # Stored unscaled so a saved layout rescales together with the UI scale.
    leftBase: int
    rightBase: int
    editBase: int
    splitDrag: int              # -1 none / 0 left / 1 right / 2 editor height
    splitMoved: bool            # pane size changed since the drag started
    # panel scroll (left/right panels overflow at large UI scales or on
    # short windows — their content becomes scrollable then)
    leftScroll: int
    rightScroll: int
    leftContentH: int
    rightContentH: int
    # settings page scroll (same mechanism; content grows with UI scale)
    setScroll: int
    setContentH: int

const ZoomLevels = [16, 24, 32, 48, 64, 96, 128]

# --- GUI smoke-test hooks (used by --screenshot / build.sh --smoke) ---
var
  gScreenshotPath* = ""      # set -> TakeScreenshot(path) then exit
  gScreenshotFrame* = 30     # frame index to capture
  gStartInSettings* = false  # open on the settings page (smoke tests)
  gImportFileOnStart* = ""   # open the import modal with this file (smoke)
  gHoverX* = -1              # park the mouse here every frame (smoke tests;
  gHoverY* = -1              # used to capture tooltip/hover rendering)

type
  ScriptStep = object
    frame: int
    kind: char          # 'm' move, 'd' press, 'u' release, 'k' key, 'w' wheel
    x, y: int           # move target / wheel amount*100 / key code

var gScript*: seq[ScriptStep] = @[]   # --script "f m x,y|f d|f u|f k <code>"
var gScriptHeld = false               # synthetic left button held

proc parseScript*(spec: string): seq[ScriptStep] =
  ## "30 m 40,305|32 d|40 u|45 k 71" -> steps. Tolerant of extra spaces.
  for part in spec.split('|'):
    let p = part.strip()
    if p.len == 0: continue
    var it = ScriptStep(frame: -1, kind: '?')
    var rest = ""
    # format: <frame> <kind> [args]
    var sp = p.split(' ', maxsplit = 2)
    if sp.len < 2: continue
    try: it.frame = parseInt(sp[0])
    except ValueError: continue
    it.kind = sp[1][0]
    if sp.len >= 3: rest = sp[2].strip()
    case it.kind
    of 'm':
      let xy = rest.split(',')
      if xy.len == 2:
        try:
          it.x = parseInt(xy[0]); it.y = parseInt(xy[1])
        except ValueError: continue
      else: continue
    of 'd', 'u':
      discard
    of 'k':
      try: it.x = parseInt(rest)
      except ValueError: continue
    of 'w':
      try: it.x = parseInt(rest)
      except ValueError: continue
    else: continue
    result.add it
  result.sort(proc(a, b: ScriptStep): int = cmp(a.frame, b.frame))

proc newApp(): App =
  result = App(
    sheet: Tilesheet(name: "", columns: BlockColumns, rows: 1,
                     palette: newSeqWith(16, TransparentColor)),
    settings: defaultSettings(),
    selectedBlock: 0,
    selAnchor: -1,
    activeColor: 1,
    activeLayer: bottom,
    tool: pencil,
    transparentMode: checker,
    showGrid: true,
    zoomIdx: 4,                  # 64px blocks (4x)
    editorZoom: 14,
    sheetTexW: -1,
    sheetTexH: -1,
    leftBase: 0,
    rightBase: 0,
    editBase: 0,
    splitDrag: -1,
    groupsThreshold: 12,         # DEFAULT_GROUPING_THRESHOLD (dE00)
    groupsPendingThreshold: -1,
  )

# ------------------------------------------------------------------
# history
# ------------------------------------------------------------------

proc pushHistory(app: App) =
  app.past.add app.sheet
  if app.past.len > 50:
    app.past.delete(0..0)
  app.future.setLen(0)
  app.dirty = true
  app.unsaved = true
  app.statsDirty = true

proc undo(app: App) =
  if app.past.len == 0: return
  app.future.add app.sheet
  app.sheet = app.past.pop()
  app.selectedBlock = min(app.selectedBlock, max(0, app.sheet.blocks.len - 1))
  app.selAnchor = -1
  app.sheetTexValid = false
  app.statsDirty = true

proc redo(app: App) =
  if app.future.len == 0: return
  app.past.add app.sheet
  app.sheet = app.future.pop()
  app.selectedBlock = min(app.selectedBlock, max(0, app.sheet.blocks.len - 1))
  app.selAnchor = -1
  app.sheetTexValid = false
  app.statsDirty = true

proc selectionIndices(app: App): seq[int] =
  if app.sheet.blocks.len == 0: return
  if app.selAnchor >= 0:
    let c = app.sheet.columns
    let r1 = min(app.selAnchor, app.selActive) div c
    let r2 = max(app.selAnchor, app.selActive) div c
    let c1 = min(app.selAnchor, app.selActive) mod c
    let c2 = max(app.selAnchor, app.selActive) mod c
    for r in r1 .. r2:
      for cc in c1 .. c2:
        let idx = r * c + cc
        if idx < app.sheet.blocks.len: result.add idx
  else:
    if app.selectedBlock in 0 ..< app.sheet.blocks.len:
      result.add app.selectedBlock

# ------------------------------------------------------------------
# textures
# ------------------------------------------------------------------

proc buildSheetTexture(app: App) =
  let w = max(1, app.sheet.columns * BlockPx)
  let h = max(1, app.sheet.rows * BlockPx)
  if app.sheetTexW != w or app.sheetTexH != h or not app.sheetTexValid:
    if app.sheetTexW > 0:
      UnloadTexture(app.sheetTex)
    let img = GenImageColor(w.cint, h.cint, color(0, 0, 0, 0))
    app.sheetTex = LoadTextureFromImage(img)
    UnloadImage(img)
    SetTextureFilter(app.sheetTex, TextFilterPoint)
    app.sheetTexW = w
    app.sheetTexH = h
  var data = newString(w * h * 4)
  # defensive: a block beyond columns*rows (stale rows on a narrow sheet)
  # must never write past the texture — the engine keeps the invariant, but
  # the texture builder degrades gracefully instead of crashing
  for bi in 0 ..< min(app.sheet.blocks.len, app.sheet.columns * app.sheet.rows):
    let blk = app.sheet.blocks[bi]
    let bx = (bi mod app.sheet.columns) * BlockPx
    let by = (bi div app.sheet.columns) * BlockPx
    let pal = effectivePalette(app.sheet, blk)
    for y in 0 ..< BlockPx:
      for x in 0 ..< BlockPx:
        let i = y * BlockPx + x
        var idx = int(blk.bottom[i])
        let t = int(blk.top[i])
        if t != 0: idx = t
        let o = ((by + y) * w + (bx + x)) * 4
        if idx == 0:
          if app.transparentMode == magenta:
            data[o] = char(255); data[o + 1] = char(0)
            data[o + 2] = char(255); data[o + 3] = char(255)
          else:
            let checker = ((bx + x) div 4 + (by + y) div 4) mod 2 == 0
            let c = if checker: CheckerDark else: CheckerLight
            data[o] = char(c.r); data[o + 1] = char(c.g)
            data[o + 2] = char(c.b); data[o + 3] = char(255)
        else:
          let c = if idx < pal.len: pal[idx] else: pal[0]
          let (r, g, b) = gbaToRgb8(c)
          data[o] = char(uint8(r)); data[o + 1] = char(uint8(g))
          data[o + 2] = char(uint8(b)); data[o + 3] = char(255)
  app.sheetTexData = data
  UpdateTexture(app.sheetTex, addr app.sheetTexData[0])
  app.sheetTexValid = true
  app.statsDirty = true

proc buildEditorTexture(app: App) =
  if not app.editTexValid:
    let img = GenImageColor(BlockPx.cint, BlockPx.cint, color(0, 0, 0, 0))
    app.editTex = LoadTextureFromImage(img)
    UnloadImage(img)
    SetTextureFilter(app.editTex, TextFilterPoint)
    app.editTexValid = true
  var data = newString(LayerPixels * 4)
  if app.selectedBlock in 0 ..< app.sheet.blocks.len:
    let blk = app.sheet.blocks[app.selectedBlock]
    let pal = effectivePalette(app.sheet, blk)
    let active = if app.activeLayer == bottom: blk.bottom else: blk.top
    let inactive = if app.activeLayer == bottom: blk.top else: blk.bottom
    let ghostAlpha: uint8 = if app.ghostInactive: 90 else: 0
    for y in 0 ..< BlockPx:
      for x in 0 ..< BlockPx:
        let i = y * BlockPx + x
        var idx = int(inactive[i])
        var alpha = ghostAlpha
        if int(active[i]) != 0:
          idx = int(active[i])
          alpha = 255
        let o = (y * BlockPx + x) * 4
        if idx == 0:
          if app.transparentMode == magenta:
            data[o] = char(255); data[o + 1] = char(0)
            data[o + 2] = char(255); data[o + 3] = char(255)
          else:
            let checker = (x div 2 + y div 2) mod 2 == 0
            let c = if checker: CheckerDark else: CheckerLight
            data[o] = char(c.r); data[o + 1] = char(c.g)
            data[o + 2] = char(c.b); data[o + 3] = char(255)
        else:
          let c = if idx < pal.len: pal[idx] else: pal[0]
          let (r, g, b) = gbaToRgb8(c)
          data[o] = char(uint8(r)); data[o + 1] = char(uint8(g))
          data[o + 2] = char(uint8(b)); data[o + 3] = char(alpha)
  app.editTexData = data
  UpdateTexture(app.editTex, addr app.editTexData[0])

# ------------------------------------------------------------------
# actions
# ------------------------------------------------------------------

proc toast(app: App, msg: string, bad = false) =
  app.toasts.add Toast(msg: msg, born: GetTime(), bad: bad)
  if app.toasts.len > 5: app.toasts.delete(0..0)

proc autosavePath(): string =
  getHomeDir() / ".local" / "share" / "gba-tileset-studio" / "autosave.tilesetproj"

proc writeAutosave(app: App) =
  if app.sheet.blocks.len == 0: return
  try:
    createDir(getHomeDir() / ".local" / "share" / "gba-tileset-studio")
    let ui = SerializedProjectUi(zoom: ZoomLevels[app.zoomIdx] div 16,
                                 showGrid: app.showGrid,
                                 activeColor: app.activeColor,
                                 activeLayer: ord(app.activeLayer),
                                 tool: ord(app.tool))
    saveProjectFile(autosavePath(), app.projectName, app.sheet, ui, app.sourceFile,
                    app.prefabs, app.subTilesets)
  except CatchableError:
    discard

proc loadSheetInto(app: App, sheet: Tilesheet, name, source: string, resetHistory: bool) =
  if resetHistory:
    app.past.setLen(0)
    app.future.setLen(0)
  else:
    app.pushHistory()
  app.sheet = sheet
  app.projectName = name
  app.sourceFile = source
  app.selectedBlock = 0
  app.selAnchor = -1
  app.unsaved = not resetHistory
  app.sheetTexValid = false
  app.statsDirty = true

# ------------------------------------------------------------------
# threaded import job (worker runs the pure engine; main thread uploads)
# ------------------------------------------------------------------

proc importThreadMain(job: ptr ImportJobState) {.thread.} =
  ## Worker: runs the pure engine off the main thread; posts one result
  ## message. All raylib work (textures, toasts) happens after the join.
  var msg: ImportMsg
  case job.kind
  of ijkPng:
    try:
      let stageCb = proc(st: ImportStage) {.gcsafe.} =
        job.stage.store(int32(ord(st)))
      let pctCb = proc(done, total: int) {.gcsafe.} =
        if total > 0:
          job.pct.store(int32(done * 100 div total))
      let outcome =
        case job.mode
        of imGrouped:
          importPngFileGroupedStaged(job.path, job.removeEmpty, stageCb,
                                     job.sourceTile, rmAuto, job.groupThreshold)
        of imRaw:
          importPngFileRawStaged(job.path, job.removeEmpty, stageCb,
                                 job.sourceTile, rmAuto, pctCb)
        else:
          importPngFileStaged(job.path, job.removeEmpty, stageCb,
                              job.sourceTile, rmAuto, pctCb)
      msg = ImportMsg(kind: ijkPng, ok: true, outcome: outcome)
    except CatchableError as e:
      msg = ImportMsg(kind: ijkPng, ok: false, err: e.msg)
  of ijkZip:
    try:
      let imported = parsePorymapZipFile(job.path)
      msg = ImportMsg(kind: ijkZip, ok: true, imported: imported)
    except CatchableError as e:
      msg = ImportMsg(kind: ijkZip, ok: false, err: e.msg)
  job.chan.send(msg)

const ImportTileChoices = [0, 16, 8, 24, 32, 48, 64, -1]
const ImportTileCustomIdx = 7          # the "Custom\u2026" entry
const ImportTileMinCustom = 4
const ImportTileMaxCustom = 128

proc parseCustomTile(buf: string): int =
  ## Custom tile-size field -> clamped px value (empty/invalid = native 16).
  if buf.len == 0: return BlockPx
  try:
    let v = parseInt(buf)
    return max(ImportTileMinCustom, min(ImportTileMaxCustom, v))
  except ValueError:
    return BlockPx

proc importSourceTile(app: App): int =
  ## Selected source-grid size for the pending PNG import: 0 = smart
  ## auto-detect, -1 sentinel maps to the parsed custom size, otherwise a
  ## fixed candidate.
  if app.importTileChoice in 0 ..< ImportTileChoices.len:
    let v = ImportTileChoices[app.importTileChoice]
    if v == -1: return parseCustomTile(app.importCustomBuf)
    return v
  else:
    16

proc importEffectiveTile*(app: App): int =
  ## The source grid the import will ACTUALLY use: the explicit choice, or
  ## (smart auto) the detected tile size, falling back to native 16.
  let t = app.importSourceTile()
  if t >= ImportTileMinCustom: t
  elif app.importSmart.found and app.importSmart.tileX >= 8:
    app.importSmart.tileX
  elif app.importDetectedTile >= 8: app.importDetectedTile
  else: BlockPx

func divFloor(a, b: int): int =
  ## floor(a / b) for ints. Nim's `div` truncates toward zero, which maps
  ## a click 3 px left of the grid origin onto cell 0; floor keeps the
  ## margin strictly outside the first cell.
  let q = a div b
  if (a mod b != 0) and ((a < 0) != (b < 0)): q - 1 else: q

proc importGridGeom*(app: App): SmartGrid =
  ## The grid geometry EVERYTHING in the import dialog must agree on: the
  ## preview overlay drawing, the cell hit-testing, the selection rectangle
  ## and the prefab capture — because it is the geometry the import worker
  ## slices with. A manual tile choice (or a trivial detection) is a plain
  ## grid at the origin; smart auto with a non-trivial detection carries the
  ## detected origin offsets and full pitch (tile + separator gap).
  let t = app.importEffectiveTile()
  result = SmartGrid(found: true, tileX: t, tileY: t, pitchX: t, pitchY: t)
  if app.importTileChoice == 0 and app.importSmart.found:
    let g = app.importSmart
    if g.pitchX != g.tileX or g.pitchY != g.tileY or
       g.offX != 0 or g.offY != 0:
      result = g

proc gridCellCount*(imgW, imgH: int, g: SmartGrid): tuple[cols, rows: int] =
  ## How many tiles fit on grid `g` (origin + pitch) inside a WxH image.
  result.cols = if imgW > g.offX: ceilDiv(imgW - g.offX, g.pitchX) else: 0
  result.rows = if imgH > g.offY: ceilDiv(imgH - g.offY, g.pitchY) else: 0

proc loadImportPreview*(app: App) =
  ## Decode the pending PNG once (fast) so the modal can preview it and the
  ## grid detection can run before the worker starts. Quantization stays on
  ## the worker thread. Also runs the v2.1 pre-import analysis: distinct
  ## 15-bit colours (drives the indexing-quality warning) and the unique-
  ## subtile upper bound (drives the GBA-limits prompt).
  app.importPreviewData = ""
  app.importPreviewErr = ""
  app.importPreviewTexValid = false
  app.importZoom = 0'f32
  app.importPanX = 0
  app.importPanY = 0
  app.importDragLastX = -1
  app.importDetectedTile = 0
  app.importSmart = SmartGrid()
  app.importCustomBuf = ""
  app.importCustomTile = BlockPx
  app.importUniqueColors = 0
  app.importTransparentPx = 0
  app.importSubtileEstimate = -1
  app.importOpenBuilder = false
  if app.pendingImportPath.len == 0: return
  if app.pendingImportPath.toLowerAscii().endsWith(".zip"): return
  try:
    let img = decodePngFile(app.pendingImportPath)
    app.importPreviewData = img.data
    app.importPreviewW = img.width
    app.importPreviewH = img.height
    # v2.2 smart tile indexer: full pitch scan + origin offsets + separators
    let g = smartDetectGrid(img)
    app.importSmart = g
    app.importDetectedTile = if g.found: g.tileX else: 0
    if g.found:
      app.importTileChoice = 0   # smart auto -> follows the detection
    else:
      app.importTileChoice = 1   # native 16
    let an = analyzeImportColors(img)
    app.importUniqueColors = an.unique
    app.importTransparentPx = an.transparent
    # unique-subtile upper bound for the GBA-limits prompt (tight native-16
    # grids only; other grids resample or repack per cell first)
    let tile = app.importEffectiveTile()
    let normalized = app.importSmart.found and
      (app.importSmart.pitchX != app.importSmart.tileX or
       app.importSmart.pitchY != app.importSmart.tileY or
       app.importSmart.offX != 0 or app.importSmart.offY != 0)
    if tile == BlockPx and not normalized:
      app.importSubtileEstimate = estimateUniqueSubtiles(img, BlockPx)
    # the prompt: pre-tick the builder when the import would exceed the
    # pokeemerald tileset caps (metatiles exact, subtiles upper bound)
    var cells = ceilDiv(img.width, tile) * ceilDiv(img.height, tile)
    if normalized:
      let g = app.importSmart
      let gx = if img.width > g.offX: ceilDiv(img.width - g.offX, g.pitchX) else: 0
      let gy = if img.height > g.offY: ceilDiv(img.height - g.offY, g.pitchY) else: 0
      cells = gx * gy
    let est = app.importSubtileEstimate
    if cells > MaxMetatilesPerSegment or (est >= 0 and est > MaxTilesPerSegment):
      app.importOpenBuilder = true
  except CatchableError as e:
    app.importPreviewErr = e.msg

proc beginImportFromPath*(app: App, path: string, title: string = "") =
  ## THE one import entry point: every way into the import dialog (header
  ## button, empty-state hero, drag & drop, smoke-test startup) routes
  ## through here, so the dialog ALWAYS opens with the same clean state and
  ## the same full option set — preview viewport, source-grid choice (smart
  ## indexer / native / custom tile size), indexing mode, GBA-limits prompt
  ## and prefab capture. The empty-state hero used to skip the preview
  ## decode and the state reset, so a project created from the starting
  ## screen got a stripped-down modal with no grid options at all.
  app.pendingImportPath = path
  app.pendingRemoveEmpty = false
  app.importMode = imIndex        # classic single-palette default
  app.importSelC0 = -1            # clear any stale prefab selection
  app.importSelecting = false
  app.importPrefabName = ""
  app.importStampIds = @[]        # one-shot stamps never survive a reopen
  app.loadImportPreview()         # decode + smart grid + colour analysis
  app.modal = mkImportOpts
  app.modalTitle = if title.len > 0: title
                   elif path.toLowerAscii().endsWith(".zip"): "Import Porymap ZIP"
                   else: "Import PNG"

proc buildImportPreviewTexture(app: App) =
  ## Upload the decoded preview pixels (main thread only).
  if app.importPreviewData.len == 0: return
  if not app.importPreviewTexValid or app.importPreviewTexW != app.importPreviewW or
      app.importPreviewTexH != app.importPreviewH:
    if app.importPreviewTexValid:
      UnloadTexture(app.importPreviewTex)
    let img = GenImageColor(app.importPreviewW.cint, app.importPreviewH.cint,
                            color(0, 0, 0, 0))
    app.importPreviewTex = LoadTextureFromImage(img)
    UnloadImage(img)
    SetTextureFilter(app.importPreviewTex, TextFilterPoint)
    app.importPreviewTexW = app.importPreviewW
    app.importPreviewTexH = app.importPreviewH
    app.importPreviewTexValid = true
  UpdateTexture(app.importPreviewTex, addr app.importPreviewData[0])

proc importRunning*(app: App): bool =
  app.importJob.running

proc startImportJob*(app: App) =
  ## Launch the worker for app.pendingImportPath (PNG or ZIP). The modal
  ## stays up and shows stage progress until the result lands.
  if app.importJob.running: return
  app.importJob.kind =
    if app.pendingImportPath.toLowerAscii().endsWith(".zip"): ijkZip else: ijkPng
  app.importJob.path = app.pendingImportPath
  app.importJob.removeEmpty = app.pendingRemoveEmpty
  app.importJob.mode =
    if app.importJob.kind == ijkPng: app.importMode else: imIndex
  app.importJob.groupThreshold = float64(app.importGroupThreshold)
  app.importJob.cancelled = false
  app.importJob.stage.store(0'i32)
  app.importJob.pct.store(0'i32)
  app.importJob.sourceTile = if app.importJob.kind == ijkPng: app.importSourceTile() else: 16
  app.importJob.running = true
  app.importJob.chan.open()
  createThread(app.importJob.thread, importThreadMain, addr app.importJob)

proc stampSelectedPrefabsAfterImport(app: App): tuple[prefabs, metatiles: int]
proc openSubTilesetBuilder*(app: App)   # defined with the sub-tileset section

proc finishImportJob(app: App, msg: ImportMsg) =
  let path = app.importJob.path
  case msg.kind
  of ijkPng:
    if msg.ok:
      app.loadSheetInto(msg.outcome.sheet, msg.outcome.sheet.name,
                        path, resetHistory = false)
      app.prefabs = @[]
      app.subTilesets = @[]      # a fresh import invalidates old subs
      var m = ""
      if msg.outcome.raw:
        m = "Imported " & $msg.outcome.metatiles & " metatiles RAW (" &
          $msg.outcome.paletteSize & " of " & $msg.outcome.uniqueColors &
          " colours kept verbatim"
        if msg.outcome.approxPixels > 0:
          m.add ", " & $msg.outcome.approxPixels & " px shifted to nearest"
        m.add ") - colours not indexed for now"
      else:
        m = "Imported " & $msg.outcome.metatiles & " metatiles (" &
          $msg.outcome.paletteSize & " colors)"
        if msg.outcome.groups > 1:
          m.add " - " & $msg.outcome.groups & " colour groups"
          if msg.outcome.lossless:
            m.add ", lossless"
          elif msg.outcome.lossPixels > 0:
            m.add ", " & $msg.outcome.lossPixels & " px shifted"
          if msg.outcome.hiColorGroups > 0:
            m.add " (" & $msg.outcome.hiColorGroups & " hi-colour)"
        elif msg.outcome.uniqueColors > OpaqueColorsPerPalette:
          m.add " - ! " & $msg.outcome.uniqueColors &
            " source colours merged (median cut)"
      if msg.outcome.smart.found:
        m.add " - " & msg.outcome.smart.note
        if msg.outcome.gridNormalized:
          m.add " (repacked tight)"
      if msg.outcome.removedEmptyIds.len > 0:
        m.add " - removed empty ids " & msg.outcome.removedEmptyIds.mapIt($it).join(",")
      let stamped = app.stampSelectedPrefabsAfterImport()
      if stamped.metatiles > 0:
        m.add " + stamped " & $stamped.metatiles & " metatiles from " &
          $stamped.prefabs & " prefab(s)"
      app.toast(m)
      # the prompt pay-off: open the sub-tileset builder when ticked AND the
      # imported sheet actually exceeds the GBA tileset limits
      if app.importOpenBuilder and sheetOverGbaLimits(app.sheet):
        app.importOpenBuilder = false
        app.openSubTilesetBuilder()
        app.toast("Sheet exceeds the 512-metatile / 1024-subtile GBA caps - " &
          "carve smaller sub-tilesets from it (the layout stays untouched)")
      else:
        app.importOpenBuilder = false
    else:
      app.modal = mkMessage
      app.modalTitle = "Import failed"
      app.modalMsg = msg.err
      app.modalErr = true
  of ijkZip:
    if msg.ok:
      app.loadSheetInto(msg.imported.sheet, msg.imported.name,
                        path, resetHistory = true)
      app.prefabs = @[]
      app.subTilesets = @[]      # ZIP projects don't carry sub-tilesets
      let srcInfo = case msg.imported.source
                    of studioMeta: "studio_meta restore"
                    of porymap: "Porymap files"
      var m = "Imported " & $msg.imported.sheet.blocks.len &
        " metatiles from " & msg.imported.name & " (" & srcInfo & ")"
      let stamped = app.stampSelectedPrefabsAfterImport()
      if stamped.metatiles > 0:
        m.add " + stamped " & $stamped.metatiles & " metatiles from " &
          $stamped.prefabs & " prefab(s)"
      app.toast(m)
    else:
      app.modal = mkMessage
      app.modalTitle = "ZIP import failed"
      app.modalMsg = msg.err
      app.modalErr = true

proc pollImportJob(app: App) =
  ## Called once per frame: consume a finished import job (if any).
  if not app.importJob.running: return
  var recv = app.importJob.chan.tryRecv()
  if recv.dataAvailable:
    joinThread(app.importJob.thread)
    app.importJob.chan.close()
    app.importJob.running = false
    if app.modal == mkImportOpts:
      app.modal = mkNone   # close the progress modal (unless an error follows)
    if app.importJob.cancelled:
      app.toast("Import cancelled")
    else:
      app.finishImportJob(recv.msg)

proc cancelImportJob(app: App) =
  ## Abandons the result; the worker is joined when it lands (leak-free).
  if not app.importJob.running: return
  app.importJob.cancelled = true

proc shutdownImportJob(app: App) =
  if not app.importJob.running: return
  app.importJob.cancelled = true
  joinThread(app.importJob.thread)   # wait for the worker to post + exit
  discard app.importJob.chan.tryRecv()
  app.importJob.chan.close()
  app.importJob.running = false

# ------------------------------------------------------------------
# groups dialog worker (P3-1: preview-then-apply, analysis off-thread)
# ------------------------------------------------------------------

proc groupsThreadMain(job: ptr GroupsJobState) {.thread.} =
  ## Cluster the snapshot, then SERIALIZE the result to JSON — see GroupsMsg
  ## for why the payload must not be an ORC object graph.
  var msg: GroupsMsg
  try:
    # computeSheetGroups takes a closure (paletteOf), which the borrow
    # checker cannot prove GC-safe; the engine is pure (no globals).
    {.cast(gcsafe).}:
      let (report, groups) = computeSheetGroups(job.sheet, job.threshold)
      var gj = %*{"overflow": report.overflow,
                  "lastMergeCost": (if report.hasLastMergeCost:
                                      %report.lastMergeCost else: newJNull()),
                  "mergeLog": %report.mergeLog}
      var garr = newJArray()
      for g in groups:
        garr.add %*{"id": g.id, "name": g.name, "blockIds": g.blockIds,
                    "palette": g.palette.mapIt(%*{"r": it.r, "g": it.g, "b": it.b})}
      gj["groups"] = garr
      msg = GroupsMsg(ok: true, json: $gj)
  except CatchableError as e:
    msg = GroupsMsg(ok: false, err: e.msg)
  job.chan.send(msg)

proc startGroupsJob(app: App, threshold: int) =
  ## Snapshot the sheet and cluster it on a worker thread (the dialog stays
  ## responsive — computeSheetGroups takes ~1 s on a 6,144-metatile sheet).
  if app.groupsJob.running:
    app.groupsPendingThreshold = threshold   # relaunch when the worker frees
    return
  app.groupsJob.sheet = app.sheet
  app.groupsJob.threshold = float64(threshold)
  app.groupsJob.running = true
  app.groupsJob.chan.open()
  createThread(app.groupsJob.thread, groupsThreadMain, addr app.groupsJob)

proc openGroupsDialog*(app: App) =
  if app.sheet.blocks.len == 0:
    app.toast("Load or import a tileset first - there is nothing to group", bad = true)
    return
  app.groupsThreshold =
    if app.groupsThreshold in 2 .. 40: app.groupsThreshold else: 12
  app.groupsHavePreview = false
  app.groupsLogOpen = false
  app.groupsPendingThreshold = -1
  app.modal = mkGroups
  app.modalTitle = "Smart colour grouping"
  startGroupsJob(app, app.groupsThreshold)

proc pollGroupsJob(app: App) =
  ## Called once per frame while the Groups dialog is open: consume finished
  ## analyses, drop stale ones, relaunch after threshold changes.
  if app.groupsJob.running:
    var recv = app.groupsJob.chan.tryRecv()
    if recv.dataAvailable:
      joinThread(app.groupsJob.thread)
      app.groupsJob.chan.close()
      app.groupsJob.running = false
      if app.modal == mkGroups and recv.msg.ok:
        # re-parse on the MAIN thread: everything the app holds afterwards
        # is main-allocated (see GroupsMsg)
        let j = parseJson(recv.msg.json)
        app.groupsPreview = @[]
        var rep = GroupingReport(overflow: j{"overflow"}.getBool())
        if j{"lastMergeCost"}.kind != JNull:
          rep.lastMergeCost = j{"lastMergeCost"}.getFloat()
          rep.hasLastMergeCost = true
        for l in j{"mergeLog"}: rep.mergeLog.add l.getStr()
        for g in j{"groups"}:
          var pal = newSeq[GbaColor]()
          for c in g{"palette"}:
            pal.add GbaColor(r: c{"r"}.getInt(), g: c{"g"}.getInt(),
                             b: c{"b"}.getInt())
          var ids = newSeq[int]()
          for i in g{"blockIds"}: ids.add i.getInt()
          app.groupsPreview.add ColorGroup(id: g{"id"}.getInt(),
                                           name: g{"name"}.getStr(),
                                           palette: pal, blockIds: ids)
          rep.groups.add RawGroup(memberIds: ids)   # ids for the grid chips
        app.groupsReport = rep
        app.groupsNames = app.groupsPreview.mapIt(it.name)
        app.groupsHavePreview = true
      elif not recv.msg.ok and app.modal == mkGroups:
        app.modal = mkMessage
        app.modalTitle = "Grouping failed"
        app.modalMsg = recv.msg.err
        app.modalErr = true
  if not app.groupsJob.running and app.groupsPendingThreshold >= 0 and
      app.modal == mkGroups:
    let t = app.groupsPendingThreshold
    app.groupsPendingThreshold = -1
    app.groupsHavePreview = false
    startGroupsJob(app, t)

proc shutdownGroupsJob(app: App) =
  if not app.groupsJob.running: return
  joinThread(app.groupsJob.thread)
  discard app.groupsJob.chan.tryRecv()
  app.groupsJob.chan.close()
  app.groupsJob.running = false

# ------------------------------------------------------------------
# prefabs: stamping, capture, library operations (P3-2)
# ------------------------------------------------------------------

proc savePrefabLibraryNow(app: App) =
  try:
    savePrefabLibrary(prefabLibraryPath(), app.prefabLibrary)
    app.prefabLibDirty = false
  except CatchableError:
    discard

proc stampPrefabIntoSheet(app: App, p: Prefab): int =
  ## Append a prefab to the current sheet (undoable): colours remapped into
  ## the sheet palette (exact 15-bit first, nearest dE00 otherwise), labelled
  ## NAME_ROW_COL for Porymap. Returns the number of metatiles stamped.
  if app.sheet.blocks.len == 0 and p.blocks.len == 0: return 0
  let plan = planPrefabStamp(p, app.sheet.palette)
  if plan.blocks.len == 0: return 0
  app.pushHistory()
  let startId = nextBlockId(app.sheet.blocks)
  for i in 0 ..< plan.blocks.len:
    var b = newBlankBlock(startId + i)
    b.label = plan.labels[i]
    b.behavior = "MB_NORMAL"
    b.bottom = plan.blocks[i].bottom
    b.top = plan.blocks[i].top
    app.sheet.blocks.add b
  app.sheet.rows = rowsFor(app.sheet.blocks.len, app.sheet.columns)
  app.sheetTexValid = false
  app.statsDirty = true
  app.unsaved = true
  app.selectedBlock = app.sheet.blocks.len - plan.blocks.len
  app.selAnchor = -1
  result = plan.blocks.len

proc captureSelectionAsPrefab(app: App) =
  ## Import dialog: crop the selected source cells (on the ACTIVE grid —
  ## origin offsets and separator gaps honoured, exactly what the import
  ## slices), resample like the import, quantize on a dedicated palette,
  ## slice into blocks and register the prefab in the global library.
  if app.importPreviewData.len == 0: return
  if app.importSelC0 < 0: return
  let c0 = min(app.importSelC0, app.importSelC1)
  let c1 = max(app.importSelC0, app.importSelC1)
  let r0 = min(app.importSelR0, app.importSelR1)
  let r1 = max(app.importSelR0, app.importSelR1)
  let cols = c1 - c0 + 1
  let rows = r1 - r0 + 1
  if cols * rows > 256:
    app.toast("Prefab too large - at most 256 metatiles (16x16)", bad = true)
    return
  let g = app.importGridGeom()
  let img = RgbaImage(width: app.importPreviewW, height: app.importPreviewH,
                      data: app.importPreviewData)
  # tight crop: only the selected cells' tile content, gaps stripped — a
  # plain grid reduces to the straight pixel rectangle
  let tight = cropCellsTight(img, g, c0, r0, cols, rows)
  try:
    let cap = capturePrefabFromImage(tight, (0, 0, tight.width, tight.height),
                                     g.tileX, rmAuto)
    var name = app.importPrefabName.strip()
    if name.len == 0:
      name = nextPrefabName(app.prefabLibrary.len)
    name = name.replace(" ", "_")
    let pf = prefabFromCaptured(name, cap,
                                app.pendingImportPath.splitFile().name)
    app.prefabLibrary.insert(pf, 0)      # newest first (store `add`)
    app.prefabLibDirty = true
    app.savePrefabLibraryNow()
    app.toast("Prefab \"" & name & "\" saved (" & $cap.cols & "x" &
      $cap.rows & " blocks, " & $(cap.cols * cap.rows) &
      " metatiles, own 16-colour palette)")
    app.importSelC0 = -1                 # clear the selection; dialog stays open
    app.importPrefabName = nextPrefabName(app.prefabLibrary.len)
  except CatchableError as e:
    app.toast("Prefab capture failed: " & e.msg, bad = true)

proc renamePrefabAt(app: App, idx: int, name: string) =
  if idx notin 0 ..< app.prefabLibrary.len: return
  let n = name.strip()
  if n.len == 0: return
  app.prefabLibrary[idx].name = n
  app.prefabLibDirty = true
  app.savePrefabLibraryNow()
  app.toast("Prefab renamed to \"" & n & "\"")

proc deletePrefabAt(app: App, idx: int) =
  if idx notin 0 ..< app.prefabLibrary.len: return
  let name = app.prefabLibrary[idx].name
  app.prefabLibrary.delete(idx)
  app.prefabLibDirty = true
  app.savePrefabLibraryNow()
  if app.prefabRenameIdx == idx: app.prefabRenameIdx = -1
  if app.prefabRenameIdx > idx: dec app.prefabRenameIdx
  app.toast("Deleted prefab \"" & name & "\"")

proc toggleStampAfterImport(app: App, idv: string) =
  if app.importStampIds.contains(idv):
    app.importStampIds.keepItIf(it != idv)
  else:
    app.importStampIds.add idv

proc stampSelectedPrefabsAfterImport(app: App): tuple[prefabs, metatiles: int] =
  ## Stamp every ticked prefab onto the freshly imported sheet.
  if app.importStampIds.len == 0: return (0, 0)
  var metatiles = 0
  var prefabs = 0
  for idv in app.importStampIds:
    for p in app.prefabLibrary:
      if p.id == idv:
        metatiles += app.stampPrefabIntoSheet(p)
        inc prefabs
        break
  app.importStampIds = @[]   # one-shot, like the web dialog
  (prefabs, metatiles)

# ------------------------------------------------------------------
# v2.1 GBA sub-tilesets: manual selection -> carved pokeemerald-sized
# tilesets. The SOURCE sheet is never modified (blocks are copied in sheet
# order); there is no limit on how many sub-tilesets exist.
# ------------------------------------------------------------------

proc subSelectedIndices(app: App): seq[int] =
  for i, on in app.subSel:
    if on: result.add i

proc subSetBlock(app: App, idx: int, on: bool) =
  ## Flip one block's membership and maintain the live budget counters
  ## (patch refcounts for subtiles, slot refcounts for palettes).
  if idx < 0 or idx >= app.subSel.len: return
  if app.subSel[idx] == on: return
  app.subSel[idx] = on
  let blk = app.sheet.blocks[idx]
  let delta = if on: 1 else: -1
  if on: inc app.subSelCount else: dec app.subSelCount
  for k in blockPatchKeys(blk):
    let before = app.subPatchRef.getOrDefault(k, 0)
    let after = before + delta
    if after > 0: app.subPatchRef[k] = after else: app.subPatchRef.del(k)
    if before == 0 and after > 0: inc app.subSubtiles
    elif before > 0 and after <= 0: dec app.subSubtiles
  let slot = blk.palette
  let sbefore = app.subSlotRef.getOrDefault(slot, 0)
  let safter = sbefore + delta
  if safter > 0: app.subSlotRef[slot] = safter else: app.subSlotRef.del(slot)
  if sbefore == 0 and safter > 0: inc app.subPalettes
  elif sbefore > 0 and safter <= 0: dec app.subPalettes

proc subClearSelection(app: App) =
  for i in 0 ..< app.subSel.len: app.subSel[i] = false
  app.subSelCount = 0
  app.subPatchRef.clear()
  app.subSubtiles = 0
  app.subSlotRef.clear()
  app.subPalettes = 0
  app.subDragCell = -1

proc subSelectAll(app: App) =
  app.subClearSelection()
  for i in 0 ..< app.subSel.len:
    app.subSetBlock(i, true)

proc subInvertSelection(app: App) =
  for i in 0 ..< app.subSel.len:
    app.subSetBlock(i, not app.subSel[i])

proc subLiveStats(app: App): SubTilesetStats =
  ## Live budget from the incremental counters (cheap, per-frame safe).
  ## The colour detail (hi-colour slots) is static per sheet and
  ## precomputed when the dialog opens.
  result.metatiles = app.subSelCount
  result.subtiles = app.subSubtiles
  result.palettes = app.subPalettes
  result.rawPalette = app.sheet.palette.len > 16
  result.hiColorGroups = 0
  for slot in app.subHiColorSlots:
    if app.subSlotRef.getOrDefault(slot, 0) > 0: inc result.hiColorGroups
  result.overMetatiles = result.metatiles > MaxMetatilesPerSegment
  result.overSubtiles = result.subtiles > MaxTilesPerSegment
  result.overPalettes = result.palettes > MaxColorGroups

proc openSubTilesetBuilder*(app: App) =
  if app.sheet.blocks.len == 0:
    app.toast("Load or import a tileset first - there is nothing to carve",
              bad = true)
    return
  app.subSel = newSeq[bool](app.sheet.blocks.len)
  app.subSelCount = 0
  app.subPatchRef.clear()
  app.subSubtiles = 0
  app.subSlotRef.clear()
  app.subPalettes = 0
  app.subDragCell = -1
  app.subScroll = 0
  app.subScrollX = 0
  app.subListScroll = 0
  app.subRenameIdx = -1
  if app.subNameBuf.len == 0:
    app.subNameBuf = nextSubTilesetName(app.subTilesets.len)
  # static per-sheet: which palette slots hold hi-colour (> 15) palettes
  app.subHiColorSlots = @[]
  if app.sheet.palette.len > OpaqueColorsPerPalette + 1:
    app.subHiColorSlots.add 0
  for g in app.sheet.groups:
    if opaqueCount(g.palette) > OpaqueColorsPerPalette:
      app.subHiColorSlots.add g.id
  app.modal = mkSubTilesets
  app.modalTitle = "GBA sub-tilesets"

proc subCreateFromSelection(app: App) =
  let sel = app.subSelectedIndices()
  if sel.len == 0:
    app.toast("Select some metatiles first", bad = true)
    return
  # full honest stats (colours per pixel) before committing
  let stats = computeSubTilesetStats(app.sheet, sel)
  if not withinGbaLimits(stats):
    app.toast("Selection exceeds the GBA limits: " &
      overLimitReasons(stats).join("; "), bad = true)
    return
  var name = app.subNameBuf.strip()
  if name.len == 0: name = nextSubTilesetName(app.subTilesets.len)
  name = name.replace(" ", "_")
  let srcName = if app.projectName.len > 0: app.projectName else: app.sheet.name
  app.subTilesets.add buildSubTileset(app.sheet, sel, name,
                                      newSubTilesetId(), srcName)
  app.unsaved = true
  app.dirty = true
  app.subClearSelection()
  app.subNameBuf = nextSubTilesetName(app.subTilesets.len)
  let st = app.subTilesets[^1]
  var m = "Created \"" & name & "\" - " & $st.stats.metatiles & " mt / " &
    $st.stats.subtiles & " subtiles / " & $st.stats.palettes & " palette(s)"
  if st.stats.hiColorGroups > 0:
    m.add " (" & $st.stats.hiColorGroups & " hi-colour - export warns)"
  if st.stats.rawPalette:
    m.add " (not indexed - export warns)"
  app.toast(m)

proc subDeleteAt(app: App, idx: int) =
  if idx notin 0 ..< app.subTilesets.len: return
  let name = app.subTilesets[idx].name
  app.subTilesets.delete(idx)
  app.unsaved = true
  app.dirty = true
  if app.subRenameIdx == idx: app.subRenameIdx = -1
  if app.subRenameIdx > idx: dec app.subRenameIdx
  app.toast("Deleted sub-tileset \"" & name & "\"")

proc subRenameAt(app: App, idx: int, name: string) =
  if idx notin 0 ..< app.subTilesets.len: return
  let n = name.strip()
  if n.len == 0: return
  app.subTilesets[idx].name = n.replace(" ", "_")
  app.subTilesets[idx].sheet.name = app.subTilesets[idx].name
  app.unsaved = true
  app.dirty = true
  app.toast("Renamed sub-tileset to \"" & app.subTilesets[idx].name & "\"")

proc subExportAt(app: App, idx: int) =
  ## Export one sub-tileset as its own Porymap ZIP.
  if idx notin 0 ..< app.subTilesets.len: return
  let st = app.subTilesets[idx]
  let path = saveZipDialog(st.name & "_porymap.zip")
  if path.len == 0: return
  try:
    let res = buildPorymapZip(st.name, st.sheet)
    var f: File
    if not f.open(path, fmWrite):
      raise newException(ValueError, "cannot write " & path)
    try:
      f.write(res.zipBytes)
    finally:
      f.close()
    var m = "Wrote " & path.splitFile().name & " - " & $st.stats.metatiles &
      " metatiles, " & $res.segments & " segment(s)"
    if not res.lossless:
      m.add " (!) " & $res.warnings.len & " colour warning(s)"
    app.toast(m)
  except CatchableError as e:
    app.toast("Sub-tileset export failed: " & e.msg, bad = true)

proc subOpenAt(app: App, idx: int) =
  ## Load a copy of a sub-tileset into the editor (undoable - Ctrl+Z brings
  ## the big sheet back). The SAVED sub-tileset keeps its snapshot; the
  ## builder closes because its selection belongs to the old sheet.
  if idx notin 0 ..< app.subTilesets.len: return
  let st = app.subTilesets[idx]
  app.modal = mkNone
  app.loadSheetInto(st.sheet, st.name, "", resetHistory = false)
  app.toast("Editing \"" & st.name & "\" (copy - Ctrl+Z restores the big " &
    "sheet; the sub-tileset list keeps its snapshot)")

proc buildSubPreviews(app: App) =
  ## Rebuild per-sub preview textures when the list changed.
  var stale = app.subPreviews.len != app.subTilesets.len
  if not stale:
    for i in 0 ..< app.subTilesets.len:
      if app.subPreviews[i].id != app.subTilesets[i].id:
        stale = true
        break
  if not stale: return
  for pv in app.subPreviews:
    UnloadTexture(pv.tex)
  app.subPreviews.setLen(0)
  for st in app.subTilesets:
    let w = max(1, st.sheet.columns * BlockPx)
    let blkCount = st.sheet.blocks.len
    let rows = ceilDiv(blkCount, max(1, st.sheet.columns))
    let h = max(1, rows * BlockPx)
    var data = newString(w * h * 4)
    for bi in 0 ..< blkCount:
      let bx = (bi mod st.sheet.columns) * BlockPx
      let by = (bi div st.sheet.columns) * BlockPx
      let pal = effectivePalette(st.sheet, st.sheet.blocks[bi])
      for y in 0 ..< BlockPx:
        for x in 0 ..< BlockPx:
          let i = y * BlockPx + x
          var idx = int(st.sheet.blocks[bi].bottom[i])
          let t = int(st.sheet.blocks[bi].top[i])
          if t != 0: idx = t
          let o = ((by + y) * w + (bx + x)) * 4
          if idx == 0:
            data[o] = char(0); data[o + 1] = char(0)
            data[o + 2] = char(0); data[o + 3] = char(0)
          else:
            let c = if idx < pal.len: pal[idx] else: TransparentColor
            let (r, g, b) = gbaToRgb8(c)
            data[o] = char(uint8(r)); data[o + 1] = char(uint8(g))
            data[o + 2] = char(uint8(b)); data[o + 3] = char(255)
    let img = GenImageColor(w.cint, h.cint, color(0, 0, 0, 0))
    var tex = LoadTextureFromImage(img)
    UnloadImage(img)
    SetTextureFilter(tex, TextFilterPoint)
    UpdateTexture(tex, addr data[0])
    app.subPreviews.add (st.id, tex, w, h)

proc applyGroupsDialog(app: App) =
  ## Apply the previewed plan (with edited names) as ONE undoable step.
  if not app.groupsHavePreview: return
  var groups = app.groupsPreview
  for i in 0 ..< groups.len:
    if i < app.groupsNames.len:
      let n = app.groupsNames[i].strip()
      if n.len > 0: groups[i].name = n
  app.pushHistory()
  let moved = applyGroupsToSheet(app.sheet, groups)
  app.sheetTexValid = false
  app.statsDirty = true
  app.unsaved = true
  if groups.len > 1:
    app.toast($moved & " blocks assigned to " & $groups.len &
      " exact palettes - zero pixels changed")
  else:
    app.toast("Tileset stays on a single exact palette")
  app.modal = mkNone

proc clearGroupsDialog(app: App) =
  app.pushHistory()
  clearSheetGroups(app.sheet)
  app.sheetTexValid = false
  app.statsDirty = true
  app.unsaved = true
  app.toast("Colour groups cleared - blocks remapped to the primary palette")
  app.modal = mkNone

proc doExport(app: App, path: string, groupSplit: bool, withPrefabs: bool) =
  if app.sheet.blocks.len == 0:
    app.toast("Nothing to export - load or draw a tileset first", bad = true)
    return
  try:
    let name = if app.projectName.len > 0: app.projectName else: app.sheet.name
    var opts = PorymapExportOptions(groupSplit: groupSplit)
    if withPrefabs and app.prefabLibrary.len > 0:
      opts.prefabs = app.prefabLibrary
    let res = buildPorymapZip(name, app.sheet, opts)
    var f: File
    if not f.open(path, fmWrite):
      raise newException(ValueError, "cannot write " & path)
    try:
      f.write(res.zipBytes)
    finally:
      f.close()
    app.exportSummaryLines = @[
      "Wrote " & path,
      res.fileName & " - " & $app.sheet.blocks.len & " metatiles",
    ]
    if res.groups > 0:
      app.exportSummaryLines.add $res.groups & " colour-group tileset folders (" &
        $res.segments & " tilesets total)"
    else:
      app.exportSummaryLines.add $res.segments & " Porymap segment" &
        (if res.segments == 1: "" else: "s")
    for w in res.warnings:
      app.exportSummaryLines.add "! " & w
    if res.warnings.len == 0:
      app.exportSummaryLines.add "OK  every colour kept bit-exact (lossless)"
    app.modal = mkExportSummary
    app.modalTitle = "Export complete"
    app.modalErr = false
  except CatchableError as e:
    app.modal = mkMessage
    app.modalTitle = "Export failed"
    app.modalMsg = e.msg
    app.modalErr = true

proc recordRecentFile(app: App, path: string) =
  ## Most-recent-first dedup list of recently opened projects (max 6).
  if path.len == 0: return
  app.settings.recentFiles.keepItIf(it != path)
  app.settings.recentFiles.insert(path, 0)
  if app.settings.recentFiles.len > 6:
    app.settings.recentFiles.setLen(6)
  saveSettings(app.settings)

proc doSaveProject(app: App) =
  let path = saveProjectDialog(
    (if app.projectName.len > 0: app.projectName else: "project") & ".tilesetproj")
  if path.len == 0: return
  try:
    if not path.endsWith(".tilesetproj"):
      # tinyfd usually appends the pattern; be tolerant
      discard
    let ui = SerializedProjectUi(zoom: ZoomLevels[app.zoomIdx] div 16,
                                 showGrid: app.showGrid,
                                 activeColor: app.activeColor,
                                 activeLayer: ord(app.activeLayer),
                                 tool: ord(app.tool))
    saveProjectFile(path, app.projectName, app.sheet, ui, app.sourceFile,
                    app.prefabs, app.subTilesets)
    app.recordRecentFile(path)
    app.unsaved = false
    app.dirty = false
    app.lastAutosaveAt = GetTime()
    app.toast("Saved " & path.splitFile().name)
  except CatchableError as e:
    app.modal = mkMessage
    app.modalTitle = "Save failed"
    app.modalMsg = e.msg
    app.modalErr = true

proc doOpenProject(app: App, path: string) =
  try:
    let parsed = loadProjectFile(path)
    app.loadSheetInto(parsed.sheet, parsed.name, parsed.sourceFile, resetHistory = true)
    # embedded prefab library: kept in project state (saved back verbatim)
    # AND merged into the global library by id (P1-1)
    app.prefabs = parsed.prefabs
    # carved GBA sub-tilesets ride the project (v2.1)
    app.subTilesets = parsed.subTilesets
    if parsed.prefabs.len > 0:
      let fresh = mergeIntoLibrary(app.prefabLibrary, parsed.prefabs)
      if fresh > 0:
        app.prefabLibDirty = true
        savePrefabLibrary(prefabLibraryPath(), app.prefabLibrary)
        app.prefabLibDirty = false
    if parsed.ui.zoom >= 1:
      app.showGrid = parsed.ui.showGrid
      app.activeColor = parsed.ui.activeColor
      app.activeLayer = if parsed.ui.activeLayer == 1: top else: bottom
      app.tool = ToolKind(parsed.ui.tool)
    var m = "Opened " & path.splitFile().name
    if parsed.prefabs.len > 0:
      m.add " (" & $parsed.prefabs.len & " prefabs kept)"
    if parsed.subTilesets.len > 0:
      m.add " (" & $parsed.subTilesets.len & " sub-tilesets)"
    app.toast(m)
    app.recordRecentFile(path)
  except CatchableError as e:
    app.modal = mkMessage
    app.modalTitle = "Open failed"
    app.modalMsg = e.msg
    app.modalErr = true

proc deleteSelected(app: App, erasePixelsOnly: bool) =
  let indices = app.selectionIndices()
  if indices.len == 0: return
  app.pushHistory()
  if erasePixelsOnly:
    clearSelectionPixels(app.sheet, indices)
    app.toast("Cleared pixels of " & $indices.len & " metatile(s)")
  else:
    let n = deleteBlocks(app.sheet, indices)
    app.selectedBlock = min(app.selectedBlock, max(0, app.sheet.blocks.len - 1))
    app.selAnchor = -1
    app.toast("Deleted " & $n & " metatile(s)")
  app.sheetTexValid = false
  app.statsDirty = true

proc updateStats(app: App) =
  if not app.statsDirty: return
  if app.sheet.blocks.len == 0:
    app.statsCache = @[]
  else:
    app.statsCache = exportStats(app.sheet)
  app.paletteUsageCache = paletteUsage(app.sheet)
  app.statsDirty = false
  app.paletteUsageDirty = false

# ------------------------------------------------------------------
# settings (theme + UI scale)
# ------------------------------------------------------------------

proc fitWindowToScale() =
  ## After a UI-scale change, keep the window large enough for the scaled
  ## chrome (bounded by the monitor size; never shrinks the window).
  let minW = min(sc(1024), GetMonitorWidth(GetCurrentMonitor()).int)
  let minH = min(sc(640), GetMonitorHeight(GetCurrentMonitor()).int)
  SetWindowMinSize(minW, minH)
  if GetScreenWidth().int < minW or GetScreenHeight().int < minH:
    SetWindowSize(max(GetScreenWidth().int, minW), max(GetScreenHeight().int, minH))

proc setTheme(app: App, k: ThemeKind) =
  app.settings.theme = k
  applyThemeKind(k)          # recolours every theme var immediately
  app.sheetTexValid = false  # transparency checkerboard is baked into it
  saveSettings(app.settings)

proc setScale(app: App, s: float32) =
  app.settings.scale = s
  setUiScale(s)
  app.setScroll = 0          # page height changes — restart at the top
  saveSettings(app.settings)
  fitWindowToScale()

proc applyLoadedSettings(app: App) =
  applySettings(app.settings)
  app.sheetTexValid = false
  fitWindowToScale()
  # remembered window bounds (P2-5), clamped onto the monitor
  if app.settings.winW >= 640 and app.settings.winH >= 400:
    let monW = GetMonitorWidth(GetCurrentMonitor()).int
    let monH = GetMonitorHeight(GetCurrentMonitor()).int
    var w = min(app.settings.winW, monW)
    var h = min(app.settings.winH, monH)
    var x = max(0, min(app.settings.winX, monW - 200))
    var y = max(0, min(app.settings.winY, monH - 100))
    if x + w > monW: w = min(w, monW - x)
    if y + h > monH: h = min(h, monH - y)
    SetWindowSize(w, h)
    SetWindowPosition(x.cint, y.cint)

proc saveWindowBounds(app: App) =
  let pos = GetWindowPosition()
  app.settings.winX = int(pos.x)
  app.settings.winY = int(pos.y)
  app.settings.winW = GetScreenWidth().int
  app.settings.winH = GetScreenHeight().int
  saveSettings(app.settings)

# ------------------------------------------------------------------
# layout + drawing
# ------------------------------------------------------------------

type Layout = object
  W, H: int
  sheetX, sheetY, sheetW, sheetH: int
  editX, editY, editW, editH: int
  leftX, leftY, leftW, leftH: int
  rightX, rightY, rightW, rightH: int

proc headerRow2Width(): int =
  ## Total x-consumption of the header action row on ONE line
  ## (import .. grid toggle). Keep the numbers in sync with drawHeader.
  Pad + sc(116 + 96 + 82 + 82 + 128 + 86 + 108 + 124 + 112) + sc(66)

proc computeLayout(app: App): Layout =
  result.W = GetScreenWidth().int
  result.H = GetScreenHeight().int
  # the action row wraps onto a second line when it cannot fit the window
  # width (small windows, large UI scales) — grow the header accordingly
  HeaderH = if headerRow2Width() > result.W - Pad: sc(95) else: sc(68)
  # user-sized panes (base px -> screen px); fall back to the theme default
  var leftW = if app.leftBase > 0: sc(app.leftBase) else: LeftPanelW
  var rightW = if app.rightBase > 0: sc(app.rightBase) else: RightPanelW
  let minCenter = sc(320)
  # keep the centre view usable on small windows: clamp the panes
  rightW = min(rightW, max(sc(200), result.W - sc(200) - minCenter - 4 * Pad))
  leftW = min(leftW, max(sc(150), result.W - rightW - minCenter - 4 * Pad))
  leftW = max(sc(130), leftW)
  rightW = max(sc(200), rightW)
  let centerW = result.W - leftW - rightW - 4 * Pad
  let centerH = result.H - HeaderH - StatusH - 4 * Pad
  result.leftX = Pad
  result.leftY = HeaderH + Pad
  result.leftW = leftW
  result.leftH = centerH
  result.rightX = result.W - rightW - Pad
  result.rightY = HeaderH + Pad
  result.rightW = rightW
  result.rightH = centerH
  var editH = if app.editBase > 0: sc(app.editBase)
              else: min(EditorH, max(sc(150), centerH div 3))
  editH = max(sc(110), min(editH, centerH - sc(140)))
  result.editX = leftW + 2 * Pad
  result.editY = result.H - StatusH - Pad - editH
  result.editW = centerW
  result.editH = editH
  result.sheetX = leftW + 2 * Pad
  result.sheetY = HeaderH + Pad
  result.sheetW = centerW
  result.sheetH = centerH - editH - Pad

# ------------------------------------------------------------------
# resizable panes (draggable splitters)
# ------------------------------------------------------------------

const SplitGrip = 4          # visual bar thickness
const SplitHot = 6           # grab zone half-extent beyond the bar

proc savePaneSizes(app: App) =
  app.settings.paneLeft = app.leftBase
  app.settings.paneRight = app.rightBase
  app.settings.paneEditH = app.editBase
  saveSettings(app.settings)

proc splitterV(app: App, L: var Layout, x, y, h: int, which: int): bool =
  ## Vertical splitter bar in the gap before a pane; returns true while the
  ## pointer is over it (hover OR an active drag on it). New base sizes are
  ## simply written and computeLayout() clamps them into legal range on the
  ## relayout, so the centre view can never be squeezed away.
  let cx = x                       # bar centre
  let hov = app.ctx.inp.mouse.pointIn(cx - SplitHot, y - SplitHot,
                                      SplitHot * 2 + 1, h + SplitHot * 2)
  let active = app.splitDrag == which
  let barW = if active or hov: SplitGrip + 2 else: SplitGrip
  DrawRectangle(cx - barW div 2, y, barW, h,
                if active or hov: SplitterHover else: Splitter)
  if active or hov:
    SetMouseCursor(MouseCursorResizeEW)
  # start a drag
  if app.splitDrag < 0 and hov and app.ctx.inp.leftPressed:
    app.splitDrag = which
    app.splitMoved = false
    return true
  if active:
    if app.ctx.inp.leftDown:
      let nb = case which
               of 0: max(0, int((app.ctx.inp.mouse.x.float32 -
                                 L.leftX.float32 - Pad.float32 / 2) /
                                uiScale + 0.5'f32))
               of 1: max(0, int((L.W.float32 - app.ctx.inp.mouse.x.float32 -
                                 Pad.float32 * 1.5) / uiScale + 0.5'f32))
               else: app.rightBase
      if which == 0 and nb != app.leftBase:
        app.leftBase = nb
        app.splitMoved = true
      if which == 1 and nb != app.rightBase:
        app.rightBase = nb
        app.splitMoved = true
      L = computeLayout(app)   # relayout the remaining frame with the new size
      return true
    else:
      # released
      app.splitDrag = -1
      if app.splitMoved: app.savePaneSizes()
      return false
  return hov

proc splitterH(app: App, L: var Layout, y, x, w: int): bool =
  ## Horizontal splitter between the sheet view and the pixel editor.
  let hov = app.ctx.inp.mouse.pointIn(x - SplitHot, y - SplitHot,
                                      w + SplitHot * 2, SplitHot * 2 + 1)
  let active = app.splitDrag == 2
  let barH = if active or hov: SplitGrip + 2 else: SplitGrip
  DrawRectangle(x, y - barH div 2, w, barH,
                if active or hov: SplitterHover else: Splitter)
  if active or hov:
    SetMouseCursor(MouseCursorResizeNS)
  if app.splitDrag < 0 and hov and app.ctx.inp.leftPressed:
    app.splitDrag = 2
    app.splitMoved = false
    return true
  if active:
    if app.ctx.inp.leftDown:
      let nb = max(0, int((L.H.float32 - StatusH.float32 - Pad.float32 -
                           app.ctx.inp.mouse.y.float32 - Pad.float32 / 2) /
                          uiScale + 0.5'f32))
      if nb != app.editBase:
        app.editBase = nb
        app.splitMoved = true
      L = computeLayout(app)
      return true
    else:
      app.splitDrag = -1
      if app.splitMoved: app.savePaneSizes()
      return false
  return hov

proc drawSplitters(app: App, L: var Layout) =
  ## Draggable pane dividers: left pane width, right pane width and the
  ## pixel-editor height. Only in the editor view. (The mouse cursor is
  ## reset to the default arrow at the start of every frame; hovered or
  ## active splitters override it with a resize cursor.)
  if app.splitDrag < 0 and app.modal != mkNone:
    return
  # left splitter: in the Pad gap between the left panel and the sheet view
  let lx = L.leftX + L.leftW + Pad div 2
  discard app.splitterV(L, lx, L.leftY, L.leftH, 0)
  # right splitter: in the Pad gap between the sheet view and the right panel
  let rx = L.rightX - Pad div 2
  discard app.splitterV(L, rx, L.rightY, L.rightH, 1)
  # editor-height splitter: in the Pad gap between the sheet and the editor
  let ey = L.editY - Pad div 2
  discard app.splitterH(L, ey, L.sheetX, L.sheetW)

# ------------------------------------------------------------------
# per-view drawing code (P2-0 split — textual includes, same order)
# ------------------------------------------------------------------
include views/header
include views/prefab_panel
include views/left
include views/right
include views/sheet_view
include views/pixel_editor
include views/statusbar
include views/settings_page
include views/groups_dialog
include views/subtilesets_dialog
include views/modals
include views/toasts

proc handleShortcuts(app: App) =
  let inp = app.ctx.inp
  let blocked = app.modal != mkNone or app.ctx.focusText.len > 0 or
                app.ctx.activeCombo.len > 0
  if app.modal == mkNone and (inp.keyPressed == KeyEscape) and
      app.ctx.activeCombo.len > 0:
    app.ctx.activeCombo = ""
  if blocked: return
  if inp.ctrl:
    case inp.keyPressed
    of KeyZ:
      if inp.shift: app.redo() else: app.undo()
    of KeyY: app.redo()
    of KeyC:
      let n = app.selectionIndices().len
      if n > 0:
        app.clipboard = copySelection(app.sheet, app.selectionIndices())
        app.toast("Copied " & $app.clipboard.blocks.len & " metatile(s)")
    of KeyX:
      let n = app.selectionIndices().len
      if n > 0:
        app.clipboard = copySelection(app.sheet, app.selectionIndices())
        app.deleteSelected(erasePixelsOnly = true)
    of KeyV:
      if app.clipboard.blocks.len > 0:
        app.pushHistory()
        let n = pasteAt(app.sheet, app.selectedBlock, app.clipboard)
        app.sheetTexValid = false
        app.statsDirty = true
        app.toast("Pasted " & $n & " metatile(s)")
    of KeyS: app.doSaveProject()
    else: discard
    return
  case inp.keyPressed
  of KeyEscape:
    if app.view == mvSettings: app.view = mvEditor
  of KeyB: app.tool = pencil
  of KeyE: app.tool = eraser
  of KeyI: app.tool = picker
  of KeyF: app.tool = fill
  of KeyT: app.activeLayer = if app.activeLayer == bottom: top else: bottom
  of KeyG: app.showGrid = not app.showGrid
  of KeyDelete:
    if inp.shift: app.deleteSelected(erasePixelsOnly = true)
    else: app.deleteSelected(erasePixelsOnly = false)
  of KeyMinus, KeyKpSubtract:
    if app.zoomIdx > 0: dec app.zoomIdx
  of KeyEqual, KeyKpAdd:
    if app.zoomIdx < ZoomLevels.len - 1: inc app.zoomIdx
  of KeyLeft:
    app.selectedBlock = max(0, app.selectedBlock - 1)
    app.selAnchor = -1
  of KeyRight:
    app.selectedBlock = min(app.sheet.blocks.len - 1, app.selectedBlock + 1)
    app.selAnchor = -1
  of KeyUp:
    app.selectedBlock = max(0, app.selectedBlock - app.sheet.columns)
    app.selAnchor = -1
  of KeyDown:
    app.selectedBlock = min(app.sheet.blocks.len - 1,
                            app.selectedBlock + app.sheet.columns)
    app.selAnchor = -1
  else: discard

proc handleDroppedFiles(app: App) =
  if IsFileDropped():
    let files = LoadDroppedFiles()
    defer: UnloadDroppedFiles(files)
    if files.count > 0 and not files.paths.isNil:
      let path = $cast[cstring](cast[ptr UncheckedArray[cstring]](files.paths)[0])
      if path.toLowerAscii().endsWith(".png"):
        app.beginImportFromPath(path, "Import PNG (dropped)")
      elif path.toLowerAscii().endsWith(".zip"):
        app.beginImportFromPath(path, "Import Porymap ZIP (dropped)")
      elif path.toLowerAscii().endsWith(".tilesetproj"):
        app.doOpenProject(path)
      else:
        app.toast("Unsupported file type: " & path.splitFile().ext, bad = true)

proc applyScriptInput(inp: var Input, frameNo: int) =
  ## Smoke-test script: inject moves/presses/releases/keys/wheel at scripted
  ## frames so the GUI can be driven end-to-end without a real desktop.
  if gScript.len == 0: return
  for s in gScript:
    if s.frame != frameNo: continue
    case s.kind
    of 'm':
      gHoverX = s.x
      gHoverY = s.y
      SetMousePosition(s.x, s.y)
      inp.mouse = v2(s.x.float32, s.y.float32)
    of 'd':
      gScriptHeld = true
      inp.leftPressed = true
      inp.leftDown = true
      inp.mouse = GetMousePosition()
    of 'u':
      gScriptHeld = false
      inp.leftReleased = true
      inp.leftDown = false
    of 'k':
      inp.keyPressed = s.x
      inp.anyKeyPressed = true
    of 'w':
      inp.wheel = s.x.float32 / 100.0'f32
    else: discard
  if gScriptHeld:
    inp.leftDown = true
    inp.mouse = GetMousePosition()

proc frame(app: App) =
  # smoke-test hook: park the mouse over a fixed point (tooltip captures)
  if gHoverX >= 0 and gHoverY >= 0:
    SetMousePosition(gHoverX, gHoverY)
  SetMouseCursor(MouseCursorDefault)   # splitters re-set it when hovered
  # input snapshot
  var inp = Input()
  inp.mouse = GetMousePosition()
  inp.leftPressed = IsMouseButtonPressed(MouseLeft)
  inp.leftDown = IsMouseButtonDown(MouseLeft)
  inp.leftReleased = IsMouseButtonReleased(MouseLeft)
  inp.rightPressed = IsMouseButtonPressed(MouseRight)
  inp.rightDown = IsMouseButtonDown(MouseRight)
  inp.wheel = GetMouseWheelMove()
  inp.ctrl = IsKeyDown(KeyLeftControl) or IsKeyDown(KeyRightControl)
  inp.shift = IsKeyDown(KeyLeftShift) or IsKeyDown(KeyRightShift)
  while true:
    let c = GetCharPressed()
    if c <= 0: break
    inp.chars.add toUTF8(Rune(c))
  inp.keyPressed = GetKeyPressed()
  inp.anyKeyPressed = inp.keyPressed > 0
  inp.applyScriptInput(app.frameCount + 1)   # frameCount starts at 0
  app.ctx.inp = inp
  app.ctx.time = GetTime()
  app.ctx.hot = ""
  app.ctx.popups.setLen(0)
  app.ctx.tipText = ""
  app.ctx.tipForId = ""

  handleDroppedFiles(app)
  app.pollImportJob()
  app.pollGroupsJob()
  handleShortcuts(app)
  app.updateStats()
  if not app.sheetTexValid:
    app.buildSheetTexture()
  app.buildEditorTexture()

  var L = computeLayout(app)
  BeginDrawing()
  ClearBackground(BgDeep)
  if app.sheet.blocks.len == 0 and app.modal == mkNone and app.view == mvEditor:
    # empty-state hero
    textC("GBA TILESET STUDIO", 0, L.H div 2 - sc(140), L.W, FontTitle, Accent)
    textC("Design 16x16 metatiles for pokeemerald / Porymap - natively, in a single binary.",
          0, L.H div 2 - sc(100), L.W, FontMedium, TextDim)
    let bx = L.W div 2 - sc(115)
    if button(app.ctx, "hero-import", bx, L.H div 2 - sc(20), sc(120), sc(34), "Import...", accent = true):
      let path = openTilesheetDialog("")
      if path.len > 0: app.beginImportFromPath(path)
    if button(app.ctx, "hero-open", bx + sc(130), L.H div 2 - sc(20), sc(100), sc(34), "Open..."):
      let path = openProjectDialog("")
      if path.len > 0: app.doOpenProject(path)
    textC("or drop a .png / .zip / .tilesetproj anywhere", 0, L.H div 2 + sc(40), L.W,
          FontSmall, TextFaint)
    if app.past.len > 0:
      textC("(undo available - Ctrl+Z restores your previous tileset)",
            0, L.H div 2 + sc(64), L.W, FontSmall, TextFaint)
    # settings stays reachable from the empty state too (same spot as header)
    if settingsButton(app.ctx, "settings", L.W - sc(116) - Pad, sc(8), sc(116), sc(28),
                      on = false):
      app.view = mvSettings
    app.ctx.tooltip("settings", "Theme, UI scale and pane layout")
  elif app.view == mvSettings:
    drawHeader(app, L)
    drawSettingsPage(app, L)
    drawStatusBar(app, L)
  else:
    drawHeader(app, L)
    drawLeftPanel(app, L)
    drawRightPanel(app, L)
    drawSheetView(app, L)
    drawPixelEditor(app, L)
    drawSplitters(app, L)
    drawStatusBar(app, L)
  drawModal(app, L)
  # deferred popup layer (open dropdown lists)
  for p in app.ctx.popups:
    p()
  drawToasts(app, L)
  # tooltips float above EVERYTHING drawn this frame (views, modals, popups,
  # toasts) — this is what keeps them in front of later-drawn UI. Hidden
  # while a modal is up so tips cannot bleed through the overlay.
  if app.modal == mkNone:
    app.ctx.flushTooltip()
  EndDrawing()

  # autosave every ~5s when dirty
  if app.dirty and GetTime() - app.lastAutosaveAt > 5.0 and app.sheet.blocks.len > 0:
    app.writeAutosave()
    app.dirty = false # autosaved state matches current
    app.lastAutosaveAt = GetTime()

# ---------------------------------------------------------------------------
# Graphics init with automatic software-GL fallback.
#
# "GLFW error 65543: GLX: Failed to create context: GLXBadFBConfig" means the
# default GLX vendor (usually NVIDIA's libGLX.so) could not provide a matching
# framebuffer config — a broken or mismatched driver stack (NVIDIA + Mesa
# half-installed, driver/X-server version skew, odd XWayland setups). This is
# a property of the process' GL stack; we cannot repair it in-place, but we
# CAN relaunch ourselves once with Mesa software rendering forced:
#
#     __GLX_VENDOR_LIBRARY_NAME=mesa   -> select Mesa's libGLX vendor
#     LIBGL_ALWAYS_SOFTWARE=1          -> Mesa uses llvmpipe (software GL)
#
# A fresh execv makes libGLVND/Mesa re-read the environment with none of the
# failed state cached; the GTS_GL_FALLBACK sentinel prevents retry loops and
# also lets the relaunched process print a "software mode" note.
const GlFallbackEnv* = "GTS_GL_FALLBACK"    # shared with main.nim --software

proc glFailDiag() {.noreturn.} =
  echo ""
  echo "=========================================================="
  echo " error: could not open a graphics window on this system."
  echo "=========================================================="
  echo ""
  echo "How to fix it:"
  echo "  1. Run the app from inside a graphical session, not a bare"
  echo "     console or plain ssh (echo $DISPLAY must show something)."
  echo "  2. Check that OpenGL works at all:"
  echo "        glxinfo -B | head -5"
  echo "     (glxinfo is in package mesa-utils; the last line must name a"
  echo "      renderer - software rendering via llvmpipe is fine too)."
  echo "  3. Force software rendering explicitly (works on almost any"
  echo "     broken GL stack, including the NVIDIA one above):"
  echo "        ./build/gba-tileset-studio --software"
  echo "  4. NVIDIA driver systems: this exact error usually means a"
  echo "     driver/X-server mismatch (e.g. after a partial upgrade)."
  echo "     Reinstall/update the driver and reboot, or make Mesa serve"
  echo "     GLX instead:"
  echo "        __GLX_VENDOR_LIBRARY_NAME=mesa ./build/gba-tileset-studio"
  echo "  5. Wayland-only session with broken XWayland/GLX: rebuild with"
  echo "     the native Wayland backend and run that instead:"
  echo "        ./build.sh --wayland"
  echo "  6. Remote machine: use ssh -X, or run the app locally."
  echo ""
  echo "If none of this helps, please report the raylib log lines above"
  echo "together with: glxinfo -B, echo $XDG_SESSION_TYPE, your GPU and"
  echo "driver version."
  quit(1)

proc cexecv(path: cstring, argv: cstringArray): cint {.
    importc: "execv", header: "<unistd.h>".}
proc cfflush(f: pointer): cint {.importc: "fflush", header: "<stdio.h>".}
var cstdout {.importc: "stdout", header: "<stdio.h>".}: pointer

proc buildArgv(): cstringArray =
  ## NULL-terminated argv (program + original parameters) for re-exec.
  ## Memory comes from alloc0: it never moves, which putenv-style ownership
  ## semantics of execv require.
  let n = 1 + paramCount()
  result = cast[cstringArray](alloc0((n + 1) * sizeof(pointer)))
  let exe = getAppFilename()
  result[0] = cast[cstring](alloc0(exe.len + 1))
  copyMem(cast[pointer](result[0]), cast[pointer](exe.cstring), exe.len)
  for i in 1 .. paramCount():
    let a = paramStr(i)
    result[i] = cast[cstring](alloc0(a.len + 1))
    copyMem(cast[pointer](result[i]), cast[pointer](a.cstring), a.len)

proc runUi*() =
  SetConfigFlags(FlagWindowResizable)
  InitWindow(1280, 800, "GBA Tileset Studio")
  if not IsWindowReady():
    # raylib/GLFW could not open a window (details were printed by raylib
    # above, e.g. "GLFW error 65543: GLX: Failed to create context").
    if existsEnv("DISPLAY") and getEnv(GlFallbackEnv) != "1":
      # There IS an X display, so the default GLX vendor is what failed.
      # Relaunch ourselves ONCE with Mesa software GL forced (see note at
      # GlFallbackEnv) — this automatically recovers the GLXBadFBConfig
      # case without any user action.
      echo ""
      echo "note: hardware OpenGL context creation failed (GLFW message"
      echo "      above) - retrying once with Mesa software rendering ..."
      try:
        putEnv("__GLX_VENDOR_LIBRARY_NAME", "mesa")
        putEnv("LIBGL_ALWAYS_SOFTWARE", "1")
        putEnv(GlFallbackEnv, "1")
      except OSError:
        discard
      let exe = getAppFilename()
      if exe.len > 0 and fileExists(exe):
        let argv = buildArgv()
        # execv replaces the process image: flush raylib's buffered C-side
        # stdout first or the log lines above would be lost.
        discard cfflush(cstdout)
        discard cexecv(exe.cstring, argv)   # returns only on failure
        quit(1)                             # exec failed fatally
      # exe path unavailable: last-ditch in-process retry with new env
      InitWindow(1280, 800, "GBA Tileset Studio")
    if not IsWindowReady():
      glFailDiag()
  if getEnv(GlFallbackEnv) == "1":
    echo "note: running on Mesa software OpenGL (llvmpipe). Pixel editing"
    echo "      works normally; repairing the GPU driver stack will"
    echo "      restore hardware-accelerated rendering."
  SetTargetFPS(60)
  SetExitKey(0) # ESC closes modals, not the app; use window close button
  var app = newApp()
  app.ctx = WidgetCtx()
  app.ctx.noTipDelay = gScreenshotPath.len > 0   # deterministic smoke captures
  # theme + UI scale + pane layout (persisted in ~/.local/share/gba-tileset-studio/)
  app.settings = loadSettings()
  applyLoadedSettings(app)
  app.leftBase = app.settings.paneLeft
  app.rightBase = app.settings.paneRight
  app.editBase = app.settings.paneEditH
  # global prefab library (merged with project prefabs when a project opens)
  app.prefabLibrary = loadPrefabLibrary(prefabLibraryPath())
  if gStartInSettings:
    app.view = mvSettings
  if gImportFileOnStart.len > 0:
    app.beginImportFromPath(gImportFileOnStart)
  # offer autosave restore (skipped in smoke mode)
  if gScreenshotPath.len == 0 and fileExists(autosavePath()):
    try:
      discard loadProjectFile(autosavePath())
      app.modal = mkConfirmRestore
      app.modalTitle = "Restore autosave?"
      app.modalMsg = "An autosaved project was found (" &
        autosavePath().splitFile().name & "). Restore it?"
    except CatchableError:
      discard
  while not WindowShouldClose():
    frame(app)
    inc app.frameCount
    if gScreenshotPath.len > 0 and app.frameCount >= gScreenshotFrame:
      TakeScreenshot(cstring(gScreenshotPath))
      echo "screenshot saved: ", gScreenshotPath
      break
  if app.dirty and GetTime() - app.lastAutosaveAt > 5.0 and app.sheet.blocks.len > 0:
    app.writeAutosave()
    app.dirty = false
    app.lastAutosaveAt = GetTime()
  if app.sheet.blocks.len > 0:
    app.writeAutosave()
  app.saveWindowBounds()          # remember size + position (P2-5)
  app.shutdownImportJob()   # join any in-flight import before teardown
  app.shutdownGroupsJob()   # join any in-flight grouping analysis
  if app.prefabLibDirty:
    savePrefabLibrary(prefabLibraryPath(), app.prefabLibrary)
  for pv in app.prefabPreviews:
    UnloadTexture(pv.tex)
  for pv in app.subPreviews:
    UnloadTexture(pv.tex)
  if app.editTexValid: UnloadTexture(app.editTex)
  if app.sheetTexW > 0: UnloadTexture(app.sheetTex)
  CloseWindow()
