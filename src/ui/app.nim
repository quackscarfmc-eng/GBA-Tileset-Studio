## GBA Tileset Studio — native desktop application (raylib UI).
## State + frame loop + all views: header, tools/palette panel, tilesheet
## view, pixel editor, metatile properties, status bar, modals and toasts.
import std/[os, strutils, unicode, sequtils, options]
import raylib, theme, widgets, filedlg
import gts/[types, color, behaviors, sheet, demo, project, exporter, importer]

const AppVersion = "1.0.2"

type
  Toast = object
    msg: string
    born: float64
    bad: bool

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

const ZoomLevels = [16, 24, 32, 48, 64, 96, 128]

# --- GUI smoke-test hooks (used by --screenshot / build.sh --smoke) ---
var
  gScreenshotPath* = ""      # set -> TakeScreenshot(path) then exit
  gScreenshotFrame* = 30     # frame index to capture
  gLoadDemoOnStart* = false

proc newApp(): App =
  result = App(
    sheet: Tilesheet(name: "", columns: BlockColumns, rows: 1,
                     palette: newSeqWith(16, TransparentColor)),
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
# layout + drawing
# ------------------------------------------------------------------

type Layout = object
  W, H: int
  sheetX, sheetY, sheetW, sheetH: int
  editX, editY, editW, editH: int
  leftX, leftY, leftW, leftH: int
  rightX, rightY, rightW, rightH: int

proc computeLayout(): Layout =
  result.W = GetScreenWidth().int
  result.H = GetScreenHeight().int
  let centerW = result.W - LeftPanelW - RightPanelW - 4 * Pad
  let centerH = result.H - HeaderH - StatusH - 4 * Pad
  result.leftX = Pad
  result.leftY = HeaderH + Pad
  result.leftW = LeftPanelW
  result.leftH = centerH
  result.rightX = result.W - RightPanelW - Pad
  result.rightY = HeaderH + Pad
  result.rightW = RightPanelW
  result.rightH = centerH
  let editH = min(EditorH, max(150, centerH div 3))
  result.editX = LeftPanelW + 2 * Pad
  result.editY = result.H - StatusH - Pad - editH
  result.editW = centerW
  result.editH = editH
  result.sheetX = LeftPanelW + 2 * Pad
  result.sheetY = HeaderH + Pad
  result.sheetW = centerW
  result.sheetH = centerH - editH - Pad

proc drawHeader(app: App, L: Layout) =
  DrawRectangle(0, 0, L.W, HeaderH, BgPanel)
  DrawRectangle(0, HeaderH - 1, L.W, 1, Border)
  # row 1: brand + project name
  text("GBA", Pad + 2, 8, FontTitle, Accent)
  text(" TILESET STUDIO", Pad + 62, 8, FontTitle, TextMain)
  text("v" & AppVersion, Pad + 250, 12, FontSmall, TextFaint)
  var x = 310
  text("Project", x, 4, FontSmall, TextDim)
  if textField(app.ctx, "projname", x, 21, 200, 22, app.projectName, "project name"):
    discard
  if app.unsaved:
    DrawCircle((x + 210).cint, 15, 3, Amber)
    app.ctx.tooltip("projname", "unsaved changes")
  # row 2: actions
  x = Pad
  let rowY = 46
  if button(app.ctx, "import", x, rowY, 108, 21, "Import PNG", accent = true):
    let path = openPngDialog(app.lastFrameDir)
    if path.len > 0:
      app.pendingImportPath = path
      app.pendingRemoveEmpty = false
      app.modal = mkImportOpts
      app.modalTitle = "Import PNG"
  x += 116
  if button(app.ctx, "demo", x, rowY, 88, 21, "Load Demo"):
    if app.unsaved and app.sheet.blocks.len > 0:
      app.modal = mkConfirmDemo
      app.modalTitle = "Load demo tileset?"
      app.modalMsg = "You have unsaved changes - loading the demo will replace the current tileset."
    else:
      app.loadDemo()
  x += 96
  if button(app.ctx, "open", x, rowY, 74, 21, "Open..."):
    let path = openProjectDialog("")
    if path.len > 0: app.doOpenProject(path)
  x += 82
  if button(app.ctx, "save", x, rowY, 74, 21, "Save"):
    app.doSaveProject()
  x += 82
  if button(app.ctx, "export", x, rowY, 112, 21, "Export ZIP", accent = true,
            enabled = app.sheet.blocks.len > 0):
    let path = saveZipDialog(
      (if app.projectName.len > 0: app.projectName else: "tileset") & "_porymap.zip")
    if path.len > 0: app.doExport(path)
  x += 128
  # history
  let canUndo = app.past.len > 0
  let canRedo = app.future.len > 0
  if button(app.ctx, "undo", x, rowY, 56, 21, "Undo", enabled = canUndo):
    app.undo()
  app.ctx.tooltip("undo", "Undo (Ctrl+Z)")
  if button(app.ctx, "redo", x + 60, rowY, 56, 21, "Redo", enabled = canRedo):
    app.redo()
  app.ctx.tooltip("redo", "Redo (Ctrl+Y)")
  x += 124
  # zoom
  if button(app.ctx, "zoomout", x, rowY, 30, 21, "-", enabled = app.zoomIdx > 0):
    dec app.zoomIdx
  app.ctx.tooltip("zoomout", "Zoom out (-)")
  let zl = $(ZoomLevels[app.zoomIdx] div 16) & "x"
  textC(zl, x + 30, rowY + 4, 44, FontSmall, TextDim)
  if button(app.ctx, "zoomin", x + 74, rowY, 30, 21, "+", enabled = app.zoomIdx < ZoomLevels.len - 1):
    inc app.zoomIdx
  app.ctx.tooltip("zoomin", "Zoom in (+)")
  x += 112
  if toggle(app.ctx, "gridtgl", x, rowY, 66, 21, "Grid", app.showGrid):
    app.showGrid = not app.showGrid
  app.ctx.tooltip("gridtgl", "Toggle grid overlay (G)")

proc drawLeftPanel(app: App, L: Layout) =
  drawPanel(L.leftX, L.leftY, L.leftW, L.leftH)
  var y = L.leftY + Pad
  text("TOOLS", L.leftX + Pad, y, FontSmall, TextDim)
  y += 18
  let names = ["Pencil", "Eraser", "Picker", "Fill"]
  let keys = ["B", "E", "I", "F"]
  for i, n in names:
    let on = app.tool == ToolKind(i)
    if tabButton(app.ctx, "tool" & $i, L.leftX + Pad, y, L.leftW - 2 * Pad, 26,
                 n & "  " & keys[i], on):
      app.tool = ToolKind(i)
    inc y, 28
  y += 8
  text("LAYER", L.leftX + Pad, y, FontSmall, TextDim)
  y += 18
  if tabButton(app.ctx, "layerbottom", L.leftX + Pad, y, (L.leftW - 3 * Pad) div 2, 26,
               "Bottom", app.activeLayer == bottom):
    app.activeLayer = bottom
  if tabButton(app.ctx, "layertop", L.leftX + Pad + (L.leftW - 3 * Pad) div 2 + Pad, y,
               (L.leftW - 3 * Pad) div 2, 26, "Top", app.activeLayer == top):
    app.activeLayer = top
  app.ctx.tooltip("layertop", "Toggle layer (T)")
  y += 34
  text("PALETTE", L.leftX + Pad, y, FontSmall, TextDim)
  y += 18
  let sw = (L.leftW - 3 * Pad) div 2
  let sh = 26
  for i in 0 ..< 16:
    let col = i mod 2
    let row = i div 2
    let sx = L.leftX + Pad + col * (sw + Pad)
    let sy = y + row * (sh + 4)
    let c = app.sheet.palette[i]
    let (r, g, b) = gbaToRgb8(c)
    let isHot = app.ctx.hovered(sx, sy, sw, sh, "pal" & $i)
    DrawRectangle(sx.cint, sy.cint, sw.cint, sh.cint, color(r, g, b, 255))
    DrawRectangleLinesEx(rect(sx.float32, sy.float32, sw.float32, sh.float32), 1,
                         if isHot: color(255, 255, 255, 200) else: Border)
    if i == app.activeColor:
      DrawRectangleLinesEx(rect(sx.float32 - 1, sy.float32 - 1,
                                (sw + 2).float32, (sh + 2).float32), 2, Accent)
    text($i, sx + 3, sy + 3, FontSmall, if (r + g + b) div 3 > 120: TextMain else: color(10, 10, 10, 255))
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
  y += 8 * (sh + 4) + 6
  if button(app.ctx, "editpal", L.leftX + Pad, y, L.leftW - 2 * Pad, 26, "Edit color..."):
    let i = app.activeColor
    app.colorEditIndex = i
    app.colorEditOrig = app.sheet.palette[i]
    app.colorEditR = app.sheet.palette[i].r
    app.colorEditG = app.sheet.palette[i].g
    app.colorEditB = app.sheet.palette[i].b
    app.modal = mkColorEditor
    app.modalTitle = "Edit palette color " & $i
  y += 34
  if toggle(app.ctx, "transmode", L.leftX + Pad, y, L.leftW - 2 * Pad, 26,
            if app.transparentMode == checker: "Checker bg" else: "Magenta bg",
            app.transparentMode == magenta):
    app.transparentMode = if app.transparentMode == checker: magenta else: checker
    app.sheetTexValid = false

proc drawRightPanel(app: App, L: Layout) =
  drawPanel(L.rightX, L.rightY, L.rightW, L.rightH)
  var y = L.rightY + Pad
  let x = L.rightX + Pad
  let w = L.rightW - 2 * Pad
  text("METATILE", x, y, FontSmall, TextDim)
  y += 18
  let hasSel = app.selectedBlock in 0 ..< app.sheet.blocks.len
  let blk = if hasSel: some(app.sheet.blocks[app.selectedBlock]) else: none(Block)
  # preview (composite, 3x)
  drawPanel(x, y, 64, 64, sunken = true)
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
          DrawRectangle((x + 4 + px * 3).cint, (y + 4 + py * 3).cint, 3, 3,
                        color(r, g, b, 255))
  text("#" & $app.selectedBlock, x + 76, y + 4, FontLarge, TextMain)
  if blk.isSome:
    text(truncTo(if blk.get.label.len > 0: blk.get.label else: "(unlabeled)", w - 80),
         x + 76, y + 28, FontSmall, TextDim)
    text("0x" & resolveBehavior(blk.get.behavior).toHex(3), x + 76, y + 44, FontSmall, TextFaint)
  y += 74
  text("Label", x, y, FontSmall, TextDim)
  y += 16
  if hasSel and blk.isSome:
    var labelBuf = blk.get.label
    if textField(app.ctx, "blabel", x, y, w, 26, labelBuf, "METATILE_LABEL"):
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].label = labelBuf
      app.sheetTexValid = false # labels do not affect pixels; keep dirty flag sane
      app.statsDirty = true
  else:
    DrawRectangle(x.cint, y.cint, w.cint, 26, BgSunken)
  y += 34
  text("Behavior", x, y, FontSmall, TextDim)
  y += 16
  let behaviorLabel = if blk.isSome: blk.get.behavior else: "-"
  if button(app.ctx, "behavior", x, y, w, 26, truncTo(behaviorLabel, w - 30),
            enabled = hasSel):
    app.behaviorFilter = ""
    app.behaviorScroll = 0
    app.modal = mkBehaviorPicker
    app.modalTitle = "Metatile behavior"
  y += 34
  text("Layer type", x, y, FontSmall, TextDim)
  y += 16
  let layerNames = LAYER_TYPE_NAMES
  let curLayer = if blk.isSome: blk.get.layerType else: 0
  app.ctx.dropdown("layertype", x, y, w, 26, layerNames, curLayer) do (i: int):
    if hasSel:
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].layerType = i
      app.statsDirty = true
  y += 34
  text("Terrain", x, y, FontSmall, TextDim)
  y += 16
  let curTerrain = if blk.isSome: blk.get.terrain else: 0
  app.ctx.dropdown("terrain", x, y, w, 26, TERRAIN_NAMES, curTerrain) do (i: int):
    if hasSel:
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].terrain = i
      app.statsDirty = true
  y += 34
  if hasSel and blk.isSome:
    if toggle(app.ctx, "encounter", x, y, (w - Pad) div 2, 26, "Encounter",
              blk.get.encounter):
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].encounter = not blk.get.encounter
      app.statsDirty = true
    if toggle(app.ctx, "priority", x + (w - Pad) div 2 + Pad, y, (w - Pad) div 2, 26,
              "Priority", blk.get.priority):
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].priority = not blk.get.priority
  y += 34
  # flips apply to selection
  let halfW = (w - Pad) div 2
  if button(app.ctx, "fliph", x, y, halfW, 26, "Flip H"):
    app.pushHistory()
    flipSelection(app.sheet, app.selectionIndices(), h = true, v = false)
    app.sheetTexValid = false
  if button(app.ctx, "flipv", x + halfW + Pad, y, halfW, 26, "Flip V"):
    app.pushHistory()
    flipSelection(app.sheet, app.selectionIndices(), h = false, v = true)
    app.sheetTexValid = false
  y += 32
  if button(app.ctx, "dup", x, y, halfW, 26, "Duplicate"):
    app.pushHistory()
    discard duplicateBlock(app.sheet, app.selectedBlock)
    app.sheetTexValid = false
    app.statsDirty = true
  if button(app.ctx, "addrow", x + halfW + Pad, y, halfW, 26, "+ Blank row"):
    app.pushHistory()
    addBlankRow(app.sheet)
    app.sheetTexValid = false
    app.statsDirty = true
  y += 32
  if button(app.ctx, "delblock", x, y, w, 26, "Delete metatile(s)", danger = true,
            enabled = app.selectionIndices().len > 0):
    app.deleteSelected(erasePixelsOnly = false)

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
      app.scrollY -= int(app.ctx.inp.wheel * 48)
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
                    if c mod 2 == 0: color(30, 38, 48, 200) else: color(24, 30, 38, 200))
    for r in 0 .. app.sheet.rows:
      let gy = drawY + r * zoom
      DrawRectangle(innerX.cint, gy.cint, innerW.cint, 1,
                    if r mod 2 == 0: color(30, 38, 48, 200) else: color(24, 30, 38, 200))
    if zoom >= 48:
      for c in 0 .. app.sheet.columns * 2:
        let gx = drawX + c * (zoom div 2)
        DrawRectangle(gx.cint, innerY.cint, 1, innerH.cint, color(20, 25, 32, 160))
      for r in 0 .. app.sheet.rows * 2:
        let gy = drawY + r * (zoom div 2)
        DrawRectangle(innerX.cint, gy.cint, innerW.cint, 1, color(20, 25, 32, 160))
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
  if contentH > innerH:
    discard vScrollBar(app.ctx, innerX + innerW - 10, innerY, 10, innerH,
                       contentH, app.scrollY)
  if contentW > innerW:
    discard hScrollBar(app.ctx, innerX, innerY + innerH - 10, innerW - (if contentH > innerH: 10 else: 0),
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
  let z = app.editorZoom
  let canvasW = BlockPx * z
  let cx = L.editX + Pad + 190
  let cy = L.editY + (L.editH - canvasW) div 2
  # title
  text("PIXEL EDITOR", L.editX + Pad, L.editY + 8, FontSmall, TextDim)
  let hasSel = app.selectedBlock in 0 ..< app.sheet.blocks.len
  if not hasSel:
    textC("select a metatile in the sheet view", L.editX, L.editY + L.editH div 2,
          L.editW, FontMedium, TextFaint)
    return
  let blk = app.sheet.blocks[app.selectedBlock]
  text("metatile #" & $app.selectedBlock &
    (if blk.label.len > 0: "  " & blk.label else: ""),
    L.editX + Pad, L.editY + 26, FontMedium, TextMain)
  text(truncTo("editing " & (if app.activeLayer == bottom: "bottom" else: "top") &
    " layer | " & $ToolKind(app.tool), 178, FontSmall), L.editX + Pad, L.editY + 46, FontSmall, TextDim)
  text("left: apply tool", L.editX + Pad, L.editY + L.editH - 40, FontSmall, TextFaint)
  text("right: erase", L.editX + Pad, L.editY + L.editH - 26, FontSmall, TextFaint)
  # canvas
  DrawRectangle(cx.cint, cy.cint, canvasW.cint, canvasW.cint, BgSunken)
  DrawTexturePro(app.editTex, rect(0, 0, 16, 16),
                 rect(cx.float32, cy.float32, canvasW.float32, canvasW.float32),
                 v2(0, 0), 0, color(255, 255, 255, 255))
  if app.showGrid:
    for i in 0 .. 16:
      DrawRectangle((cx + i * z).cint, cy.cint, 1, canvasW.cint, color(18, 23, 30, 220))
      DrawRectangle(cx.cint, (cy + i * z).cint, canvasW.cint, 1, color(18, 23, 30, 220))
    # 8x8 quadrant lines stronger
    for i in [0, 8, 16]:
      DrawRectangle((cx + i * z).cint, cy.cint, 1, canvasW.cint, color(8, 10, 14, 255))
      DrawRectangle(cx.cint, (cy + i * z).cint, canvasW.cint, 1, color(8, 10, 14, 255))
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
                              z.float32, z.float32), 1, color(255, 255, 255, 180))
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
    text("(" & $px & "," & $py & ") idx " & $val, cx, cy + canvasW + 6, FontSmall, TextDim)
  # editor zoom buttons (right of canvas)
  let zx = cx + canvasW + 16
  if button(app.ctx, "edzoomout", zx, cy, 28, 28, "-", enabled = app.editorZoom > 6):
    dec app.editorZoom
  if button(app.ctx, "edzoomin", zx, cy + 32, 28, 28, "+", enabled = app.editorZoom < 24):
    inc app.editorZoom
  if toggle(app.ctx, "edghost", zx, cy + 68, 72, 26, "Ghost",
            app.ghostInactive):
    app.ghostInactive = not app.ghostInactive
  # layer quick-toggle
  if tabButton(app.ctx, "edbottom", zx, cy + 100, 72, 26, "Bottom",
               app.activeLayer == bottom):
    app.activeLayer = bottom
  if tabButton(app.ctx, "edtop", zx, cy + 128, 72, 26, "Top",
               app.activeLayer == top):
    app.activeLayer = top

proc drawStatusBar(app: App, L: Layout) =
  DrawRectangle(0, L.H - StatusH, L.W, StatusH, BgPanel)
  DrawRectangle(0, (L.H - StatusH - 1).cint, L.W, 1, Border)
  let hints = "B/E/I/F tools | T layer | G grid | C/V/X clipboard | Del delete | Shift+Del clear | Ctrl+Z/Y history | Ctrl+S save"
  let hintsW = MeasureText(hints.cstring, FontSmall.cint).int
  if app.statsCache.len > 0:
    let stats = app.statsCache.join("   |   ")
    let avail = L.W - Pad * 2 - hintsW - 24
    text(truncTo(stats, avail, FontSmall), Pad, L.H - StatusH + 6, FontSmall, TextDim)
  else:
    text("empty project", Pad, L.H - StatusH + 6, FontSmall, TextFaint)
  textR(hints, L.W - Pad, L.H - StatusH + 6, FontSmall, TextFaint)

# ------------------------------------------------------------------
# modals + toasts
# ------------------------------------------------------------------

proc drawModal(app: App, L: Layout) =
  if app.modal == mkNone: return
  DrawRectangle(0, 0, L.W, L.H, color(0, 0, 0, 160))
  let mw = 480
  let mh = case app.modal
           of mkImportOpts: 240
           of mkBehaviorPicker: 420
           of mkExportSummary: 300
           of mkColorEditor: 300
           else: 190
  let mx = (L.W - mw) div 2
  let my = (L.H - mh) div 2
  DrawRectangle(mx.cint, my.cint, mw.cint, mh.cint, BgPanel)
  DrawRectangleLinesEx(rect(mx.float32, my.float32, mw.float32, mh.float32), 2, BorderHi)
  text(app.modalTitle, mx + 16, my + 12, FontLarge, if app.modalErr: Danger else: TextMain)
  var y = my + 44
  case app.modal
  of mkNone: discard
  of mkConfirmDemo:
    var wrapped = app.modalMsg
    text(wrapped, mx + 16, y, FontMedium, TextMain)
    y = my + mh - 48
    if button(app.ctx, "md-yes", mx + mw - 190, y, 84, 30, "Load demo", accent = true):
      app.loadDemo()
      app.modal = mkNone
    if button(app.ctx, "md-no", mx + mw - 96, y, 80, 30, "Cancel"):
      app.modal = mkNone
  of mkConfirmRestore:
    text(app.modalMsg, mx + 16, y, FontMedium, TextMain)
    y = my + mh - 48
    if button(app.ctx, "md-restore", mx + mw - 200, y, 94, 30, "Restore", accent = true):
      app.doOpenProject(autosavePath())
      app.modal = mkNone
    if button(app.ctx, "md-restore-no", mx + mw - 96, y, 80, 30, "Discard"):
      app.modal = mkNone
  of mkMessage:
    text(app.modalMsg, mx + 16, y, FontMedium, TextMain)
    y = my + mh - 48
    if button(app.ctx, "md-ok", mx + mw - 96, y, 80, 30, "OK", accent = true):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEnter or app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone
  of mkImportOpts:
    let fi = app.pendingImportPath.splitFile()
    text("File: " & truncTo(fi.name & fi.ext, mw - 32), mx + 16, y, FontMedium, TextMain)
    y += 30
    text("The PNG is quantized to one 16-colour GBA palette (index 0 = transparent)", mx + 16, y, FontSmall, TextDim)
    y += 26
    text("and sliced into 16x16 metatiles (8 per row).", mx + 16, y, FontSmall, TextDim)
    y += 34
    app.pendingRemoveEmpty = toggle(app.ctx, "md-removeempty", mx + 16, y, mw - 32, 28,
                                    "Remove fully-transparent metatiles", app.pendingRemoveEmpty)
    y = my + mh - 48
    if button(app.ctx, "md-import", mx + mw - 190, y, 84, 30, "Import", accent = true):
      app.modal = mkNone
      app.doImport()
    if button(app.ctx, "md-import-no", mx + mw - 96, y, 80, 30, "Cancel"):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone
  of mkExportSummary:
    for line in app.exportSummaryLines:
      let warn = line.startsWith("!")
      text(truncTo(line, mw - 32), mx + 16, y, FontSmall, if warn: Amber else: TextMain)
      y += 22
    y = my + mh - 48
    if button(app.ctx, "md-exp-ok", mx + mw - 96, y, 80, 30, "OK", accent = true):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEnter:
      app.modal = mkNone
  of mkColorEditor:
    let i = app.colorEditIndex
    let (pr, pg, pb) = gbaToRgb8(GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB))
    DrawRectangle((mx + mw - 96).cint, (y - 6).cint, 80, 60, color(pr, pg, pb, 255))
    DrawRectangleLinesEx(rect((mx + mw - 96).float32, (y - 6).float32, 80, 60), 1, BorderHi)
    text(gbaHex24(GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB)),
         mx + mw - 96, y + 62, FontSmall, TextMain)
    text(formatBgr15(GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB)),
         mx + mw - 96, y + 78, FontSmall, TextDim)
    var ry = y
    for (label, val) in [("R", app.colorEditR), ("G", app.colorEditG), ("B", app.colorEditB)]:
      text(label & " " & $val & "/31", mx + 16, ry + 4, FontSmall, TextDim)
      var sliderVal = val
      discard slider(app.ctx, "col-" & label, mx + 70, ry, mw - 190, 24,
                     sliderVal, 0, 31)
      if sliderVal != val:
        case label
        of "R": app.colorEditR = sliderVal
        of "G": app.colorEditG = sliderVal
        else: app.colorEditB = sliderVal
      ry += 32
    y = my + mh - 48
    if button(app.ctx, "md-col-ok", mx + mw - 190, y, 84, 30, "Apply", accent = true):
      app.pushHistory()
      app.sheet.palette[i] = GbaColor(r: app.colorEditR, g: app.colorEditG, b: app.colorEditB)
      app.sheetTexValid = false
      app.modal = mkNone
    if button(app.ctx, "md-col-no", mx + mw - 96, y, 80, 30, "Cancel"):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone
  of mkBehaviorPicker:
    if textField(app.ctx, "bfilter", mx + 16, y, mw - 32, 28, app.behaviorFilter,
                 "filter by name or value..."):
      app.behaviorScroll = 0
    y += 36
    let listH = mh - 44 - 90
    let rowH = 22
    var filtered = newSeq[int]()
    let f = app.behaviorFilter.toLowerAscii()
    for bi, b in METATILE_BEHAVIORS:
      if f.len == 0 or b.name.toLowerAscii().contains(f) or
          $b.value == f or ("0x" & b.value.toHex(2).toLowerAscii()).contains(f):
        filtered.add bi
    let visible = listH div rowH
    app.behaviorScroll = max(0, min(app.behaviorScroll, max(0, filtered.len - visible)))
    BeginScissorMode((mx + 14).cint, y.cint, (mw - 28).cint, listH.cint)
    var yy = y
    for n, bi in filtered:
      let rowY = y + n * rowH - app.behaviorScroll
      if rowY < y - rowH or rowY > y + listH: continue
      let b = METATILE_BEHAVIORS[bi]
      let isHov = app.ctx.inp.mouse.pointIn(mx + 14, rowY, mw - 28, rowH)
      if isHov and not b.unused:
        DrawRectangle((mx + 14).cint, rowY.cint, (mw - 28).cint, rowH.cint, HoverGlow)
      text(b.name, mx + 22, rowY + 3, FontSmall,
           if b.unused: TextFaint elif b.name == "MB_NORMAL": Accent else: TextMain)
      textR($b.value, mx + mw - 22, rowY + 3, FontSmall,
            if b.unused: TextFaint else: TextDim)
      if app.ctx.inp.leftPressed and isHov and not b.unused:
        app.pushHistory()
        app.sheet.blocks[app.selectedBlock].behavior = b.name
        app.statsDirty = true
        app.modal = mkNone
      inc yy
    EndScissorMode()
    DrawRectangleLinesEx(rect((mx + 14).float32, y.float32,
                              (mw - 28).float32, listH.float32), 1, Border)
    if app.ctx.inp.wheel != 0 and app.ctx.inp.mouse.pointIn(mx + 14, y, mw - 28, listH):
      app.behaviorScroll = max(0, app.behaviorScroll - int(app.ctx.inp.wheel * float32(3 * rowH)))
    y = my + mh - 48
    if button(app.ctx, "md-beh-cancel", mx + mw - 96, y, 80, 30, "Close"):
      app.modal = mkNone
    if app.ctx.inp.keyPressed == KeyEscape:
      app.modal = mkNone

proc drawToasts(app: App, L: Layout) =
  var y = L.H - StatusH - 44
  for i in countdown(app.toasts.len - 1, max(0, app.toasts.len - 4)):
    let t = app.toasts[i]
    let age = GetTime() - t.born
    if age > 3.8: continue
    let alpha = if age < 3.3: 1.0 else: 1.0 - (age - 3.3) / 0.5
    let tw = MeasureText(t.msg.cstring, FontMedium.cint).int
    let tx = L.W - tw - 46
    DrawRectangle(tx.cint, y.cint, (tw + 24).cint, 30,
                  color(16, 22, 28, int(230 * alpha)))
    DrawRectangleLinesEx(rect(tx.float32, y.float32, (tw + 24).float32, 30), 1,
                         if t.bad: Danger else: Accent)
    DrawText(t.msg.cstring, (tx + 12).cint, (y + 7).cint, FontMedium.cint,
             if t.bad: color(248, 130, 130, int(255 * alpha))
             else: color(180, 240, 214, int(255 * alpha)))
    dec y, 36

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

proc frame(app: App) =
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
  app.ctx.inp = inp
  app.ctx.time = GetTime()
  app.ctx.hot = ""
  app.ctx.popups.setLen(0)

  handleDroppedFiles(app)
  handleShortcuts(app)
  app.updateStats()
  if not app.sheetTexValid:
    app.buildSheetTexture()
  app.buildEditorTexture()

  let L = computeLayout()
  BeginDrawing()
  ClearBackground(BgDeep)
  if app.sheet.blocks.len == 0 and app.modal == mkNone:
    # empty-state hero
    textC("GBA TILESET STUDIO", 0, L.H div 2 - 140, L.W, FontTitle, Accent)
    textC("Design 16x16 metatiles for pokeemerald / Porymap - natively, in a single binary.",
          0, L.H div 2 - 100, L.W, FontMedium, TextDim)
    let bx = L.W div 2 - 180
    if button(app.ctx, "hero-import", bx, L.H div 2 - 20, 120, 34, "Import PNG", accent = true):
      let path = openPngDialog("")
      if path.len > 0:
        app.pendingImportPath = path
        app.pendingRemoveEmpty = false
        app.modal = mkImportOpts
        app.modalTitle = "Import PNG"
    if button(app.ctx, "hero-demo", bx + 130, L.H div 2 - 20, 120, 34, "Load Demo"):
      app.loadDemo()
    if button(app.ctx, "hero-open", bx + 260, L.H div 2 - 20, 100, 34, "Open..."):
      let path = openProjectDialog("")
      if path.len > 0: app.doOpenProject(path)
    textC("or drop a .png / .tilesetproj anywhere", 0, L.H div 2 + 40, L.W,
          FontSmall, TextFaint)
    if app.past.len > 0:
      textC("(undo available - Ctrl+Z restores your previous tileset)",
            0, L.H div 2 + 64, L.W, FontSmall, TextFaint)
  else:
    drawHeader(app, L)
    drawLeftPanel(app, L)
    drawRightPanel(app, L)
    drawSheetView(app, L)
    drawPixelEditor(app, L)
    drawStatusBar(app, L)
  drawModal(app, L)
  # deferred popup layer (open dropdown lists)
  for p in app.ctx.popups:
    p()
  drawToasts(app, L)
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
