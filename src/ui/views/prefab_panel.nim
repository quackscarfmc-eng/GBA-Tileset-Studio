# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
# Prefabs dock (P3-2): library entries with mini previews, stamp into the
# current sheet, inline rename and delete-with-confirm. Lives at the bottom
# of the left panel (the panel scrolls when content grows).

proc buildPrefabPreviews(app: App) =
  ## Rebuild the per-prefab preview textures when the library changed
  ## (new capture, rename does NOT need a rebuild, delete frees slots).
  var stale = app.prefabPreviews.len != app.prefabLibrary.len
  if not stale:
    for i in 0 ..< app.prefabLibrary.len:
      if app.prefabPreviews[i].id != app.prefabLibrary[i].id:
        stale = true
        break
  if not stale: return
  for pv in app.prefabPreviews:
    UnloadTexture(pv.tex)
  app.prefabPreviews.setLen(0)
  for p in app.prefabLibrary:
    let w = max(1, p.cols * BlockPx)
    let h = max(1, p.rows * BlockPx)
    var data = newString(w * h * 4)
    for bi in 0 ..< min(p.blocks.len, p.cols * p.rows):
      let bx = (bi mod p.cols) * BlockPx
      let by = (bi div p.cols) * BlockPx
      for y in 0 ..< BlockPx:
        for x in 0 ..< BlockPx:
          let i = y * BlockPx + x
          let idx = int(p.blocks[bi].bottom[i])
          let o = ((by + y) * w + (bx + x)) * 4
          if idx == 0:
            data[o] = char(0); data[o + 1] = char(0)
            data[o + 2] = char(0); data[o + 3] = char(0)
          else:
            let c = if idx < p.palette.len: p.palette[idx] else: TransparentColor
            let (r, g, b) = gbaToRgb8(c)
            data[o] = char(uint8(r)); data[o + 1] = char(uint8(g))
            data[o + 2] = char(uint8(b)); data[o + 3] = char(255)
    let img = GenImageColor(w.cint, h.cint, color(0, 0, 0, 0))
    var tex = LoadTextureFromImage(img)
    UnloadImage(img)
    SetTextureFilter(tex, TextFilterPoint)
    UpdateTexture(tex, addr data[0])
    app.prefabPreviews.add (p.id, tex, w, h)

proc drawPrefabDock(app: App, L: Layout, yIn: int, panelW: int): int =
  ## One left-panel section: PREFABS header + library list. Returns the
  ## content height consumed (the caller tracks it for scrolling).
  var y = yIn
  text("PREFABS", L.leftX + Pad, y, FontSmall, TextDim)
  if app.prefabLibrary.len == 0:
    textC("capture one from the import dialog", L.leftX + Pad, y + sc(18),
          panelW - 2 * Pad, FontSmall, TextFaint)
    return y + sc(38) - yIn
  textR("(" & $app.prefabLibrary.len & ")",
        L.leftX + panelW - Pad, y, FontSmall, TextDim)
  y += sc(20)
  app.buildPrefabPreviews()
  for pi in 0 ..< app.prefabLibrary.len:
    let p = app.prefabLibrary[pi]
    # entry card: mini preview + name + size + full-width action buttons
    let cardH = sc(74)
    let cardX = L.leftX + Pad
    let cardW = panelW - 2 * Pad
    DrawRectangle(cardX, y, cardW, cardH, BgSunken)
    # mini preview (fit into a 48x48 slot, aspect preserved)
    if pi < app.prefabPreviews.len:
      let pv = app.prefabPreviews[pi]
      let slotW = sc(48)
      let slotH = sc(48)
      let f = min(float32(slotW) / float32(pv.w),
                  float32(slotH) / float32(pv.h))
      let dw = int(float32(pv.w) * f)
      let dh = int(float32(pv.h) * f)
      DrawTexturePro(pv.tex,
        rect(0, 0, pv.w.float32, pv.h.float32),
        rect((cardX + sc(4) + (slotW - dw) div 2).float32,
             (y + sc(5) + (slotH - dh) div 2).float32,
             dw.float32, dh.float32),
        v2(0, 0), 0, color(255, 255, 255, 255))
    # name (inline rename while active) + size badge
    let nx = cardX + sc(58)
    if app.prefabRenameIdx == pi:
      if textField(app.ctx, "pf-name", nx, y + sc(6), cardW - sc(64), sc(22),
                   app.prefabRenameBuf, "prefab name"):
        discard
      if app.ctx.inp.keyPressed in [KeyEnter, KeyKpEnter]:
        app.renamePrefabAt(pi, app.prefabRenameBuf)
        app.prefabRenameIdx = -1
    else:
      text(truncTo(p.name, cardW - sc(66)), nx, y + sc(8), FontMedium, TextMain)
      app.ctx.tooltip("pf-name-" & $pi,
        (if p.source.len > 0: "from " & p.source & " - " else: "") &
        $p.cols & "x" & $p.rows & " metatiles, own 16-colour palette")
    text($p.cols & "x" & $p.rows & " - " & $(p.cols * p.rows) & " mt",
         nx, y + sc(28), FontSmall, TextDim)
    # actions: full-width stamp / rename / delete row
    let bw = (cardW - 2 * sc(4)) div 3
    let by2 = y + cardH - sc(26)
    if button(app.ctx, "pf-stamp-" & $pi, cardX + sc(2), by2, bw, sc(22), "Stamp",
              accent = true):
      let n = app.stampPrefabIntoSheet(p)
      if n > 0:
        app.toast("Stamped " & $n & " metatiles from \"" & p.name & "\"")
      else:
        app.toast("Prefab is empty", bad = true)
    if button(app.ctx, "pf-ren-" & $pi, cardX + sc(2) + bw + sc(4), by2, bw,
              sc(22), "Rename"):
      app.prefabRenameIdx = pi
      app.prefabRenameBuf = p.name
    if button(app.ctx, "pf-del-" & $pi, cardX + sc(2) + 2 * (bw + sc(4)), by2,
              bw, sc(22), "Delete", danger = true):
      app.pendingDeletePrefab = pi
      app.modal = mkConfirmDeletePrefab
      app.modalTitle = "Delete prefab?"
      app.modalMsg = "Delete \"" & p.name & "\" from the library? This cannot be undone."
    inc y, cardH + sc(6)
  result = y - yIn + sc(4)
