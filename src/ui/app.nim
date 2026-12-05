## GBA Tileset Studio — native desktop application (raylib UI).
## State + frame loop + all views: header, tools/palette panel, tilesheet
## view, pixel editor, metatile properties, settings view, status bar,
## modals and toasts.
import std/[os, strutils, unicode, sequtils, options]
import std/algorithm except fill   # algorithm.fill would shadow ToolKind.fill
import raylib, theme, widgets, filedlg, settings
import gts/[types, color, behaviors, sheet, demo, project, exporter, importer]

const AppVersion = "1.2.0"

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
    mkConfirmDemo
    mkImportOpts
    mkExportSummary
    mkMessage
    mkConfirmRestore
    mkColorEditor
    mkBehaviorPicker

  App = ref object
    ctx: WidgetCtx
    sheet: Tilesheet
    projectName: string
    sourceFile: string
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
  gLoadDemoOnStart* = false
  gStartInSettings* = false  # open on the settings page (smoke tests)
  gHoverX* = -1              # park the mouse here every frame (smoke tests;
  gHoverY* = -1              # used to capture tooltip/hover rendering)

type
  ScriptStep = object
    frame: int
    kind: char          # 'm' move, 'd' press, 'u' release, 'k' key, 'w' wheel
    x, y: int           # move target / wheel amount*100 / key code

var gScript*: seq[ScriptStep] = @[]   # --script "f m x,y|f d|f u|f k <code>"
var gScriptHeld = false               # synthetic left button held
var gScriptWheel = 0.0'f32            # wheel injected this frame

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
  )

# ------------------------------------------------------------------
# history
# ------------------------------------------------------------------

proc pushHistory(app: App) =
  app.past.add app.sheet
  if app.past.len > 50:
    app.past.delete(0, 0)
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
  for bi, blk in app.sheet.blocks:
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
  if app.toasts.len > 5: app.toasts.delete(0, 0)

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
    saveProjectFile(autosavePath(), app.projectName, app.sheet, ui, app.sourceFile)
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

proc doImport(app: App) =
  try:
    let outcome = importPngFile(app.pendingImportPath, app.pendingRemoveEmpty)
    app.loadSheetInto(outcome.sheet, outcome.sheet.name,
                      app.pendingImportPath, resetHistory = false)
    var msg = "Imported " & $outcome.metatiles & " metatiles (" &
      $outcome.paletteSize & " colors)"
    if outcome.removedEmptyIds.len > 0:
      msg.add " - removed empty ids " & outcome.removedEmptyIds.mapIt($it).join(",")
    app.toast(msg)
  except CatchableError as e:
    app.modal = mkMessage
    app.modalTitle = "Import failed"
    app.modalMsg = e.msg
    app.modalErr = true

proc doExport(app: App, path: string) =
  if app.sheet.blocks.len == 0:
    app.toast("Nothing to export - load or draw a tileset first", bad = true)
    return
  try:
    let name = if app.projectName.len > 0: app.projectName else: app.sheet.name
    let res = buildPorymapZip(name, app.sheet)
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
      $res.segments & " Porymap segment" & (if res.segments == 1: "" else: "s"),
    ]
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
    saveProjectFile(path, app.projectName, app.sheet, ui, app.sourceFile)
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
    if parsed.ui.zoom >= 1:
      app.showGrid = parsed.ui.showGrid
      app.activeColor = parsed.ui.activeColor
      app.activeLayer = if parsed.ui.activeLayer == 1: top else: bottom
      app.tool = ToolKind(parsed.ui.tool)
    app.toast("Opened " & path.splitFile().name)
  except CatchableError as e:
    app.modal = mkMessage
    app.modalTitle = "Open failed"
    app.modalMsg = e.msg
    app.modalErr = true

proc loadDemo(app: App) =
  app.loadSheetInto(buildDemoSheet(), "demo_outdoor", "", resetHistory = true)
  app.toast("Loaded demo tileset (32 metatiles)")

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
  app.statsDirty = false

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
  Pad + sc(116 + 96 + 82 + 82 + 128 + 124 + 112) + sc(66)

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

proc drawHeader(app: App, L: Layout) =
  DrawRectangle(0, 0, L.W, HeaderH, BgPanel)
  DrawRectangle(0, HeaderH - 1, L.W, 1, Border)
  # row 1: brand + project name
  text("GBA", Pad + sc(2), sc(8), FontTitle, Accent)
  text(" TILESET STUDIO", Pad + sc(62), sc(8), FontTitle, TextMain)
  let brandW = MeasureText("GBA TILESET STUDIO", FontTitle.cint).int
  text("v" & AppVersion, Pad + brandW + sc(16), sc(12), FontSmall, TextFaint)
  var x = sc(310)
  text("Project", x, sc(4), FontSmall, TextDim)
  if textField(app.ctx, "projname", x, sc(21), sc(200), sc(22), app.projectName, "project name"):
    discard
  if app.unsaved:
    DrawCircle(x + sc(210), sc(15), sc(3), Amber)
    app.ctx.tooltip("projname", "unsaved changes")
  # settings button, anchored to the top-right corner (always reachable,
  # raised + icon so it reads as a real button)
  if settingsButton(app.ctx, "settings", L.W - sc(116) - Pad, sc(8), sc(116), sc(28),
                    on = app.view == mvSettings):
    app.view = if app.view == mvSettings: mvEditor else: mvSettings
  app.ctx.tooltip("settings", "Theme, UI scale and pane layout")
  # row 2: actions (wraps onto a second line on narrow windows / big scales)
  x = Pad
  var rowY = sc(46)
  proc rowWrap(needW: int) =
    if x > Pad and x + needW > L.W - Pad:
      x = Pad
      rowY += sc(27)
  rowWrap(sc(108))
  if button(app.ctx, "import", x, rowY, sc(108), sc(21), "Import PNG", accent = true):
    let path = openPngDialog(app.lastFrameDir)
    if path.len > 0:
      app.pendingImportPath = path
      app.pendingRemoveEmpty = false
      app.modal = mkImportOpts
      app.modalTitle = "Import PNG"
  x += sc(116)
  rowWrap(sc(88))
  if button(app.ctx, "demo", x, rowY, sc(88), sc(21), "Load Demo"):
    if app.unsaved and app.sheet.blocks.len > 0:
      app.modal = mkConfirmDemo
      app.modalTitle = "Load demo tileset?"
      app.modalMsg = "You have unsaved changes - loading the demo will replace the current tileset."
    else:
      app.loadDemo()
  x += sc(96)
  rowWrap(sc(74))
  if button(app.ctx, "open", x, rowY, sc(74), sc(21), "Open..."):
    let path = openProjectDialog("")
    if path.len > 0: app.doOpenProject(path)
  x += sc(82)
  rowWrap(sc(74))
  if button(app.ctx, "save", x, rowY, sc(74), sc(21), "Save"):
    app.doSaveProject()
  x += sc(82)
  rowWrap(sc(112))
  if button(app.ctx, "export", x, rowY, sc(112), sc(21), "Export ZIP", accent = true,
            enabled = app.sheet.blocks.len > 0):
    let path = saveZipDialog(
      (if app.projectName.len > 0: app.projectName else: "tileset") & "_porymap.zip")
    if path.len > 0: app.doExport(path)
  x += sc(128)
  # history
  let canUndo = app.past.len > 0
  let canRedo = app.future.len > 0
  rowWrap(sc(120))
  if button(app.ctx, "undo", x, rowY, sc(56), sc(21), "Undo", enabled = canUndo):
    app.undo()
  app.ctx.tooltip("undo", "Undo (Ctrl+Z)")
  if button(app.ctx, "redo", x + sc(60), rowY, sc(56), sc(21), "Redo", enabled = canRedo):
    app.redo()
  app.ctx.tooltip("redo", "Redo (Ctrl+Y)")
  x += sc(124)
  # zoom
  rowWrap(sc(112))
  if button(app.ctx, "zoomout", x, rowY, sc(30), sc(21), "-", enabled = app.zoomIdx > 0):
    dec app.zoomIdx
  app.ctx.tooltip("zoomout", "Zoom out (-)")
  let zl = $(ZoomLevels[app.zoomIdx] div 16) & "x"
  textC(zl, x + sc(30), rowY + sc(4), sc(44), FontSmall, TextDim)
  if button(app.ctx, "zoomin", x + sc(74), rowY, sc(30), sc(21), "+", enabled = app.zoomIdx < ZoomLevels.len - 1):
    inc app.zoomIdx
  app.ctx.tooltip("zoomin", "Zoom in (+)")
  x += sc(112)
  rowWrap(sc(66))
  if toggle(app.ctx, "gridtgl", x, rowY, sc(66), sc(21), "Grid", app.showGrid):
    app.showGrid = not app.showGrid
  app.ctx.tooltip("gridtgl", "Toggle grid overlay (G)")

proc drawLeftPanel(app: App, L: Layout) =
  drawPanel(L.leftX, L.leftY, L.leftW, L.leftH)
  let innerX = L.leftX + 1
  let innerY = L.leftY + 1
  let innerW = L.leftW - 2
  let innerH = L.leftH - 2
  # the panel content becomes scrollable when taller than the panel
  # (large UI scales on small windows, very short windows)
  let scrollable = app.leftContentH > innerH
  let viewW = if scrollable: innerW - sc(10) else: innerW
  if scrollable:
    let viewMax = app.leftContentH - innerH
    if app.ctx.inp.wheel != 0 and
        app.ctx.inp.mouse.pointIn(L.leftX, L.leftY, L.leftW, L.leftH):
      app.leftScroll = max(0, min(viewMax,
        app.leftScroll - int(app.ctx.inp.wheel * sc(48).float32)))
    app.leftScroll = max(0, min(app.leftScroll, viewMax))
    BeginScissorMode(innerX, innerY, viewW, innerH)
    app.ctx.clipOn = true
    app.ctx.clipX = innerX
    app.ctx.clipY = innerY
    app.ctx.clipW = viewW
    app.ctx.clipH = innerH
  let contentTop = L.leftY + Pad
  var y = contentTop - app.leftScroll
  let panelW = if scrollable: L.leftW - sc(12) else: L.leftW
  text("TOOLS", L.leftX + Pad, y, FontSmall, TextDim)
  y += sc(18)
  let names = ["Pencil", "Eraser", "Picker", "Fill"]
  let keys = ["B", "E", "I", "F"]
  for i, n in names:
    let on = app.tool == ToolKind(i)
    if tabButton(app.ctx, "tool" & $i, L.leftX + Pad, y, panelW - 2 * Pad, sc(26),
                 n & "  " & keys[i], on):
      app.tool = ToolKind(i)
    inc y, sc(28)
  y += sc(8)
  text("LAYER", L.leftX + Pad, y, FontSmall, TextDim)
  y += sc(18)
  if tabButton(app.ctx, "layerbottom", L.leftX + Pad, y, (panelW - 3 * Pad) div 2, sc(26),
               "Bottom", app.activeLayer == bottom):
    app.activeLayer = bottom
  if tabButton(app.ctx, "layertop", L.leftX + Pad + (panelW - 3 * Pad) div 2 + Pad, y,
               (panelW - 3 * Pad) div 2, sc(26), "Top", app.activeLayer == top):
    app.activeLayer = top
  app.ctx.tooltip("layertop", "Toggle layer (T)")
  y += sc(34)
  text("PALETTE", L.leftX + Pad, y, FontSmall, TextDim)
  y += sc(18)
  let sw = (panelW - 3 * Pad) div 2
  let sh = sc(26)
  for i in 0 ..< 16:
    let col = i mod 2
    let row = i div 2
    let sx = L.leftX + Pad + col * (sw + Pad)
    let sy = y + row * (sh + sc(4))
    let c = app.sheet.palette[i]
    let (r, g, b) = gbaToRgb8(c)
    let isHot = app.ctx.hovered(sx, sy, sw, sh, "pal" & $i)
    DrawRectangle(sx, sy, sw, sh, color(r, g, b, 255))
    DrawRectangleLinesEx(rect(sx.float32, sy.float32, sw.float32, sh.float32), 1,
                         if isHot: HoverOutline else: Border)
    if i == app.activeColor:
      DrawRectangleLinesEx(rect(sx.float32 - 1, sy.float32 - 1,
                                (sw + 2).float32, (sh + 2).float32), 2, Accent)
    # label colour follows the SWATCH brightness (not the theme): dark
    # swatches get light text, bright swatches dark text — otherwise index
    # numbers vanish on near-black palette entries
    text($i, sx + sc(3), sy + sc(3), FontSmall,
         if (r + g + b) div 3 > 120: color(12, 14, 16, 255)
         else: color(238, 242, 246, 255))
    # click = select; right-click = edit color
    if app.ctx.consumeClick(sx, sy, sw, sh):
      app.activeColor = i
    if app.ctx.inp.rightPressed and app.ctx.inp.mouse.pointIn(sx, sy, sw, sh):
      app.colorEditIndex = i
      app.colorEditOrig = app.sheet.palette[i]
      app.colorEditR = app.sheet.palette[i].r
      app.colorEditG = app.sheet.palette[i].g
      app.colorEditB = app.sheet.palette[i].b
      app.modal = mkColorEditor
      app.modalTitle = "Edit palette color " & $i
    app.ctx.tooltip("pal" & $i, gbaHex24(app.sheet.palette[i]) & "  " &
      formatBgr15(app.sheet.palette[i]) & "  (right-click to edit)")
  y += 8 * (sh + sc(4)) + sc(6)
  if button(app.ctx, "editpal", L.leftX + Pad, y, panelW - 2 * Pad, sc(26), "Edit color..."):
    let i = app.activeColor
    app.colorEditIndex = i
    app.colorEditOrig = app.sheet.palette[i]
    app.colorEditR = app.sheet.palette[i].r
    app.colorEditG = app.sheet.palette[i].g
    app.colorEditB = app.sheet.palette[i].b
    app.modal = mkColorEditor
    app.modalTitle = "Edit palette color " & $i
  y += sc(34)
  if toggle(app.ctx, "transmode", L.leftX + Pad, y, panelW - 2 * Pad, sc(26),
            if app.transparentMode == checker: "Checker bg" else: "Magenta bg",
            app.transparentMode == magenta):
    app.transparentMode = if app.transparentMode == checker: magenta else: checker
    app.sheetTexValid = false
  app.leftContentH = y + sc(26) + Pad - contentTop
  if scrollable:
    EndScissorMode()
    app.ctx.clipOn = false
    discard vScrollBar(app.ctx, innerX + innerW - sc(10), innerY, sc(10), innerH,
                       app.leftContentH, app.leftScroll)
  else:
    app.leftScroll = 0

proc drawRightPanel(app: App, L: Layout) =
  drawPanel(L.rightX, L.rightY, L.rightW, L.rightH)
  let innerX = L.rightX + 1
  let innerY = L.rightY + 1
  let innerW = L.rightW - 2
  let innerH = L.rightH - 2
  # scrollable when the metatile form overflows (large scales / short windows)
  let scrollable = app.rightContentH > innerH
  if scrollable:
    let viewMax = app.rightContentH - innerH
    if app.ctx.inp.wheel != 0 and
        app.ctx.inp.mouse.pointIn(L.rightX, L.rightY, L.rightW, L.rightH):
      app.rightScroll = max(0, min(viewMax,
        app.rightScroll - int(app.ctx.inp.wheel * sc(48).float32)))
    app.rightScroll = max(0, min(app.rightScroll, viewMax))
    BeginScissorMode(innerX, innerY, innerW - sc(10), innerH)
    app.ctx.clipOn = true
    app.ctx.clipX = innerX
    app.ctx.clipY = innerY
    app.ctx.clipW = innerW - sc(10)
    app.ctx.clipH = innerH
  let contentTop = L.rightY + Pad
  var y = contentTop - app.rightScroll
  let x = L.rightX + Pad
  let w = (if scrollable: L.rightW - sc(12) else: L.rightW) - 2 * Pad
  text("METATILE", x, y, FontSmall, TextDim)
  y += sc(18)
  let hasSel = app.selectedBlock in 0 ..< app.sheet.blocks.len
  let blk = if hasSel: some(app.sheet.blocks[app.selectedBlock]) else: none(Block)
  # preview (composite, 3x)
  let pvS = sc(3)                 # preview pixel size
  let pvP = sc(64)                # preview panel size
  drawPanel(x, y, pvP, pvP, sunken = true)
  if blk.isSome:
    let pal = effectivePalette(app.sheet, blk.get)
    for py in 0 ..< BlockPx:
      for px in 0 ..< BlockPx:
        let i = py * BlockPx + px
        var idx = int(blk.get.bottom[i])
        let t = int(blk.get.top[i])
        if t != 0: idx = t
        if idx != 0:
          let c = if idx < pal.len: pal[idx] else: pal[0]
          let (r, g, b) = gbaToRgb8(c)
          DrawRectangle(x + sc(4) + px * pvS, y + sc(4) + py * pvS, pvS, pvS,
                        color(r, g, b, 255))
  text("#" & $app.selectedBlock, x + sc(76), y + sc(4), FontLarge, TextMain)
  if blk.isSome:
    text(truncTo(if blk.get.label.len > 0: blk.get.label else: "(unlabeled)", w - sc(80)),
         x + sc(76), y + sc(28), FontSmall, TextDim)
    text("0x" & resolveBehavior(blk.get.behavior).toHex(3), x + sc(76), y + sc(44), FontSmall, TextFaint)
  y += sc(74)
  text("Label", x, y, FontSmall, TextDim)
  y += sc(16)
  if hasSel and blk.isSome:
    var labelBuf = blk.get.label
    if textField(app.ctx, "blabel", x, y, w, sc(26), labelBuf, "METATILE_LABEL"):
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].label = labelBuf
      app.sheetTexValid = false # labels do not affect pixels; keep dirty flag sane
      app.statsDirty = true
  else:
    DrawRectangle(x, y, w, sc(26), BgSunken)
  y += sc(34)
  text("Behavior", x, y, FontSmall, TextDim)
  y += sc(16)
  let behaviorLabel = if blk.isSome: blk.get.behavior else: "-"
  if button(app.ctx, "behavior", x, y, w, sc(26), truncTo(behaviorLabel, w - sc(30)),
            enabled = hasSel):
    app.behaviorFilter = ""
    app.behaviorScroll = 0
    app.modal = mkBehaviorPicker
    app.modalTitle = "Metatile behavior"
  y += sc(34)
  text("Layer type", x, y, FontSmall, TextDim)
  y += sc(16)
  let layerNames = LAYER_TYPE_NAMES
  let curLayer = if blk.isSome: blk.get.layerType else: 0
  app.ctx.dropdown("layertype", x, y, w, sc(26), layerNames, curLayer) do (i: int):
    if hasSel:
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].layerType = i
      app.statsDirty = true
  y += sc(34)
  text("Terrain", x, y, FontSmall, TextDim)
  y += sc(16)
  let curTerrain = if blk.isSome: blk.get.terrain else: 0
  app.ctx.dropdown("terrain", x, y, w, sc(26), TERRAIN_NAMES, curTerrain) do (i: int):
    if hasSel:
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].terrain = i
      app.statsDirty = true
  y += sc(34)
  if hasSel and blk.isSome:
    if toggle(app.ctx, "encounter", x, y, (w - Pad) div 2, sc(26), "Encounter",
              blk.get.encounter):
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].encounter = not blk.get.encounter
      app.statsDirty = true
    if toggle(app.ctx, "priority", x + (w - Pad) div 2 + Pad, y, (w - Pad) div 2, sc(26),
              "Priority", blk.get.priority):
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].priority = not blk.get.priority
  y += sc(34)
  # flips apply to selection
  let halfW = (w - Pad) div 2
  if button(app.ctx, "fliph", x, y, halfW, sc(26), "Flip H"):
    app.pushHistory()
    flipSelection(app.sheet, app.selectionIndices(), h = true, v = false)
    app.sheetTexValid = false
  if button(app.ctx, "flipv", x + halfW + Pad, y, halfW, sc(26), "Flip V"):
    app.pushHistory()
    flipSelection(app.sheet, app.selectionIndices(), h = false, v = true)
    app.sheetTexValid = false
  y += sc(32)
  if button(app.ctx, "dup", x, y, halfW, sc(26), "Duplicate"):
    app.pushHistory()
    discard duplicateBlock(app.sheet, app.selectedBlock)
    app.sheetTexValid = false
    app.statsDirty = true
  if button(app.ctx, "addrow", x + halfW + Pad, y, halfW, sc(26), "+ Blank row"):
    app.pushHistory()
    addBlankRow(app.sheet)
    app.sheetTexValid = false
    app.statsDirty = true
  y += sc(32)
  if button(app.ctx, "delblock", x, y, w, sc(26), "Delete metatile(s)", danger = true,
            enabled = app.selectionIndices().len > 0):
    app.deleteSelected(erasePixelsOnly = false)
  app.rightContentH = y + sc(26) + Pad - contentTop
  if scrollable:
    EndScissorMode()
    app.ctx.clipOn = false
    discard vScrollBar(app.ctx, innerX + innerW - sc(10), innerY, sc(10), innerH,
                       app.rightContentH, app.rightScroll)
  else:
    app.rightScroll = 0

proc drawSheetView(app: App, L: Layout) =
  drawPanel(L.sheetX, L.sheetY, L.sheetW, L.sheetH, sunken = true)
  let innerX = L.sheetX + 1
  let innerY = L.sheetY + 1
  let innerW = L.sheetW - 2
  let innerH = L.sheetH - 2
  if app.sheet.blocks.len == 0:
    textC("no tileset - Import PNG, Load Demo or Open a project",
          innerX, innerY + innerH div 2 - 10, innerW, FontMedium, TextFaint)
    return
  let zoom = ZoomLevels[app.zoomIdx]
  let contentW = app.sheet.columns * zoom
  let contentH = app.sheet.rows * zoom
  # wheel: scroll or zoom (ctrl)
  if app.ctx.inp.wheel != 0:
    let over = app.ctx.inp.mouse.pointIn(innerX, innerY, innerW, innerH)
    if over and app.ctx.inp.ctrl:
      let old = app.zoomIdx
      app.zoomIdx = max(0, min(ZoomLevels.len - 1,
        app.zoomIdx + (if app.ctx.inp.wheel > 0: 1 else: -1)))
      if old != app.zoomIdx:
        app.scrollX = (app.scrollX + int(app.ctx.inp.mouse.x)) * ZoomLevels[app.zoomIdx] div zoom - int(app.ctx.inp.mouse.x)
        app.scrollY = (app.scrollY + int(app.ctx.inp.mouse.y)) * ZoomLevels[app.zoomIdx] div zoom - int(app.ctx.inp.mouse.y)
    elif over:
      app.scrollY -= int(app.ctx.inp.wheel * sc(48).float32)
  app.scrollX = max(0, min(app.scrollX, max(0, contentW - innerW)))
  app.scrollY = max(0, min(app.scrollY, max(0, contentH - innerH)))
  BeginScissorMode(innerX.cint, innerY.cint, innerW.cint, innerH.cint)
  let drawX = innerX - app.scrollX
  let drawY = innerY - app.scrollY
  DrawTexturePro(app.sheetTex,
                 rect(0, 0, app.sheetTexW.float32, app.sheetTexH.float32),
                 rect(drawX.float32, drawY.float32, contentW.float32, contentH.float32),
                 v2(0, 0), 0, color(255, 255, 255, 255))
  # grid overlay (screen space, crisp)
  if app.showGrid:
    for c in 0 .. app.sheet.columns:
      let gx = drawX + c * zoom
      DrawRectangle(gx.cint, innerY.cint, 1, innerH.cint,
                    if c mod 2 == 0: GridA else: GridB)
    for r in 0 .. app.sheet.rows:
      let gy = drawY + r * zoom
      DrawRectangle(innerX.cint, gy.cint, innerW.cint, 1,
                    if r mod 2 == 0: GridA else: GridB)
    if zoom >= sc(48):
      for c in 0 .. app.sheet.columns * 2:
        let gx = drawX + c * (zoom div 2)
        DrawRectangle(gx.cint, innerY.cint, 1, innerH.cint, GridSub)
      for r in 0 .. app.sheet.rows * 2:
        let gy = drawY + r * (zoom div 2)
        DrawRectangle(innerX.cint, gy.cint, innerW.cint, 1, GridSub)
  # hover
  let mx = app.ctx.inp.mouse.x.int
  let my = app.ctx.inp.mouse.y.int
  let hoverBx = (mx - drawX) div zoom
  let hoverBy = (my - drawY) div zoom
  if hoverBx >= 0 and hoverBx < app.sheet.columns and hoverBy >= 0 and
      hoverBy < app.sheet.rows and app.ctx.inp.mouse.pointIn(innerX, innerY, innerW, innerH):
    let hoverIdx = hoverBy * app.sheet.columns + hoverBx
    if hoverIdx < app.sheet.blocks.len:
      DrawRectangleLinesEx(rect((drawX + hoverBx * zoom).float32,
                                (drawY + hoverBy * zoom).float32,
                                zoom.float32, zoom.float32), 1, HoverGlow)
  # selection rect
  for idx in app.selectionIndices():
    let c = idx mod app.sheet.columns
    let r = idx div app.sheet.columns
    DrawRectangleLinesEx(rect((drawX + c * zoom).float32,
                              (drawY + r * zoom).float32,
                              zoom.float32, zoom.float32), 2, SelectionGlow)
  EndScissorMode()
  # scrollbars
  let sbW = sc(10)
  if contentH > innerH:
    discard vScrollBar(app.ctx, innerX + innerW - sbW, innerY, sbW, innerH,
                       contentH, app.scrollY)
  if contentW > innerW:
    discard hScrollBar(app.ctx, innerX, innerY + innerH - sbW, innerW - (if contentH > innerH: sbW else: 0),
                       contentW, app.scrollX)
  # click / drag select
  let inView = app.ctx.inp.mouse.pointIn(innerX, innerY, innerW, innerH)
  if inView and (app.ctx.inp.leftPressed or app.ctx.inp.leftDown):
    let bx = (mx - drawX) div zoom
    let by = (my - drawY) div zoom
    if bx >= 0 and bx < app.sheet.columns and by >= 0 and by < app.sheet.rows:
      let idx = by * app.sheet.columns + bx
      if idx < app.sheet.blocks.len:
        if app.ctx.inp.shift:
          if app.selAnchor < 0: app.selAnchor = app.selectedBlock
          app.selActive = idx
        elif app.ctx.inp.leftPressed:
          app.selectedBlock = idx
          app.selAnchor = -1

proc drawPixelEditor(app: App, L: Layout) =
  drawPanel(L.editX, L.editY, L.editW, L.editH)
  # effective zoom: the user zoom is clamped so the canvas fits the panel
  # height and leaves room for the side controls (and the right panel);
  # the canvas shifts left when the window is narrow
  let availH = L.editH - 2 * Pad
  let availW = L.editW - 2 * Pad
  var z = min(app.editorZoom, max(6, availH div BlockPx))
  if BlockPx * z > availW - sc(92):
    z = max(6, (availW - sc(92)) div BlockPx)
  let canvasW = BlockPx * z
  let cx = L.editX + Pad + min(sc(190), max(Pad, availW - canvasW - sc(92)))
  let cy = L.editY + (L.editH - canvasW) div 2
  # title / info column: only when the gap left of the canvas is wide enough
  # to be readable (at extreme scales on narrow windows the canvas takes
  # the space instead of riding over the text)
  let textColW = cx - (L.editX + Pad) - Pad
  let showInfo = textColW >= sc(70)
  if showInfo:
    text("PIXEL EDITOR", L.editX + Pad, L.editY + sc(8), FontSmall, TextDim)
  let hasSel = app.selectedBlock in 0 ..< app.sheet.blocks.len
  if not hasSel:
    textC("select a metatile in the sheet view", L.editX, L.editY + L.editH div 2,
          L.editW, FontMedium, TextFaint)
    return
  let blk = app.sheet.blocks[app.selectedBlock]
  if showInfo:
    text(truncTo("metatile #" & $app.selectedBlock &
      (if blk.label.len > 0: "  " & blk.label else: ""), textColW),
      L.editX + Pad, L.editY + sc(26), FontMedium, TextMain)
    text(truncTo("editing " & (if app.activeLayer == bottom: "bottom" else: "top") &
      " layer | " & $ToolKind(app.tool), textColW, FontSmall), L.editX + Pad, L.editY + sc(46), FontSmall, TextDim)
    text(truncTo("left: apply tool", textColW), L.editX + Pad, L.editY + L.editH - sc(40), FontSmall, TextFaint)
    text(truncTo("right: erase", textColW), L.editX + Pad, L.editY + L.editH - sc(26), FontSmall, TextFaint)
  # canvas
  DrawRectangle(cx, cy, canvasW, canvasW, BgSunken)
  DrawTexturePro(app.editTex, rect(0, 0, 16, 16),
                 rect(cx.float32, cy.float32, canvasW.float32, canvasW.float32),
                 v2(0, 0), 0, color(255, 255, 255, 255))
  if app.showGrid:
    for i in 0 .. 16:
      DrawRectangle(cx + i * z, cy, 1, canvasW, GridPixel)
      DrawRectangle(cx, cy + i * z, canvasW, 1, GridPixel)
    # 8x8 quadrant lines stronger
    for i in [0, 8, 16]:
      DrawRectangle(cx + i * z, cy, 1, canvasW, GridPixelStrong)
      DrawRectangle(cx, cy + i * z, canvasW, 1, GridPixelStrong)
  DrawRectangleLinesEx(rect(cx.float32 - 1, cy.float32 - 1,
                            (canvasW + 2).float32, (canvasW + 2).float32), 1, BorderHi)
  # hover cell
  let mx = app.ctx.inp.mouse.x.int
  let my = app.ctx.inp.mouse.y.int
  let px = (mx - cx) div z
  let py = (my - cy) div z
  let overCanvas = px >= 0 and px < BlockPx and py >= 0 and py < BlockPx and
    app.ctx.inp.mouse.pointIn(cx, cy, canvasW, canvasW)
  if overCanvas:
    DrawRectangleLinesEx(rect((cx + px * z).float32, (cy + py * z).float32,
                              z.float32, z.float32), 1, HoverCell)
    app.ctx.hot = "pixeleditor"
  # painting
  if overCanvas and (app.ctx.inp.leftPressed or app.ctx.inp.rightPressed):
    app.pushHistory()
    app.strokeActive = true
  if app.strokeActive and overCanvas:
    let erase = app.ctx.inp.rightDown
    let tool = if erase: eraser else: app.tool
    let picked = paintBlockPixel(app.sheet, app.selectedBlock, px, py, tool,
                                 app.activeColor, app.activeLayer)
    if picked >= 0 and tool == picker:
      app.activeColor = min(15, picked)
    if tool in {pencil, eraser, fill}:
      app.dirty = true
      app.statsDirty = true
  if not app.ctx.inp.leftDown and not app.ctx.inp.rightDown:
    app.strokeActive = false
  # pixel info
  if overCanvas:
    let i = py * BlockPx + px
    let val = int(app.sheet.blocks[app.selectedBlock].layerOf(app.activeLayer)[i])
    text("(" & $px & "," & $py & ") idx " & $val, cx, cy + canvasW + sc(6), FontSmall, TextDim)
  # editor side controls (right of canvas) — a compact 2-per-row grid so
  # the stack fits beside the canvas at every UI scale
  let zx = cx + canvasW + sc(12)
  let zy = cy
  if button(app.ctx, "edzoomout", zx, zy, sc(36), sc(28), "-", enabled = app.editorZoom > 6):
    dec app.editorZoom
  app.ctx.tooltip("edzoomout", "Pixel editor zoom out")
  if button(app.ctx, "edzoomin", zx + sc(42), zy, sc(36), sc(28), "+", enabled = app.editorZoom < 24):
    inc app.editorZoom
  app.ctx.tooltip("edzoomin", "Pixel editor zoom in")
  if toggle(app.ctx, "edghost", zx, zy + sc(32), sc(78), sc(28), "Ghost",
            app.ghostInactive):
    app.ghostInactive = not app.ghostInactive
  app.ctx.tooltip("edghost", "Ghost the inactive layer")
  # layer quick-toggle
  if tabButton(app.ctx, "edbottom", zx, zy + sc(64), sc(36), sc(28), "Bot",
               app.activeLayer == bottom):
    app.activeLayer = bottom
  app.ctx.tooltip("edbottom", "Edit bottom layer (T)")
  if tabButton(app.ctx, "edtop", zx + sc(42), zy + sc(64), sc(36), sc(28), "Top",
               app.activeLayer == top):
    app.activeLayer = top
  app.ctx.tooltip("edtop", "Edit top layer (T)")

proc drawStatusBar(app: App, L: Layout) =
  DrawRectangle(0, L.H - StatusH, L.W, StatusH, BgPanel)
  DrawRectangle(0, (L.H - StatusH - 1).cint, L.W, 1, Border)
  let hints = "B/E/I/F tools | T layer | G grid | C/V/X clipboard | Del delete | Shift+Del clear | Ctrl+Z/Y history | Ctrl+S save"
  let hintsW = MeasureText(hints.cstring, FontSmall.cint).int
  let ty = L.H - StatusH + sc(6)
  if app.statsCache.len > 0:
    let stats = app.statsCache.join("   |   ")
    let avail = L.W - Pad * 2 - hintsW - sc(24)
    if avail >= sc(120):
      text(truncTo(stats, avail, FontSmall), Pad, ty, FontSmall, TextDim)
    else:
      text(truncTo(app.statsCache[0], L.W - Pad * 2 - hintsW - sc(24), FontSmall),
           Pad, ty, FontSmall, TextDim)
  else:
    text("empty project", Pad, ty, FontSmall, TextFaint)
  textR(hints, L.W - Pad, ty, FontSmall, TextFaint)

# ------------------------------------------------------------------
# settings view
# ------------------------------------------------------------------

proc drawSettingsPage(app: App, L: Layout) =
  ## Theme (dark / light / system), UI scale and pane layout. Everything
  ## applies live. The page scrolls when the content outgrows the window
  ## (large UI scales on short windows) — the Done button stays pinned.
  let x = Pad
  let y = HeaderH + Pad
  let w = L.W - 2 * Pad
  let h = L.H - HeaderH - StatusH - 2 * Pad
  drawPanel(x, y, w, h)
  let innerX = x + 1
  let innerY = y + 1
  let innerW = w - 2
  let innerH = h - 2
  let scrollable = app.setContentH > innerH
  let viewW = if scrollable: innerW - sc(10) else: innerW
  if scrollable:
    let viewMax = app.setContentH - innerH
    if app.ctx.inp.wheel != 0 and app.ctx.inp.mouse.pointIn(x, y, w, h):
      app.setScroll = max(0, min(viewMax,
        app.setScroll - int(app.ctx.inp.wheel * sc(48).float32)))
    app.setScroll = max(0, min(app.setScroll, viewMax))
    BeginScissorMode(innerX, innerY, viewW, innerH)
    app.ctx.clipOn = true
    app.ctx.clipX = innerX
    app.ctx.clipY = innerY
    app.ctx.clipW = viewW
    app.ctx.clipH = innerH
  let cx = x + sc(24)
  var yy = y + sc(18) - app.setScroll
  text("SETTINGS", cx, yy, FontTitle, TextMain)
  DrawRectangle(cx, yy + FontTitle + sc(6), w - sc(48), 1, Border)
  yy += FontTitle + sc(30)

  # --- theme ------------------------------------------------------
  text("THEME", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  let themeNames = ["Dark", "Light", "System"]
  let themeTips = ["Emerald on charcoal - the original studio look",
                   "Paper palette for bright rooms",
                   "Follow your desktop's colour scheme"]
  let btnW = sc(110)
  let btnH = sc(30)
  for i, n in themeNames:
    let on = app.settings.theme == ThemeKind(i)
    if tabButton(app.ctx, "settheme" & $i, cx + i * (btnW + sc(10)), yy, btnW, btnH,
                 n, on):
      if not on: app.setTheme(ThemeKind(i))
    app.ctx.tooltip("settheme" & $i, themeTips[i])
  yy += btnH + sc(12)
  let themeNote = case app.settings.theme
    of thSystem: "System - your desktop prefers " &
                 (if themeIsDark(): "dark" else: "light")
    of thDark: "Dark - emerald on charcoal"
    of thLight: "Light - paper"
  text(themeNote, cx, yy, FontSmall, TextFaint)
  yy += sc(40)

  # --- UI scale ---------------------------------------------------
  text("UI SCALE", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  let scaleSteps = [0.75'f32, 1.0'f32, 1.25'f32, 1.5'f32, 1.75'f32]
  let scaleLabels = ["75%", "100%", "125%", "150%", "175%"]
  for i, s in scaleSteps:
    let on = abs(app.settings.scale - s) < 0.01'f32
    if tabButton(app.ctx, "setscale" & $i, cx + i * (sc(84) + sc(10)), yy, sc(84), btnH,
                 scaleLabels[i], on):
      if not on: app.setScale(s)
    app.ctx.tooltip("setscale" & $i, "Interface at " & scaleLabels[i])
  yy += btnH + sc(12)
  text("Scales fonts, panels and controls - applied instantly and saved.",
       cx, yy, FontSmall, TextFaint)
  yy += sc(40)

  # --- pane layout ------------------------------------------------
  text("PANE LAYOUT", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  text("Drag the bars between panels to resize the tools palette, the",
       cx, yy, FontSmall, TextMain)
  yy += sc(20)
  text("metatile panel and the pixel editor. Sizes are remembered.",
       cx, yy, FontSmall, TextMain)
  yy += sc(26)
  let custom = app.leftBase > 0 or app.rightBase > 0 or app.editBase > 0
  if button(app.ctx, "resetpanes", cx, yy, sc(180), btnH, "Reset pane layout",
            enabled = custom):
    app.leftBase = 0
    app.rightBase = 0
    app.editBase = 0
    app.savePaneSizes()
  app.ctx.tooltip("resetpanes", "Back to the default panel sizes")
  yy += btnH + sc(28)

  # --- about ------------------------------------------------------
  text("ABOUT", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  text("GBA Tileset Studio v" & AppVersion & " - native Nim + raylib",
       cx, yy, FontMedium, TextMain)
  yy += sc(26)
  text("Settings are stored in " & settingsPath(), cx, yy, FontSmall, TextFaint)
  # content height for next frame's scrollability check (+ bottom padding so
  # the last section can scroll clear of the pinned Done button)
  app.setContentH = yy + sc(26) + sc(56) - (y + sc(18))
  if scrollable:
    EndScissorMode()
    app.ctx.clipOn = false
    discard vScrollBar(app.ctx, innerX + innerW - sc(10), innerY, sc(10), innerH,
                       app.setContentH, app.setScroll)
  else:
    app.setScroll = 0

  # done -> back to the editor (bottom-LEFT: the bottom-right corner is
  # where toasts appear). Pinned: always visible regardless of scroll.
  if button(app.ctx, "setdone", x + Pad, y + h - sc(38) - Pad,
            sc(104), sc(30), "Done", accent = true):
    app.view = mvEditor
  app.ctx.tooltip("setdone", "Back to the editor (Esc)")

# ------------------------------------------------------------------
# modals + toasts
# ------------------------------------------------------------------

proc drawModal(app: App, L: Layout) =
  if app.modal == mkNone: return
  DrawRectangle(0, 0, L.W, L.H, OverlayDim)
  let mw = min(sc(480), L.W - 2 * Pad)
  let mh = case app.modal
           of mkImportOpts: min(sc(240), L.H - 2 * Pad)
           of mkBehaviorPicker: min(sc(420), L.H - 2 * Pad)
           of mkExportSummary: min(sc(300), L.H - 2 * Pad)
           of mkColorEditor: min(sc(300), L.H - 2 * Pad)
           else: min(sc(190), L.H - 2 * Pad)
  let mx = (L.W - mw) div 2
  let my = (L.H - mh) div 2
  DrawRectangle(mx, my, mw, mh, BgPanel)
  DrawRectangleLinesEx(rect(mx.float32, my.float32, mw.float32, mh.float32), 2, BorderHi)
  text(app.modalTitle, mx + sc(16), my + sc(12), FontLarge, if app.modalErr: Danger else: TextMain)
  var y = my + sc(44)
  case app.modal
  of mkNone: discard
  of mkConfirmDemo:
    text(app.modalMsg, mx + sc(16), y, FontMedium, TextMain)
    y = my + mh - sc(48)
    if button(app.ctx, "md-yes", mx + mw - sc(190), y, sc(84), sc(30), "Load demo", accent = true):
      app.loadDemo()
      app.modal = mkNone
    if button(app.ctx, "md-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
      app.modal = mkNone
  of mkConfirmRestore:
    text(app.modalMsg, mx + sc(16), y, FontMedium, TextMain)
    y = my + mh - sc(48)
    if button(app.ctx, "md-restore", mx + mw - sc(200), y, sc(94), sc(30), "Restore", accent = true):
      app.doOpenProject(autosavePath())
      app.modal = mkNone
    if button(app.ctx, "md-restore-no", mx + mw - sc(96), y, sc(80), sc(30), "Discard"):
      app.modal = mkNone
  of mkMessage:
    text(app.modalMsg, mx + sc(16), y, FontMedium, TextMain)
    y = my + mh - sc(48)
    if button(app.ctx, "md-ok", mx + mw - sc(96), y, sc(80), sc(30), "OK", accent = true):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEnter or app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone
  of mkImportOpts:
    let fi = app.pendingImportPath.splitFile()
    text("File: " & truncTo(fi.name & fi.ext, mw - sc(32)), mx + sc(16), y, FontMedium, TextMain)
    y += sc(30)
    text("The PNG is quantized to one 16-colour GBA palette (index 0 = transparent)", mx + sc(16), y, FontSmall, TextDim)
    y += sc(26)
    text("and sliced into 16x16 metatiles (8 per row).", mx + sc(16), y, FontSmall, TextDim)
    y += sc(34)
    if toggle(app.ctx, "md-removeempty", mx + sc(16), y, mw - sc(32), sc(28),
              "Remove fully-transparent metatiles", app.pendingRemoveEmpty):
      app.pendingRemoveEmpty = not app.pendingRemoveEmpty
    y = my + mh - sc(48)
    if button(app.ctx, "md-import", mx + mw - sc(190), y, sc(84), sc(30), "Import", accent = true):
      app.modal = mkNone
      app.doImport()
    if button(app.ctx, "md-import-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone
  of mkExportSummary:
    for line in app.exportSummaryLines:
      let warn = line.startsWith("!")
      text(truncTo(line, mw - sc(32)), mx + sc(16), y, FontSmall, if warn: Amber else: TextMain)
      y += sc(22)
    y = my + mh - sc(48)
    if button(app.ctx, "md-exp-ok", mx + mw - sc(96), y, sc(80), sc(30), "OK", accent = true):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEnter:
      app.modal = mkNone
  of mkColorEditor:
    let i = app.colorEditIndex
    let (pr, pg, pb) = gbaToRgb8(GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB))
    DrawRectangle(mx + mw - sc(96), y - sc(6), sc(80), sc(60), color(pr, pg, pb, 255))
    DrawRectangleLinesEx(rect((mx + mw - sc(96)).float32, (y - sc(6)).float32,
                              sc(80).float32, sc(60).float32), 1, BorderHi)
    text(gbaHex24(GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB)),
         mx + mw - sc(96), y + sc(62), FontSmall, TextMain)
    text(formatBgr15(GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB)),
         mx + mw - sc(96), y + sc(78), FontSmall, TextDim)
    var ry = y
    for (label, val) in [("R", app.colorEditR), ("G", app.colorEditG), ("B", app.colorEditB)]:
      text(label & " " & $val & "/31", mx + sc(16), ry + sc(4), FontSmall, TextDim)
      var sliderVal = val
      discard slider(app.ctx, "col-" & label, mx + sc(70), ry, mw - sc(190), sc(24),
                     sliderVal, 0, 31)
      if sliderVal != val:
        case label
        of "R": app.colorEditR = sliderVal
        of "G": app.colorEditG = sliderVal
        else: app.colorEditB = sliderVal
      ry += sc(32)
    y = my + mh - sc(48)
    if button(app.ctx, "md-col-ok", mx + mw - sc(190), y, sc(84), sc(30), "Apply", accent = true):
      app.pushHistory()
      app.sheet.palette[i] = GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB)
      app.sheetTexValid = false
      app.modal = mkNone
    if button(app.ctx, "md-col-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone
  of mkBehaviorPicker:
    if textField(app.ctx, "bfilter", mx + sc(16), y, mw - sc(32), sc(28), app.behaviorFilter,
                 "filter by name or value..."):
      app.behaviorScroll = 0
    y += sc(36)
    let listH = mh - sc(44) - sc(90)
    let rowH = sc(22)
    var filtered = newSeq[int]()
    let f = app.behaviorFilter.toLowerAscii()
    for bi, b in METATILE_BEHAVIORS:
      if f.len == 0 or b.name.toLowerAscii().contains(f) or
          $b.value == f or ("0x" & b.value.toHex(2).toLowerAscii()).contains(f):
        filtered.add bi
    let visible = listH div rowH
    app.behaviorScroll = max(0, min(app.behaviorScroll, max(0, filtered.len - visible)))
    BeginScissorMode(mx + sc(14), y, mw - sc(28), listH)
    var yy = y
    for n, bi in filtered:
      let rowY = y + n * rowH - app.behaviorScroll
      if rowY < y - rowH or rowY > y + listH: continue
      let b = METATILE_BEHAVIORS[bi]
      let isHov = app.ctx.inp.mouse.pointIn(mx + sc(14), rowY, mw - sc(28), rowH)
      if isHov and not b.unused:
        DrawRectangle(mx + sc(14), rowY, mw - sc(28), rowH, HoverGlow)
      text(b.name, mx + sc(22), rowY + sc(3), FontSmall,
           if b.unused: TextFaint elif b.name == "MB_NORMAL": Accent else: TextMain)
      textR($b.value, mx + mw - sc(22), rowY + sc(3), FontSmall,
            if b.unused: TextFaint else: TextDim)
      if app.ctx.inp.leftPressed and isHov and not b.unused:
        app.pushHistory()
        app.sheet.blocks[app.selectedBlock].behavior = b.name
        app.statsDirty = true
        app.modal = mkNone
      inc yy
    EndScissorMode()
    DrawRectangleLinesEx(rect((mx + sc(14)).float32, y.float32,
                              (mw - sc(28)).float32, listH.float32), 1, Border)
    if app.ctx.inp.wheel != 0 and app.ctx.inp.mouse.pointIn(mx + sc(14), y, mw - sc(28), listH):
      app.behaviorScroll = max(0, app.behaviorScroll - int(app.ctx.inp.wheel * float32(3 * rowH)))
    y = my + mh - sc(48)
    if button(app.ctx, "md-beh-cancel", mx + mw - sc(96), y, sc(80), sc(30), "Close"):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone

proc drawToasts(app: App, L: Layout) =
  var y = L.H - StatusH - sc(44)
  for i in countdown(app.toasts.len - 1, max(0, app.toasts.len - 4)):
    let t = app.toasts[i]
    let age = GetTime() - t.born
    if age > 3.8: continue
    let alpha = if age < 3.3: 1.0 else: 1.0 - (age - 3.3) / 0.5
    let tw = MeasureText(t.msg.cstring, FontMedium.cint).int
    let tx = L.W - tw - sc(46)
    let boxW = tw + sc(24)
    let boxH = sc(30)
    DrawRectangle(tx, y, boxW, boxH,
                  color(ToastBg.r.int, ToastBg.g.int, ToastBg.b.int,
                        int(ToastBg.a.float32 * alpha)))
    DrawRectangleLinesEx(rect(tx.float32, y.float32, boxW.float32, boxH.float32), 1,
                         if t.bad: Danger else: Accent)
    let tc = if t.bad: ToastBad else: ToastOk
    DrawText(t.msg.cstring, (tx + sc(12)).cint, (y + sc(7)).cint, FontMedium.cint,
             color(tc.r.int, tc.g.int, tc.b.int, int(255'f32 * alpha)))
    dec y, sc(36)

# ------------------------------------------------------------------
# shortcuts + frame
# ------------------------------------------------------------------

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
        app.pendingImportPath = path
        app.pendingRemoveEmpty = false
        app.modal = mkImportOpts
        app.modalTitle = "Import PNG (dropped)"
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
    let bx = L.W div 2 - sc(180)
    if button(app.ctx, "hero-import", bx, L.H div 2 - sc(20), sc(120), sc(34), "Import PNG", accent = true):
      let path = openPngDialog("")
      if path.len > 0:
        app.pendingImportPath = path
        app.pendingRemoveEmpty = false
        app.modal = mkImportOpts
        app.modalTitle = "Import PNG"
    if button(app.ctx, "hero-demo", bx + sc(130), L.H div 2 - sc(20), sc(120), sc(34), "Load Demo"):
      app.loadDemo()
    if button(app.ctx, "hero-open", bx + sc(260), L.H div 2 - sc(20), sc(100), sc(34), "Open..."):
      let path = openProjectDialog("")
      if path.len > 0: app.doOpenProject(path)
    textC("or drop a .png / .tilesetproj anywhere", 0, L.H div 2 + sc(40), L.W,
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
  if gStartInSettings:
    app.view = mvSettings
  if gLoadDemoOnStart:
    app.loadDemo()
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
  if app.editTexValid: UnloadTexture(app.editTex)
  if app.sheetTexW > 0: UnloadTexture(app.sheetTex)
  CloseWindow()
