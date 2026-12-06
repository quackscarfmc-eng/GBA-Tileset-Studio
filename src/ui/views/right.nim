# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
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
  y += sc(32)
  # background flag (studio-only sidecar metadata; exported via studio_meta)
  if hasSel and blk.isSome:
    if toggle(app.ctx, "background", x, y, w, sc(26), "Background (behind events)",
              blk.get.background):
      app.pushHistory()
      app.sheet.blocks[app.selectedBlock].background = not blk.get.background
    app.ctx.tooltip("background", "Studio-only flag: render this metatile behind events (saved in projects and studio_meta.json)")
  y += sc(34)
  # colour group selector (P3-1): manual per-block reassignment between the
  # sheet's colour groups (0 = primary palette)
  if app.sheet.groups.len > 0 and hasSel and blk.isSome:
    text("Colour group", x, y, FontSmall, TextDim)
    y += sc(16)
    var items = @["Primary palette"]
    for g in app.sheet.groups: items.add g.name
    var cur = 0
    for gi, g in app.sheet.groups:
      if g.id == blk.get.palette: cur = gi + 1
    let curPal = blk.get.palette
    app.ctx.dropdown("blkgroup", x, y, w, sc(26), items, cur) do (i: int):
      if not hasSel: return
      let gid = if i == 0: 0 else: app.sheet.groups[i - 1].id
      if gid != 0 or curPal != 0:
        app.pushHistory()
        if setBlockGroupOnSheet(app.sheet,
                                app.sheet.blocks[app.selectedBlock].id, gid):
          app.sheetTexValid = false
          app.statsDirty = true
          app.unsaved = true
        else:
          discard app.past.pop()   # nothing changed - drop the history entry
    app.ctx.tooltip("blkgroup",
      "Move this metatile to another colour group (0 = primary). Colours are remapped between the groups' exact palettes")
    y += sc(34)
  # flips + rotate apply to selection
  let thirdW = (w - 2 * Pad) div 3
  if button(app.ctx, "fliph", x, y, thirdW, sc(26), "Flip H"):
    app.pushHistory()
    flipSelection(app.sheet, app.selectionIndices(), h = true, v = false)
    app.sheetTexValid = false
  if button(app.ctx, "flipv", x + thirdW + Pad, y, thirdW, sc(26), "Flip V"):
    app.pushHistory()
    flipSelection(app.sheet, app.selectionIndices(), h = false, v = true)
    app.sheetTexValid = false
  if button(app.ctx, "rotate", x + 2 * (thirdW + Pad), y, thirdW, sc(26), "Rotate"):
    app.pushHistory()
    rotateSelectionCW(app.sheet, app.selectionIndices())
    app.sheetTexValid = false
  app.ctx.tooltip("rotate", "Rotate selection 90 degrees clockwise (R)")
  y += sc(32)
  let halfW = (w - Pad) div 2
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

proc metatileMatches(app: App): seq[int] =
  ## Metatile ids whose label or behavior contains the filter text.
  if app.metatileFilter.len == 0: return
  let f = app.metatileFilter.toLowerAscii()
  for b in app.sheet.blocks:
    if b.label.toLowerAscii().contains(f) or
        b.behavior.toLowerAscii().contains(f):
      result.add b.id

proc cycleMetatileFilter(app: App, matches: seq[int]) =
  ## Jump the selection to the next match after the current one (wrap).
  if matches.len == 0: return
  # first match strictly after the current selection, wrapping to the first
  var nextIdx = matches[0]
  for m in matches:
    if m > app.selectedBlock:
      nextIdx = m
      break
  app.selectedBlock = min(nextIdx, max(0, app.sheet.blocks.len - 1))
  app.selAnchor = -1
