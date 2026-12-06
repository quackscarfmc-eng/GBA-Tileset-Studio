# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
proc drawSheetView(app: App, L: Layout) =
  drawPanel(L.sheetX, L.sheetY, L.sheetW, L.sheetH, sunken = true)
  let innerX = L.sheetX + 1
  let innerY = L.sheetY + 1
  let innerW = L.sheetW - 2
  let innerH = L.sheetH - 2
  if app.sheet.blocks.len == 0:
    textC("no tileset - Import PNG or Open a project",
          innerX, innerY + innerH div 2 - 10, innerW, FontMedium, TextFaint)
    return
  let zoom = ZoomLevels[app.zoomIdx]
  let contentW = app.sheet.columns * zoom
  let contentH = app.sheet.rows * zoom
  # metatile filter box (top-left of the sheet view, above the content)
  let fbW = sc(190)
  let fbH = sc(20)
  let matches = app.metatileMatches()
  DrawRectangle(innerX, innerY, fbW, fbH, BgPanel)
  if textField(app.ctx, "mtfilter", innerX + sc(3), innerY + sc(2),
               fbW - sc(56), fbH - sc(4), app.metatileFilter, "filter by label/behavior"):
    discard
  textC((if app.metatileFilter.len == 0: "" else: $matches.len & " hits"),
        innerX + fbW - sc(54), innerY + sc(4), sc(34), FontSmall, TextDim)
  if button(app.ctx, "mtnext", innerX + fbW - sc(18), innerY + sc(2), sc(16),
            fbH - sc(4), ">", enabled = matches.len > 0):
    app.cycleMetatileFilter(matches)
  if app.ctx.focusText == "mtfilter" and app.ctx.inp.keyPressed == KeyEnter:
    app.cycleMetatileFilter(matches)
  app.ctx.tooltip("mtfilter",
    "Highlight metatiles whose label or behavior matches; Enter jumps to the next hit")
  # group chips toggle (P3-1): overlay each metatile's colour-group chip
  if app.sheet.groups.len > 0:
    if toggle(app.ctx, "chips", innerX + fbW + sc(8), innerY + sc(2), sc(62),
              fbH - sc(4), "Chips", app.showGroupChips):
      app.showGroupChips = not app.showGroupChips
    app.ctx.tooltip("chips",
      "Overlay colour-group chips on every metatile (group 0 = primary palette)")
  # wheel: scroll or zoom (ctrl)
  if app.ctx.inp.wheel != 0:
    let over = app.ctx.inp.mouse.pointIn(innerX, innerY, innerW, innerH)
    if over and app.ctx.inp.ctrl:
      let old = app.zoomIdx
      app.zoomIdx = max(0, min(ZoomLevels.len - 1,
        app.zoomIdx + (if app.ctx.inp.wheel > 0: 1 else: -1)))
      if old != app.zoomIdx:
        # keep the metatile under the cursor fixed: anchor at the cursor
        # position RELATIVE TO THE VIEW, not in window coordinates (the old
        # window-coord anchor shifted the sheet by innerX*(z'/z - 1) px on
        # every zoom step, so the grid visibly slid while zooming)
        let relX = int(app.ctx.inp.mouse.x) - innerX
        let relY = int(app.ctx.inp.mouse.y) - innerY
        app.scrollX = (app.scrollX + relX) * ZoomLevels[app.zoomIdx] div zoom - relX
        app.scrollY = (app.scrollY + relY) * ZoomLevels[app.zoomIdx] div zoom - relY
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
  # filter matches: amber outline on every hit (sheet area below the box)
  if app.metatileFilter.len > 0:
    for idx in matches:
      if idx >= app.sheet.blocks.len: continue
      let c = idx mod app.sheet.columns
      let r = idx div app.sheet.columns
      DrawRectangleLinesEx(rect((drawX + c * zoom).float32,
                                (drawY + r * zoom).float32,
                                zoom.float32, zoom.float32), 1, Amber)
  # group chips: a small colour square + group id on every metatile
  if app.showGroupChips and app.sheet.groups.len > 0:
    for b in app.sheet.blocks:
      if b.palette == 0: continue   # primary palette blocks carry no chip
      var chipIdx = -1
      for gi, g in app.sheet.groups:
        if g.id == b.palette:
          chipIdx = gi
          break
      if chipIdx < 0: continue
      let c = b.id mod app.sheet.columns
      let r = b.id div app.sheet.columns
      let px = drawX + c * zoom + 2
      let py = drawY + r * zoom + 2
      DrawRectangle(px, py, sc(13), sc(13), groupChipColor(chipIdx))
      textC($b.palette, px, py + sc(1), sc(13), FontSmall, color(255, 255, 255, 255))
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
