# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
proc drawPixelEditor(app: App, L: Layout) =
  drawPanel(L.editX, L.editY, L.editW, L.editH)
  # effective zoom: fits the panel by default; Ctrl+wheel can zoom PAST the
  # fit size (up to 48 px/pixel) — the canvas then pans with middle-drag
  let availH = L.editH - 2 * Pad
  let availW = L.editW - 2 * Pad
  let fitZ = max(6, min(availH div BlockPx, (availW - sc(92)) div BlockPx))
  var z = max(6, min(48, app.editorZoom))
  # wheel over the editor: zoom (anchored at the canvas centre)
  if app.ctx.inp.wheel != 0 and app.ctx.inp.ctrl:
    let overEditor = app.ctx.inp.mouse.pointIn(L.editX, L.editY, L.editW, L.editH)
    if overEditor:
      app.editorZoom = max(6, min(48, app.editorZoom +
        (if app.ctx.inp.wheel > 0: 2 else: -2)))
      if app.editorZoom <= fitZ:
        app.editorPanX = 0
        app.editorPanY = 0
  if app.editorZoom <= fitZ:
    z = min(app.editorZoom, fitZ)
    app.editorPanX = 0
    app.editorPanY = 0
  else:
    z = app.editorZoom
  let canvasW = BlockPx * z
  # pan bounds: keep at least a quarter of the canvas visible
  let maxPanX = max(0, canvasW - (availW - sc(92)))
  let maxPanY = max(0, canvasW - availH)
  app.editorPanX = max(0, min(maxPanX, app.editorPanX))
  app.editorPanY = max(0, min(maxPanY, app.editorPanY))
  # middle-drag pans the zoomed canvas
  let midDown = IsMouseButtonDown(MouseMiddle)
  if midDown:
    app.editorPanX = max(0, min(maxPanX,
      app.editorPanX - int(app.ctx.inp.mouse.x) + app.editorDragLastX))
    app.editorPanY = max(0, min(maxPanY,
      app.editorPanY - int(app.ctx.inp.mouse.y) + app.editorDragLastY))
  app.editorDragLastX = int(app.ctx.inp.mouse.x)
  app.editorDragLastY = int(app.ctx.inp.mouse.y)
  let cx = L.editX + Pad + min(sc(190), max(Pad, availW - canvasW - sc(92))) - app.editorPanX
  let cy = L.editY + (L.editH - canvasW) div 2 - app.editorPanY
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
    app.strokeStartX = px
    app.strokeStartY = py
  # shift constrains strokes to straight H/V lines from the stroke start
  var sPx = px
  var sPy = py
  if app.strokeActive and app.ctx.inp.shift and overCanvas:
    if abs(px - app.strokeStartX) > abs(py - app.strokeStartY):
      sPy = app.strokeStartY
    else:
      sPx = app.strokeStartX
    # paint the connecting line so the constraint is live
    let x0 = min(app.strokeStartX, sPx)
    let x1 = max(app.strokeStartX, sPx)
    let y0 = min(app.strokeStartY, sPy)
    let y1 = max(app.strokeStartY, sPy)
    for t in 0 .. max(x1 - x0, y1 - y0):
      let lx = if x1 > x0: x0 + t else: x0
      let ly = if y1 > y0: y0 + t else: y0
      discard paintBlockPixel(app.sheet, app.selectedBlock, lx, ly,
                              (if app.ctx.inp.rightDown: eraser else: app.tool),
                              app.activeColor, app.activeLayer)
    app.dirty = true
    app.statsDirty = true
  if app.strokeActive and overCanvas:
    let erase = app.ctx.inp.rightDown
    let tool = if erase: eraser else: app.tool
    let picked = paintBlockPixel(app.sheet, app.selectedBlock, sPx, sPy, tool,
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
