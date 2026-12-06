# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
# v2.1 GBA sub-tileset builder: select metatiles on the source grid (click /
# drag-paint), watch the live GBA budgets (512 metatiles / 1024 subtiles /
# 16 palette slots), and copy the selection into any number of smaller
# sub-tilesets. The grid shows the sheet's ORIGINAL layout (sheet.columns
# metatiles per row, like the sheet view and the prefab-capture grid), so
# what you select is exactly what you see in the editor. The SOURCE sheet
# is never modified — blocks are copied in sheet order, so the imported
# layout stays exactly as it was.

proc drawSubTilesetsDialog(app: App, L: Layout) =
  let mw = min(sc(780), L.W - 2 * Pad)
  let mh = min(sc(560), L.H - 2 * Pad - sc(80))   # toast-zone margin
  let mx = (L.W - mw) div 2
  let my = (L.H - mh) div 2
  DrawRectangle(mx, my, mw, mh, BgPanel)
  DrawRectangleLinesEx(rect(mx.float32, my.float32, mw.float32, mh.float32), 2, BorderHi)
  text("GBA sub-tilesets", mx + sc(16), my + sc(12), FontLarge, TextMain)
  text("Copy metatiles into pokeemerald-sized tilesets (max " &
       $MaxMetatilesPerSegment & " metatiles / " & $MaxTilesPerSegment &
       " subtiles / " & $MaxColorGroups & " palettes) -",
       mx + sc(16), my + sc(34), FontSmall, TextDim)
  text("the source sheet keeps its layout, untouched. Create as many as you need.",
       mx + sc(16), my + sc(48), FontSmall, TextDim)

  # ---- left: the source grid --------------------------------------
  let leftX = mx + sc(16)
  let leftY = my + sc(64)
  let leftW = (mw * 58) div 100 - sc(24)
  let leftH = mh - sc(64) - sc(52)
  let srcName = if app.projectName.len > 0: app.projectName else: app.sheet.name
  text("SOURCE: " & truncTo(srcName, leftW - sc(220)) & " (" &
       $app.sheet.blocks.len & " metatiles)", leftX, leftY, FontSmall, TextMain)
  # select all / none / invert
  let sw3 = sc(56)
  if button(app.ctx, "sub-all", leftX + leftW - 3 * sw3 - sc(12), leftY - sc(4),
            sw3, sc(20), "All"):
    app.subSelectAll()
  if button(app.ctx, "sub-none", leftX + leftW - 2 * sw3 - sc(8), leftY - sc(4),
            sw3, sc(20), "None"):
    app.subClearSelection()
  if button(app.ctx, "sub-inv", leftX + leftW - sw3 - sc(4), leftY - sc(4),
            sw3, sc(20), "Invert"):
    app.subInvertSelection()
  let gridY = leftY + sc(24)
  let gridH = leftH - sc(24)
  DrawRectangle(leftX, gridY, leftW, gridH, BgSunken)
  # ORIGINAL SHEET LAYOUT: `sheet.columns` metatiles per row, every cell at
  # its true sheet position — the same layout the sheet view and the import
  # dialog's prefab-capture grid show. The old builder re-flowed blocks to
  # fill the panel width, so the metatile you clicked could sit somewhere
  # else in the real sheet; selection has to match what you see in-editor.
  let columns = max(1, app.sheet.columns)
  let gap = sc(2)
  let fitCell = ((leftW - sc(8) - gap) div columns) - gap
  let cell = max(sc(12), min(sc(30), fitCell))   # readable minimum, sane cap
  let stride = cell + gap
  let rows = ceilDiv(app.sheet.blocks.len, columns)
  let contentH = rows * stride
  let contentW = columns * stride
  var scroll = app.subScroll
  var scrollX = app.subScrollX
  # wheel scrolls vertically (hover only); when the sheet fits vertically
  # but is wider than the panel, the wheel scrolls horizontally instead
  if app.ctx.inp.wheel != 0 and
      app.ctx.inp.mouse.pointIn(leftX, gridY, leftW, gridH):
    if contentH > gridH - sc(8):
      scroll = max(0, min(max(0, contentH - gridH + sc(4)),
        scroll - int(app.ctx.inp.wheel * float32(3 * stride))))
    elif contentW > leftW - sc(8):
      scrollX = max(0, min(max(0, contentW - leftW + sc(4)),
        scrollX - int(app.ctx.inp.wheel * float32(3 * stride))))
  BeginScissorMode(leftX.cint, gridY.cint, leftW.cint, gridH.cint)
  # hover: invert the layout directly (floor-div keeps the margins outside)
  var hoverCell = -1
  if app.ctx.inp.mouse.pointIn(leftX, gridY, leftW, gridH):
    let hcol = divFloor(int(app.ctx.inp.mouse.x) - (leftX + sc(4) - scrollX),
                        stride)
    let hrow = divFloor(int(app.ctx.inp.mouse.y) - (gridY + sc(4) - scroll),
                        stride)
    if hcol >= 0 and hcol < columns and hrow >= 0:
      let hidx = hrow * columns + hcol
      if hidx < app.sheet.blocks.len: hoverCell = hidx
  # draw only the visible rows of the ORIGINAL layout; the texture rect is
  # the cell's true sheet position, so the raster is a 1:1 mapping
  let firstRow = max(0, divFloor(scroll - sc(4), stride))
  let lastRow = min(rows - 1, (scroll + gridH) div stride + 1)
  for row in firstRow .. lastRow:
    let cy = gridY + sc(4) + row * stride - scroll
    block rowLoop:
      for col in 0 ..< columns:
        let bi = row * columns + col
        if bi >= app.sheet.blocks.len: break rowLoop
        let cx = leftX + sc(4) + col * stride - scrollX
        if cx + cell < leftX or cx > leftX + leftW: continue   # h cull
        DrawTexturePro(app.sheetTex,
          rect((col * BlockPx).float32, (row * BlockPx).float32,
               BlockPx.float32, BlockPx.float32),
          rect(cx.float32, cy.float32, cell.float32, cell.float32),
          v2(0, 0), 0, color(255, 255, 255, 255))
        let sel = bi < app.subSel.len and app.subSel[bi]
        if sel:
          DrawRectangle(cx, cy, cell, cell, SelectionGlow)
        let hov = bi == hoverCell
        DrawRectangleLinesEx(rect(cx.float32, cy.float32, cell.float32, cell.float32),
                             if sel: 2 else: 1,
                             if sel: Accent elif hov: BorderHi else: Border)
        # group chip (bottom-left, like the groups dialog)
        if app.sheet.blocks[bi].palette > 0 and app.sheet.groups.len > 0:
          DrawRectangle(cx, cy + cell - sc(6), sc(6), sc(6),
                        groupChipColor(app.sheet.blocks[bi].palette))
  EndScissorMode()
  if contentH > gridH - sc(8):
    discard vScrollBar(app.ctx, leftX + leftW - sc(10), gridY, sc(8), gridH,
                       contentH + sc(8), scroll)
  if contentW > leftW - sc(8):
    discard hScrollBar(app.ctx, leftX, gridY + gridH - sc(10),
                       leftW - (if contentH > gridH - sc(8): sc(10) else: 0),
                       contentW, scrollX)
  app.subScroll = scroll
  app.subScrollX = scrollX
  # click toggles; drag paints with the state of the FIRST cell hit
  if hoverCell >= 0:
    if app.ctx.inp.leftPressed:
      let target = not (hoverCell < app.subSel.len and app.subSel[hoverCell])
      app.subSetBlock(hoverCell, target)
      app.subDragCell = hoverCell
      app.subDragTarget = target
    elif app.ctx.inp.leftDown and app.subDragCell >= 0:
      app.subSetBlock(hoverCell, app.subDragTarget)
  if not app.ctx.inp.leftDown: app.subDragCell = -1
  app.ctx.tooltip("sub-grid",
    "Click a metatile to toggle it; hold and drag to paint. The grid keeps " &
    "the sheet's original layout (columns per row), and the counters on the " &
    "right track the GBA budgets live")

  # ---- right: budgets + create + list -----------------------------
  let rightX = leftX + leftW + sc(16)
  let rightW = mx + mw - sc(16) - rightX
  var ry = leftY

  text("NEW FROM SELECTION", rightX, ry, FontSmall, TextDim)
  ry += sc(18)
  if textField(app.ctx, "sub-name", rightX, ry, rightW, sc(22),
               app.subNameBuf, "sub-tileset name"):
    discard
  ry += sc(28)

  let stats = app.subLiveStats()
  proc budgetBar(app: App, id: string, x, y, w: int, label: string,
                 value, limit: int) =
    text(label, x, y, FontSmall, TextDim)
    textR($value & "/" & $limit, x + w, y, FontSmall,
          if value > limit: Amber else: TextMain)
    let trackY = y + sc(14)
    DrawRectangle(x, trackY, w, sc(6), BgSunken)
    let frac = min(1.0, float64(value) / float64(max(1, limit)))
    DrawRectangle(x, trackY, int(frac * float64(w)), sc(6),
                  if value > limit: Amber else: Accent)
  budgetBar(app, "sub-mt", rightX, ry, rightW, "Metatiles",
            stats.metatiles, MaxMetatilesPerSegment)
  ry += sc(34)
  budgetBar(app, "sub-sub", rightX, ry, rightW, "Unique subtiles",
            stats.subtiles, MaxTilesPerSegment)
  ry += sc(34)
  budgetBar(app, "sub-pal", rightX, ry, rightW, "Palette slots",
            stats.palettes, MaxColorGroups)
  ry += sc(30)
  if stats.hiColorGroups > 0:
    text("!" & $stats.hiColorGroups & " hi-colour palette(s) selected - " &
         "the studio keeps them verbatim; exporting warns", rightX, ry,
         FontSmall, Amber)
    ry += sc(18)
  if stats.rawPalette:
    text("! source is raw / unindexed - sub-tilesets inherit the extended " &
         "palette; exporting warns", rightX, ry, FontSmall, Amber)
    ry += sc(18)
  if not withinGbaLimits(stats) and app.subSelCount > 0:
    text("over GBA limits: " & overLimitReasons(stats).join("; "),
         rightX, ry, FontSmall, Danger)
    ry += sc(18)
  let canCreate = app.subSelCount > 0 and withinGbaLimits(stats)
  if button(app.ctx, "sub-create", rightX, ry, rightW, sc(26),
            "Create from " & $app.subSelCount & " selected",
            accent = true, enabled = canCreate):
    app.subCreateFromSelection()
  app.ctx.tooltip("sub-create",
    "Copies the selected metatiles (sheet order, sequential ids) into a new " &
    "sub-tileset. The source sheet is not modified")
  ry += sc(34)

  # the list of created sub-tilesets (no limit)
  text("SUB-TILESETS (" & $app.subTilesets.len & ")", rightX, ry, FontSmall, TextDim)
  ry += sc(18)
  app.buildSubPreviews()
  if app.subTilesets.len == 0:
    textC("none yet - select metatiles and press Create", rightX, ry, rightW,
          FontSmall, TextFaint)
  else:
    let listH = (my + mh - sc(52)) - ry
    var listScroll = app.subListScroll
    let cardH = sc(84)
    let contentH2 = app.subTilesets.len * (cardH + sc(6))
    if app.ctx.inp.wheel != 0 and
        app.ctx.inp.mouse.pointIn(rightX, ry, rightW, listH):
      listScroll = max(0, min(max(0, contentH2 - listH),
        listScroll - int(app.ctx.inp.wheel * float32(3 * cardH))))
    BeginScissorMode(rightX.cint, ry.cint, rightW.cint, listH.cint)
    var cy = ry - listScroll
    for si in 0 ..< app.subTilesets.len:
      let st = app.subTilesets[si]
      let cardY = cy
      if cardY + cardH >= ry and cardY <= ry + listH:
        DrawRectangle(rightX, cardY, rightW, cardH, BgSunken)
        # mini preview (fit into 52x52, aspect preserved)
        if si < app.subPreviews.len:
          let pv = app.subPreviews[si]
          let slotW = sc(52)
          let slotH = sc(52)
          let f = min(float32(slotW) / float32(pv.w),
                      float32(slotH) / float32(pv.h))
          let dw = int(float32(pv.w) * f)
          let dh = int(float32(pv.h) * f)
          DrawTexturePro(pv.tex,
            rect(0, 0, pv.w.float32, pv.h.float32),
            rect((rightX + sc(4) + (slotW - dw) div 2).float32,
                 (cardY + sc(4) + (slotH - dh) div 2).float32,
                 dw.float32, dh.float32),
            v2(0, 0), 0, color(255, 255, 255, 255))
        # name (inline rename while active) + budget line
        let nx = rightX + sc(62)
        if app.subRenameIdx == si:
          if textField(app.ctx, "sub-ren", nx, cardY + sc(6),
                       rightW - sc(68), sc(22), app.subRenameBuf, "new name"):
            discard
          if app.ctx.inp.keyPressed in [KeyEnter, KeyKpEnter]:
            app.subRenameAt(si, app.subRenameBuf)
            app.subRenameIdx = -1
        else:
          text(truncTo(st.name, rightW - sc(66)), nx, cardY + sc(6),
               FontMedium, TextMain)
          app.ctx.tooltip("sub-name-" & $si,
            (if st.sourceName.len > 0: "from " & st.sourceName & " - " else: "") &
            "created " & st.createdAt)
        text($st.stats.metatiles & " mt / " & $st.stats.subtiles &
             " subtiles / " & $st.stats.palettes & " pal",
             nx, cardY + sc(26), FontSmall, TextDim)
        var badge = ""
        if st.stats.hiColorGroups > 0:
          badge.add $st.stats.hiColorGroups & " hi-colour"
        if st.stats.rawPalette:
          if badge.len > 0: badge.add ", "
          badge.add "raw / not indexed"
        if badge.len > 0:
          text("! " & badge & " (export warns)", nx, cardY + sc(42),
               FontSmall, Amber)
        # action row
        let bw = (rightW - sc(8) - 3 * sc(4)) div 4
        let by2 = cardY + cardH - sc(24)
        if button(app.ctx, "sub-exp-" & $si, rightX + sc(2), by2, bw, sc(20),
                  "Export"):
          app.subExportAt(si)
        if button(app.ctx, "sub-open-" & $si, rightX + sc(2) + bw + sc(4), by2,
                  bw, sc(20), "Open"):
          app.subOpenAt(si)
        if button(app.ctx, "sub-ren2-" & $si, rightX + sc(2) + 2 * (bw + sc(4)),
                  by2, bw, sc(20), "Rename"):
          app.subRenameIdx = si
          app.subRenameBuf = st.name
        if button(app.ctx, "sub-del-" & $si,
                  rightX + sc(2) + 3 * (bw + sc(4)), by2, bw, sc(20),
                  "Delete", danger = true):
          app.subDeleteAt(si)
        app.ctx.tooltip("sub-open-" & $si,
          "Load a copy into the editor (undoable); the list keeps its snapshot")
      cy += cardH + sc(6)
    EndScissorMode()
    if contentH2 > listH:
      discard vScrollBar(app.ctx, rightX + rightW - sc(8), ry, sc(8), listH,
                         contentH2, listScroll)
    app.subListScroll = listScroll

  # ---- footer ----
  let fy = my + mh - sc(40)
  text("source layout is never modified - sub-tilesets are block copies; " &
       "they ride the project file", mx + sc(16), fy + sc(6), FontSmall, TextFaint)
  if button(app.ctx, "sub-close", mx + mw - sc(96), fy, sc(80), sc(30),
            "Close", accent = true):
    app.modal = mkNone
  if app.ctx.inp.keyPressed == KeyEscape:
    app.modal = mkNone
