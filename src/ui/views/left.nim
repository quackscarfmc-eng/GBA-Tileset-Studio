# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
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
  if app.sheet.palette.len > 16:
    # raw / unindexed import: an extended palette (up to 256 entries)
    var used = 0
    for i in 1 ..< app.sheet.palette.len:
      if not isMagenta(app.sheet.palette[i]) and
          (i >= app.paletteUsageCache.len or app.paletteUsageCache[i] > 0):
        inc used
    textR("RAW - " & $used & "/" & $app.sheet.palette.len & " in use",
          L.leftX + panelW - Pad, y, FontSmall, Amber)
    app.ctx.tooltip("pal-raw",
      "This sheet was imported RAW (colours not indexed): the extended " &
      "palette keeps up to 255 colours verbatim. Index (re-import or " &
      "Groups) for a GBA-shaped palette; exporting warns and maps honestly")
  y += sc(18)
  let sw = (panelW - 3 * Pad) div 2
  let sh = sc(26)
  let palLen = min(256, app.sheet.palette.len)
  for i in 0 ..< palLen:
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
    var tip = gbaHex24(app.sheet.palette[i]) & "  " &
      formatBgr15(app.sheet.palette[i])
    if i < app.paletteUsageCache.len:
      tip.add "  " & $app.paletteUsageCache[i] & " px"
    tip.add "  (right-click to edit)"
    app.ctx.tooltip("pal" & $i, tip)
  y += ((palLen + 1) div 2) * (sh + sc(4)) + sc(6)
  if button(app.ctx, "editpal", L.leftX + Pad, y, panelW - 2 * Pad, sc(26), "Edit color..."):
    let i = app.activeColor
    app.colorEditIndex = i
    app.colorEditOrig = app.sheet.palette[i]
    app.colorEditR = app.sheet.palette[i].r
    app.colorEditG = app.sheet.palette[i].g
    app.colorEditB = app.sheet.palette[i].b
    app.modal = mkColorEditor
    app.modalTitle = "Edit palette color " & $i
  y += sc(32)
  # palette tools row: compact (drop unused/dup) + palette file interchange
  let palToolW = (panelW - 3 * Pad) div 2
  if button(app.ctx, "compactpal", L.leftX + Pad, y, palToolW, sc(26), "Compact"):
    app.pushHistory()
    compactPalette(app.sheet)
    app.sheetTexValid = false
    app.statsDirty = true
    app.activeColor = min(app.activeColor, max(1, app.sheet.palette.len - 1))
    app.toast("Compacted palette (unused + duplicate colours removed)")
  app.ctx.tooltip("compactpal",
    "Remove unused and duplicate colours; pixels keep their exact colours" &
    (if app.sheet.palette.len > 16: " (raw palettes compact up to 256 slots)" else: ""))
  if button(app.ctx, "importpal", L.leftX + Pad + palToolW + Pad, y, palToolW, sc(26), "Import pal"):
    let path = openPaletteDialog(app.lastFrameDir)
    if path.len > 0:
      try:
        let pal = parsePaletteFile(path)
        app.pushHistory()
        applyPaletteFile(app.sheet, pal)
        app.sheetTexValid = false
        app.statsDirty = true
        app.toast("Imported palette from " & path.splitFile().name)
      except CatchableError as e:
        app.modal = mkMessage
        app.modalTitle = "Palette import failed"
        app.modalMsg = e.msg
        app.modalErr = true
  app.ctx.tooltip("importpal", "Load a JASC .pal or GIMP .gpl palette (colours remap, pixels stay)")
  y += sc(30)
  if button(app.ctx, "exportpal", L.leftX + Pad, y, panelW - 2 * Pad, sc(26), "Export palette..."):
    let formats = ["JASC .pal (Aseprite)", "GIMP .gpl"]
    app.ctx.dropdown("exportpalfmt", L.leftX + Pad, y + sc(28), panelW - 2 * Pad, sc(26),
                     formats.toSeq(), 0) do (i: int):
      let default = (if app.projectName.len > 0: app.projectName else: "palette") &
                    (if i == 0: ".pal" else: ".gpl")
      let path = savePaletteDialog(default)
      if path.len > 0:
        try:
          if i == 0:
            writeFile(path, formatJascPalText(app.sheet.palette) & "\n")
          else:
            writeFile(path, formatGplPalText(app.projectName, app.sheet.palette))
          app.toast("Wrote " & path.splitFile().name)
        except CatchableError as e:
          app.toast("Palette export failed: " & e.msg, bad = true)
  app.ctx.tooltip("exportpal", "Save the current palette as .pal or .gpl")
  y += sc(34)
  if toggle(app.ctx, "transmode", L.leftX + Pad, y, panelW - 2 * Pad, sc(26),
            if app.transparentMode == checker: "Checker bg" else: "Magenta bg",
            app.transparentMode == magenta):
    app.transparentMode = if app.transparentMode == checker: magenta else: checker
    app.sheetTexValid = false
  y += sc(36)
  # PREFABS dock (P3-2): library entries with mini previews + actions
  y += app.drawPrefabDock(L, y, panelW)
  app.leftContentH = y + Pad - contentTop
  if scrollable:
    EndScissorMode()
    app.ctx.clipOn = false
    discard vScrollBar(app.ctx, innerX + innerW - sc(10), innerY, sc(10), innerH,
                       app.leftContentH, app.leftScroll)
  else:
    app.leftScroll = 0
