# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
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
  # recent projects (P2-4): dropdown right of the project name field
  if app.settings.recentFiles.len > 0:
    let recents = app.settings.recentFiles.mapIt(it.splitFile().name & it.splitFile().ext)
    if button(app.ctx, "recent", x + sc(214), sc(21), sc(74), sc(22), "Recent"):
      discard
    app.ctx.tooltip("recent", "Recently opened projects")
    app.ctx.dropdown("recentlist", x + sc(214), sc(44), sc(220), sc(22),
                     recents, 0) do (i: int):
      if i < app.settings.recentFiles.len:
        app.doOpenProject(app.settings.recentFiles[i])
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
  if button(app.ctx, "import", x, rowY, sc(108), sc(21), "Import...", accent = true):
    let path = openTilesheetDialog(app.lastFrameDir)
    if path.len > 0:
      app.pendingImportPath = path
      app.pendingRemoveEmpty = false
      app.importMode = imIndex     # classic single-palette import (default)
      app.importSelC0 = -1        # clear any prefab selection
      app.importPrefabName = ""
      app.loadImportPreview()
      app.modal = mkImportOpts
      app.modalTitle = if path.toLowerAscii().endsWith(".zip"): "Import Porymap ZIP" else: "Import PNG"
  app.ctx.tooltip("import", "Import a PNG tilesheet or a Porymap ZIP (drag & drop works too)")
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
    app.pendingGroupSplit = false
    app.pendingPrefabsJson = app.prefabLibrary.len > 0
    app.modal = mkExportOpts
    app.modalTitle = "Export Porymap ZIP"
  app.ctx.tooltip("export", "Porymap tileset ZIP options and save")
  x += sc(128)
  # smart colour grouping (P3-1)
  rowWrap(sc(78))
  if button(app.ctx, "groups", x, rowY, sc(78), sc(21), "Groups",
            enabled = app.sheet.blocks.len > 0):
    app.openGroupsDialog()
  app.ctx.tooltip("groups",
    "Smart colour grouping: cluster blocks into exact per-group palettes (lossless), with preview, rename and slot pressure")
  x += sc(86)
  # v2.1 GBA sub-tilesets: carve pokeemerald-sized tilesets out of a big sheet
  rowWrap(sc(100))
  if button(app.ctx, "subtilesets", x, rowY, sc(100), sc(21), "Sub-tilesets",
            enabled = app.sheet.blocks.len > 0):
    app.openSubTilesetBuilder()
  app.ctx.tooltip("subtilesets",
    "Carve 512-metatile GBA-sized tilesets out of the big sheet by selecting " &
    "metatiles - the source layout is never modified, unlimited sub-tilesets")
  x += sc(108)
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
