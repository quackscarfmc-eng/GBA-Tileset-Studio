# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
# Smart colour grouping dialog (P3-1): preview-then-apply. The analysis runs
# on the groups worker thread; the dialog renders the report (group table
# with colour unions, hi-colour flags, slot pressure), a threshold slider
# with live re-preview, group renaming and the merge log. Applying is ONE
# undoable operation; manual per-block reassignment lives in the right panel.

proc drawGroupsDialog(app: App, L: Layout) =
  ## Height keeps a toast-zone margin at the bottom so the footer buttons
  ## never collide with toast messages at large UI scales.
  let mw = min(sc(600), L.W - 2 * Pad)
  let mh = min(sc(520), L.H - 2 * Pad - sc(100))
  let mx = (L.W - mw) div 2
  let my = (L.H - mh) div 2
  DrawRectangle(mx, my, mw, mh, BgPanel)
  DrawRectangleLinesEx(rect(mx.float32, my.float32, mw.float32, mh.float32), 2, BorderHi)
  text("Smart colour grouping", mx + sc(16), my + sc(12), FontLarge, TextMain)
  text("Clusters blocks that share colour sets and gives each group its own",
       mx + sc(16), my + sc(34), FontSmall, TextDim)
  text("EXACT palette - pixels are never rewritten.",
       mx + sc(16), my + sc(48), FontSmall, TextDim)

  # ---- threshold slider + analyse ----
  var y = my + sc(68)
  text("Merge threshold (dE00)", mx + sc(16), y, FontSmall, TextDim)
  textR("dE00 <= " & $app.groupsThreshold, mx + mw - sc(112), y, FontSmall, TextMain)
  if button(app.ctx, "grp-analyse", mx + mw - sc(96), y - sc(4), sc(80), sc(22),
            "Analyse"):
    app.groupsPendingThreshold = app.groupsThreshold
    if not app.groupsJob.running:
      let t = app.groupsPendingThreshold
      app.groupsPendingThreshold = -1
      app.groupsHavePreview = false
      startGroupsJob(app, t)
  app.ctx.tooltip("grp-analyse", "Re-run the clustering now")
  y += sc(18)
  if slider(app.ctx, "grp-threshold", mx + sc(16), y, mw - sc(32), sc(18),
            app.groupsThreshold, 2, 40):
    app.groupsPendingThreshold = app.groupsThreshold
  app.ctx.tooltip("grp-threshold",
    "Ranks which groups merge first. Merging only ever happens when the " &
    "combined colours still fit one palette - every setting is lossless")
  y += sc(28)

  # ---- preview state ----
  if app.groupsJob.running and not app.groupsHavePreview:
    let sweep = (int(GetTime() * 90.0) mod (mw - sc(32)) + (mw - sc(32))) mod (mw - sc(32))
    DrawRectangle(mx + sc(16), y, mw - sc(32), sc(10), BgSunken)
    DrawRectangle(mx + sc(16) + max(0, sweep - sc(80)), y, sc(80), sc(10), Accent)
    y += sc(22)
    text("Analysing block colours...", mx + sc(16), y, FontSmall, TextDim)
    y += sc(20)
  elif not app.groupsHavePreview:
    text("Move the threshold or press Analyse", mx + sc(16), y, FontSmall, TextFaint)
    y += sc(20)
  else:
    # summary badges
    let nGroups = app.groupsPreview.len
    let hiGroups = app.groupsPreview.countIt(opaqueCount(it.palette) > OpaqueColorsPerPalette)
    text($nGroups & (if nGroups == 1: " group" else: " groups"),
         mx + sc(16), y, FontMedium, TextMain)
    var bx = mx + sc(16) + sc(90)
    text($app.sheet.blocks.len & " blocks", bx, y, FontSmall, TextDim)
    bx += sc(70)
    text("lossless", bx, y, FontSmall, TextMain)
    if hiGroups > 0:
      bx += sc(64)
      text($hiGroups & " hi-colour", bx, y, FontSmall, Amber)
    y += sc(18)

    # ---- block preview grid (chips) — scrollable, culled to the viewport ----
    let gridX = mx + sc(16)
    let gridW = mw - sc(32)
    let cell = sc(24)
    let gap = sc(2)
    let perRow = max(1, (gridW + gap) div (cell + gap))
    let rows = ceilDiv(app.sheet.blocks.len, perRow)
    let gridH = min(sc(120), rows * (cell + gap))
    # assignment: block id -> preview group index
    var assign = initTable[int, int]()
    for gi, g in app.groupsPreview:
      for idv in g.blockIds: assign[idv] = gi
    var gridScroll = app.groupsGridScroll
    DrawRectangle(gridX, y, gridW, gridH, BgSunken)
    BeginScissorMode(gridX.cint, y.cint, gridW.cint, gridH.cint)
    let innerY = y + sc(2)
    for bi, b in app.sheet.blocks:
      let row = bi div perRow
      let col = bi mod perRow
      let cy = innerY + row * (cell + gap) - gridScroll
      if cy + cell < y or cy > y + gridH: continue    # cull outside the clip
      let cx = gridX + sc(2) + col * (cell + gap)
      # block raster straight from the sheet texture
      let texCol = (b.id mod app.sheet.columns) * BlockPx
      let texRow = (b.id div app.sheet.columns) * BlockPx
      DrawTexturePro(app.sheetTex,
        rect(texCol.float32, texRow.float32, BlockPx.float32, BlockPx.float32),
        rect(cx.float32, cy.float32, cell.float32, cell.float32),
        v2(0, 0), 0, color(255, 255, 255, 255))
      # group chip (bottom-left corner)
      let gi = assign.getOrDefault(b.id, 0)
      DrawRectangle(cx, cy + cell - sc(6), sc(6), sc(6), groupChipColor(gi))
    EndScissorMode()
    if rows * (cell + gap) > gridH:
      discard vScrollBar(app.ctx, gridX + gridW - sc(8), y, sc(8), gridH,
                         rows * (cell + gap), gridScroll)
    app.groupsGridScroll = gridScroll
    app.ctx.tooltip("grp-grid",
      "Every metatile with its group chip colour - the assignment Apply will make")
    y += gridH + sc(10)

    # ---- group rows (scrollable; the exact engine may produce many) ----
    let listH = (my + mh - sc(96)) - y
    var listScroll = app.groupsListScroll
    var contentH = sc(4)
    for g in app.groupsPreview: contentH += sc(30)
    if app.groupsReport.mergeLog.len > 0:
      contentH += sc(24) + (if app.groupsLogOpen: sc(16) * app.groupsReport.mergeLog.len else: 0)
    contentH += sc(4)
    DrawRectangle(mx + sc(12), y, mw - sc(24), listH, BgSunken)
    BeginScissorMode((mx + sc(12)).cint, y.cint, (mw - sc(24)).cint, listH.cint)
    var ry = y + sc(4) - listScroll
    for gi, g in app.groupsPreview:
      if ry + sc(28) >= y and ry <= y + listH:
        let colors = g.palette.len - 1
        let hi = colors > OpaqueColorsPerPalette
        # chip dot
        DrawRectangle(mx + sc(18), ry + sc(7), sc(12), sc(12), groupChipColor(gi))
        # rename field
        if gi < app.groupsNames.len:
          if textField(app.ctx, "grp-name-" & $gi, mx + sc(36), ry + sc(3),
                       sc(150), sc(22), app.groupsNames[gi], "group name"):
            discard
        # blocks + colour count badges
        textR($g.blockIds.len & " blk", mx + sc(232), ry + sc(8), FontSmall, TextDim)
        textR($colors & "c" & (if hi: " !" else: ""), mx + sc(288), ry + sc(8),
              FontSmall, if hi: Amber else: TextDim)
        # palette swatch strip (first 16 entries)
        var sx = mx + sc(300)
        for ci in 1 ..< min(17, g.palette.len):
          let c = g.palette[ci]
          DrawRectangle(sx, ry + sc(5), sc(8), sc(14),
                        color(uint8(c.r * 8), uint8(c.g * 8), uint8(c.b * 8), 255))
          inc sx, sc(9)
        if g.palette.len > 17:
          text("+" & $(g.palette.len - 17), sx, ry + sc(8), FontSmall, TextDim)
      ry += sc(30)
    # merge log (expandable)
    if app.groupsReport.mergeLog.len > 0:
      if ry + sc(22) >= y and ry <= y + listH:
        if button(app.ctx, "grp-log", mx + sc(18), ry, mw - sc(48), sc(20),
                  (if app.groupsLogOpen: "v " else: "> ") & "Merge log (" &
                  $app.groupsReport.mergeLog.len & ")"):
          app.groupsLogOpen = not app.groupsLogOpen
      ry += sc(24)
      if app.groupsLogOpen:
        for line in app.groupsReport.mergeLog:
          if ry + sc(14) >= y and ry <= y + listH:
            text(truncTo(line, mw - sc(64)), mx + sc(26), ry, FontSmall, TextDim)
          ry += sc(16)
    EndScissorMode()
    if contentH > listH:
      discard vScrollBar(app.ctx, mx + mw - sc(22), y, sc(8), listH,
                         contentH, listScroll)
    app.groupsListScroll = listScroll
    y = my + mh - sc(88)

    # ---- overflow warning (honest, never silently resolved) ----
    if app.groupsReport.overflow:
      DrawRectangle(mx + sc(12), y - sc(40), mw - sc(24), sc(36), Amber)
      textC($app.groupsPreview.len & " exact groups - GBA has 16 palette slots." &
            " The studio keeps ALL of them;", mx + sc(16), y - sc(36), mw - sc(32),
            FontSmall, color(30, 20, 0, 255))
      textC("export maps slots explicitly (or export groups as separate tilesets).",
            mx + sc(16), y - sc(22), mw - sc(32), FontSmall, color(30, 20, 0, 255))

  # ---- footer ----
  let fy = my + mh - sc(46)
  if app.sheet.groups.len > 0:
    if button(app.ctx, "grp-clear", mx + sc(16), fy, sc(110), sc(30),
              "Clear groups", danger = true):
      app.clearGroupsDialog()
    app.ctx.tooltip("grp-clear",
      "Remap every grouped block back to the primary palette (undoable)")
  if button(app.ctx, "grp-cancel", mx + mw - sc(196), fy, sc(88), sc(30), "Cancel"):
    app.modal = mkNone
  if button(app.ctx, "grp-apply", mx + mw - sc(100), fy, sc(84), sc(30),
            "Apply", accent = true, enabled = app.groupsHavePreview):
    app.applyGroupsDialog()
  app.ctx.tooltip("grp-apply",
    "Apply the previewed groups (with edited names) as one undoable step")
  if app.ctx.inp.keyPressed == KeyEscape:
    app.modal = mkNone
