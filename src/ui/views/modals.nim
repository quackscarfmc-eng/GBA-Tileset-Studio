# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
proc drawModal(app: App, L: Layout) =
  if app.modal == mkNone: return
  DrawRectangle(0, 0, L.W, L.H, OverlayDim)
  if app.modal == mkGroups:
    drawGroupsDialog(app, L)   # own panel: wider + taller than the default
    return
  if app.modal == mkSubTilesets:
    drawSubTilesetsDialog(app, L)   # v2.1 builder: own wide panel
    return
  let mw = min((if app.modal == mkImportOpts and
                    app.importPreviewData.len > 0 and not app.importRunning():
                   sc(640) else: sc(480)), L.W - 2 * Pad)
  let mh = case app.modal
           of mkImportOpts:
             (if app.importPreviewData.len > 0 and app.importRunning():
                min(sc(240), L.H - 2 * Pad)
              elif app.importPreviewData.len > 0:
                min(sc(640), L.H - 2 * Pad)
              else: min(sc(240), L.H - 2 * Pad))
           of mkExportOpts: min(sc(300), L.H - 2 * Pad)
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
  of mkGroups: discard   # drawn by drawGroupsDialog (early return above)
  of mkSubTilesets: discard   # drawn by drawSubTilesetsDialog (early return)
  of mkConfirmDeletePrefab:
    text(app.modalMsg, mx + sc(16), y, FontMedium, TextMain)
    y = my + mh - sc(48)
    if button(app.ctx, "md-pfdel", mx + mw - sc(196), y, sc(94), sc(30),
              "Delete", danger = true):
      app.deletePrefabAt(app.pendingDeletePrefab)
      app.pendingDeletePrefab = -1
      app.modal = mkNone
    if button(app.ctx, "md-pfdel-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
      app.pendingDeletePrefab = -1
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
    let isZip = app.pendingImportPath.toLowerAscii().endsWith(".zip")
    if app.importRunning():
      # ---- worker in flight: stage readout + cancel ----
      let stageNames = ["Decoding PNG", "Preparing grid",
                        "Quantizing colours", "Slicing metatiles", "Finishing"]
      let stageText = case app.importJob.kind
        of ijkPng:
          let s = int(app.importJob.stage.load())
          if s == 2 and app.importJob.pct.load() > 0:
            "Quantizing colours (" & $app.importJob.pct.load() & "%)..."
          elif s >= 0 and s <= 4: stageNames[s] else: "Working"
        of ijkZip: "Reading Porymap ZIP"
      text("Importing " & truncTo(fi.name & fi.ext, mw - sc(120)),
           mx + sc(16), y, FontMedium, TextMain)
      y += sc(30)
      text(stageText & "...", mx + sc(16), y, FontSmall, TextDim)
      y += sc(26)
      # 4-segment stage bar (png) / animated bar (zip)
      let barW = mw - sc(32)
      if app.importJob.kind == ijkPng:
        let done = max(0, min(4, int(app.importJob.stage.load())))
        for i in 0 ..< 5:
          let seg = (barW - 3 * sc(6)) div 4
          DrawRectangle(mx + sc(16) + i * (seg + sc(6)), y, seg, sc(10),
                        if i < done: Accent else: BgSunken)
      else:
        let sweep = (int(GetTime() * 90.0) mod barW + barW) mod barW
        DrawRectangle(mx + sc(16), y, barW, sc(10), BgSunken)
        DrawRectangle(mx + sc(16) + max(0, sweep - sc(80)), y, sc(80), sc(10), Accent)
      y = my + mh - sc(48)
      if app.importJob.cancelled:
        discard button(app.ctx, "md-import-no", mx + mw - sc(140), y,
                       sc(124), sc(30), "Cancelling...", enabled = false)
      else:
        if button(app.ctx, "md-import-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
          app.cancelImportJob()
    elif isZip:
      # ---- Porymap ZIP / folder: what will happen ----
      text("File: " & truncTo(fi.name & fi.ext, mw - sc(32)), mx + sc(16), y, FontMedium, TextMain)
      y += sc(30)
      text("The full project is restored: metatiles, behaviours, labels,", mx + sc(16), y, FontSmall, TextDim)
      y += sc(22)
      text("palettes and colour groups (studio_meta.json when present).", mx + sc(16), y, FontSmall, TextDim)
      y += sc(30)
      y = my + mh - sc(48)
      if button(app.ctx, "md-import", mx + mw - sc(190), y, sc(84), sc(30), "Import", accent = true):
        app.startImportJob()   # modal stays up: it switches to progress mode
      if button(app.ctx, "md-import-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
        app.modal = mkNone
      if app.ctx.inp.keyPressed == KeyEscape:
        app.modal = mkNone
    elif app.importPreviewErr.len > 0:
      text("File: " & truncTo(fi.name & fi.ext, mw - sc(32)), mx + sc(16), y, FontMedium, TextMain)
      y += sc(30)
      text(truncTo(app.importPreviewErr, mw - sc(32)), mx + sc(16), y, FontSmall, Danger)
      y = my + mh - sc(48)
      if button(app.ctx, "md-import-no", mx + mw - sc(96), y, sc(80), sc(30), "Close"):
        app.modal = mkNone
    elif app.importPreviewData.len > 0:
      # ---- PNG: preview + grid choice + options ----
      # bottom band: indexing mode (+ threshold) + colour warning + the
      # GBA-limits prompt — height depends on what is shown
      let srcTile = app.importEffectiveTile()
      # the ONE grid geometry for overlay, hit-testing and prefab capture:
      # a plain grid for an explicit tile choice, the detected origin/pitch
      # for smart auto — always exactly what the import worker will slice
      let geom = app.importGridGeom()
      let (cellsX, cellsY) = gridCellCount(app.importPreviewW,
                                           app.importPreviewH, geom)
      let cells = cellsX * cellsY
      let est = if srcTile == BlockPx: app.importSubtileEstimate else: -1
      let overMt = cells > MaxMetatilesPerSegment
      let overSub = est >= 0 and est > MaxTilesPerSegment
      let overLimits = overMt or overSub
      let colourWarn = app.importUniqueColors > OpaqueColorsPerPalette
      var bandH = sc(40)   # INDEXING label + radio row
      if app.importMode == imGrouped: bandH += sc(40)
      if colourWarn: bandH += sc(36)
      if overLimits: bandH += sc(58)
      # left: viewport with the decoded image (fit / wheel zoom / drag pan)
      let viewX = mx + sc(16)
      let viewY = my + sc(44)
      let viewW = mw - sc(16) - sc(170) - sc(16)
      let viewH = max(sc(120), mh - sc(44) - sc(56) - bandH - sc(12))
      DrawRectangle(viewX, viewY, viewW, viewH, BgSunken)
      app.buildImportPreviewTexture()
      let fit = min(float32(viewW) / float32(app.importPreviewW),
                    float32(viewH) / float32(app.importPreviewH))
      var zoom = app.importZoom
      if zoom <= 0'f32: zoom = fit
      # wheel over the preview zooms (anchored at the cursor)
      if app.ctx.inp.wheel != 0 and
          app.ctx.inp.mouse.pointIn(viewX, viewY, viewW, viewH):
        let oldZoom = zoom
        zoom = max(fit * 0.5'f32, min(32.0'f32, zoom *
                   (if app.ctx.inp.wheel > 0: 1.25'f32 else: 0.8'f32)))
        let anchorX = float32(app.ctx.inp.mouse.x.int - viewX) - float32(app.importPanX)
        let anchorY = float32(app.ctx.inp.mouse.y.int - viewY) - float32(app.importPanY)
        # keep the image point under the cursor fixed: the on-screen distance
        # from the image origin scales by zoom/oldZoom, so pan must absorb
        # anchor * (1 - new/old) — the old sign was inverted, which made the
        # grid slide away from the cursor while zooming
        app.importPanX = app.importPanX + int(anchorX - anchorX * zoom / oldZoom)
        app.importPanY = app.importPanY + int(anchorY - anchorY * zoom / oldZoom)
        app.importZoom = zoom
      # LEFT drag = cell-snapped prefab selection; RIGHT drag = pan
      # (browser parity: the left button is strictly for selecting)
      let overView = app.ctx.inp.mouse.pointIn(viewX, viewY, viewW, viewH)
      # grid origin / steps in SCREEN space — the same mapping the overlay
      # below draws with, so hit-testing can never disagree with the picture
      let orgX = viewX + app.importPanX + int(float32(geom.offX) * zoom)
      let orgY = viewY + app.importPanY + int(float32(geom.offY) * zoom)
      let stepX = max(1, int(float32(geom.pitchX) * zoom))
      let stepY = max(1, int(float32(geom.pitchY) * zoom))
      let tileScrX = max(1, int(float32(geom.tileX) * zoom))
      let tileScrY = max(1, int(float32(geom.tileY) * zoom))
      proc cellAt(mx2, my2: int): tuple[c, r: int] =
        # floor division: the margin left/above the grid origin counts as
        # OUTSIDE (truncating div mapped it onto the first tile); the result
        # is clamped so drags past an edge extend to the last real cell
        var c = divFloor(mx2 - orgX, stepX)
        var r = divFloor(my2 - orgY, stepY)
        if cellsX > 0: c = max(0, min(cellsX - 1, c)) else: c = 0
        if cellsY > 0: r = max(0, min(cellsY - 1, r)) else: r = 0
        (c, r)
      if overView and app.ctx.inp.rightPressed:
        app.importDragLastX = app.ctx.inp.mouse.x.int
        app.importDragLastY = app.ctx.inp.mouse.y.int
      if app.ctx.inp.rightDown and app.importDragLastX >= 0:
        app.importPanX += app.ctx.inp.mouse.x.int - app.importDragLastX
        app.importPanY += app.ctx.inp.mouse.y.int - app.importDragLastY
        app.importDragLastX = app.ctx.inp.mouse.x.int
        app.importDragLastY = app.ctx.inp.mouse.y.int
      if not app.ctx.inp.rightDown: app.importDragLastX = -1
      if overView and app.ctx.inp.leftPressed:
        let (c, r) = cellAt(app.ctx.inp.mouse.x.int, app.ctx.inp.mouse.y.int)
        app.importSelC0 = c
        app.importSelR0 = r
        app.importSelC1 = c
        app.importSelR1 = r
        app.importSelecting = true
      elif app.importSelecting and app.ctx.inp.leftDown:
        let (c, r) = cellAt(app.ctx.inp.mouse.x.int, app.ctx.inp.mouse.y.int)
        app.importSelC1 = c
        app.importSelR1 = r
      elif app.importSelecting and not app.ctx.inp.leftDown:
        app.importSelecting = false
        if app.importSelC0 == app.importSelC1 and app.importSelR0 == app.importSelR1:
          app.importSelC0 = -1   # a click without a drag clears the selection
      # clamp pan so the image cannot fly fully out of view
      let drawW = int(float32(app.importPreviewW) * zoom)
      let drawH = int(float32(app.importPreviewH) * zoom)
      app.importPanX = max(-(drawW - sc(24)), min(viewW - sc(24), app.importPanX))
      app.importPanY = max(-(drawH - sc(24)), min(viewH - sc(24), app.importPanY))
      if drawW <= viewW: app.importPanX = (viewW - drawW) div 2
      if drawH <= viewH: app.importPanY = (viewH - drawH) div 2
      BeginScissorMode(viewX.cint, viewY.cint, viewW.cint, viewH.cint)
      DrawTexturePro(app.importPreviewTex,
        rect(0, 0, app.importPreviewW.float32, app.importPreviewH.float32),
        rect((viewX + app.importPanX).float32, (viewY + app.importPanY).float32,
             drawW.float32, drawH.float32),
        v2(0, 0), 0, color(255, 255, 255, 255))
      # source-grid overlay on the ACTIVE geometry: the detected grid for
      # smart auto (origin offsets + separator pitch), the chosen tile size
      # otherwise — the same lines the selection snaps to, scaled exactly
      # like the texture underneath
      if geom.tileX >= 4 and float32(geom.tileX) * zoom >= 8'f32:
        let gx = viewX + app.importPanX
        let gy = viewY + app.importPanY
        var c = 0
        while geom.offX + c * geom.pitchX <= app.importPreviewW:
          DrawRectangle(gx + int(float32(geom.offX + c * geom.pitchX) * zoom),
                        viewY, 1, viewH, GridB)
          inc c
        var r = 0
        while geom.offY + r * geom.pitchY <= app.importPreviewH:
          DrawRectangle(viewX, gy + int(float32(geom.offY + r * geom.pitchY) * zoom),
                        viewW, 1, GridB)
          inc r
      # prefab selection overlay (cell-snapped to the ACTIVE grid, accent):
      # full pitch between tiles, tile size for the last one — separator
      # gaps are spanned but never included as a trailing band
      if app.importSelC0 >= 0:
        let c0 = min(app.importSelC0, app.importSelC1)
        let c1 = max(app.importSelC0, app.importSelC1)
        let r0 = min(app.importSelR0, app.importSelR1)
        let r1 = max(app.importSelR0, app.importSelR1)
        let sx0 = orgX + c0 * stepX
        let sy0 = orgY + r0 * stepY
        let sw2 = (c1 - c0) * stepX + tileScrX
        let sh2 = (r1 - r0) * stepY + tileScrY
        DrawRectangle(sx0, sy0, sw2, sh2, SelectionGlow)
        DrawRectangleLinesEx(rect(sx0.float32, sy0.float32,
                                  sw2.float32, sh2.float32), 2, Accent)
        textC($(c1 - c0 + 1) & "x" & $(r1 - r0 + 1), sx0, sy0 - sc(16), sw2,
              FontSmall, AccentBright)
      EndScissorMode()
      DrawRectangleLinesEx(rect(viewX.float32, viewY.float32,
                                viewW.float32, viewH.float32), 1, Border)
      app.ctx.tooltip("importpreview",
        "Wheel zooms (anchored at the cursor), right-drag pans, left-drag " &
        "selects a region to capture as a prefab")
      let cx2 = viewX + viewW + sc(14)
      let cw = mw - sc(16) - (cx2 - mx) - sc(8)
      text("SOURCE GRID", cx2, viewY, FontSmall, TextDim)
      let autoLabel = if app.importSmart.found:
          "Smart: " & $app.importSmart.tileX & "px (" &
            $int(app.importSmart.confidence * 100.0 + 0.5) & "%)"
        elif app.importDetectedTile != 0:
          "Auto (detected " & $app.importDetectedTile & "px)"
        else: "Auto (none detected)"
      let labels = [autoLabel, "16 (native)", "8", "24", "32", "48", "64",
                    "Custom..."]
      app.ctx.dropdown("md-srctile", cx2, viewY + sc(18), cw, sc(26),
                       labels.toSeq(), app.importTileChoice) do (i: int):
        app.importTileChoice = i
        app.importZoom = 0'f32  # re-fit on grid change
        app.importPanX = 0
        app.importPanY = 0
        app.importSelC0 = -1    # the old selection is on another grid now
      var yy = viewY + sc(56)
      if app.importTileChoice == ImportTileCustomIdx:
        # manual tile size: any grid 4..128 px, typed by the user
        text("TILE PX (4..128)", cx2, yy, FontSmall, TextDim)
        if textField(app.ctx, "md-customtile", cx2, yy + sc(16), cw, sc(24),
                     app.importCustomBuf, "16", numeric = true):
          app.importZoom = 0'f32
          app.importPanX = 0
          app.importPanY = 0
          app.importSelC0 = -1  # grid changed — the selection would lie
        yy += sc(48)
      elif app.importTileChoice == 0:
        # smart indexer readout
        if app.importSmart.found:
          text(truncTo(app.importSmart.note, cw), cx2, yy, FontSmall, TextDim)
        else:
          text("no clear grid - assuming 16 px", cx2, yy, FontSmall, TextFaint)
        yy += sc(16)
      text("REMOVE EMPTY", cx2, yy, FontSmall, TextDim)
      if toggle(app.ctx, "md-removeempty", cx2, yy + sc(18), cw, sc(26),
                "Drop blank metatiles", app.pendingRemoveEmpty):
        app.pendingRemoveEmpty = not app.pendingRemoveEmpty
      yy += sc(56)
      # resulting metatile count + subtile estimate for the current grid
      text($cellsX & "x" & $cellsY & " cells", cx2, yy, FontMedium, TextMain)
      yy += sc(20)
      text("= " & $cells & " metatiles", cx2, yy, FontSmall,
           if overMt: Amber else: TextDim)
      yy += sc(20)
      if est >= 0:
        text("~" & $est & " unique subtiles", cx2, yy, FontSmall,
             if overSub: Amber else: TextDim)
        yy += sc(18)
      elif srcTile == BlockPx:
        text("subtiles: counted after import", cx2, yy, FontSmall, TextFaint)
        yy += sc(18)
      text(truncTo(fi.name & fi.ext, cw), cx2, yy, FontSmall, TextFaint)
      yy += sc(18)
      text($app.importPreviewW & "x" & $app.importPreviewH & " px", cx2, yy, FontSmall, TextFaint)
      yy += sc(26)
      # ---- capture prefab from the selection (P3-2) ----
      text("CAPTURE PREFAB", cx2, yy, FontSmall, TextDim)
      yy += sc(16)
      if app.importSelC0 >= 0:
        let c0 = min(app.importSelC0, app.importSelC1)
        let c1 = max(app.importSelC0, app.importSelC1)
        let r0 = min(app.importSelR0, app.importSelR1)
        let r1 = max(app.importSelR0, app.importSelR1)
        if app.importPrefabName.len == 0:
          app.importPrefabName = nextPrefabName(app.prefabLibrary.len)
        if textField(app.ctx, "md-pfname", cx2, yy, cw, sc(22),
                     app.importPrefabName, "prefab name"):
          discard
        yy += sc(26)
        text($(c1 - c0 + 1) & "x" & $(r1 - r0 + 1) & " cells -> " &
             $((c1 - c0 + 1) * (r1 - r0 + 1)) & " mt", cx2, yy, FontSmall, TextDim)
        yy += sc(18)
        if button(app.ctx, "md-pfsave", cx2, yy, cw, sc(24), "Save prefab",
                  accent = true):
          app.captureSelectionAsPrefab()
        yy += sc(30)
      else:
        text("drag on the image to select", cx2, yy, FontSmall, TextFaint)
        yy += sc(18)
      # ---- stamp prefabs after the import (P3-2) ----
      if app.prefabLibrary.len > 0:
        text("STAMP AFTER IMPORT", cx2, yy, FontSmall, TextDim)
        yy += sc(16)
        var extraMt = 0
        for pi in min(5, app.prefabLibrary.len) ..< app.prefabLibrary.len:
          if app.importStampIds.contains(app.prefabLibrary[pi].id):
            extraMt += app.prefabLibrary[pi].cols * app.prefabLibrary[pi].rows
        for pi in 0 ..< min(5, app.prefabLibrary.len):
          let p = app.prefabLibrary[pi]
          let on = app.importStampIds.contains(p.id)
          if on: extraMt += p.cols * p.rows
          if toggle(app.ctx, "md-stamp-" & $pi, cx2, yy, cw, sc(22),
                    truncTo(p.name & " +" & $(p.cols * p.rows), cw - sc(8)), on):
            app.toggleStampAfterImport(p.id)
          yy += sc(24)
        if app.prefabLibrary.len > 5:
          text("...and " & $(app.prefabLibrary.len - 5) & " more in the dock",
               cx2, yy, FontSmall, TextFaint)
          yy += sc(16)
        text("+" & $extraMt & " metatiles", cx2, yy, FontSmall, TextMain)
        app.ctx.tooltip("md-stamp-0",
          "Ticked prefabs are stamped onto the imported sheet the moment " &
          "the import finishes (colours remapped, NAME_ROW_COL labels)")
        yy += sc(20)
      # ---- bottom band: indexing mode, colour warning, GBA-limits prompt ----
      let bandX = mx + sc(16)
      let bandW = mw - sc(32)
      var by = viewY + viewH + sc(12)
      text("INDEXING", bandX, by, FontSmall, TextDim)
      if app.importUniqueColors in 1 .. OpaqueColorsPerPalette:
        textR($app.importUniqueColors & " colours - lossless either way",
              bandX + bandW, by, FontSmall, TextFaint)
      by += sc(16)
      let modeBtnW = (bandW - sc(16)) div 3
      let modeLabels = ["16 colours", "Colour-group", "Raw (no index)"]
      for mi in 0 ..< 3:
        let on = app.importMode == ImportMode(mi)
        if tabButton(app.ctx, "md-mode-" & $mi, bandX + mi * (modeBtnW + sc(8)),
                     by, modeBtnW, sc(24), modeLabels[mi], on):
          app.importMode = ImportMode(mi)
      app.ctx.tooltip("md-mode-0",
        "Classic import: the whole sheet collapses onto ONE 16-colour GBA " &
        "palette (exact when the art has <= 15 colours, median-cut otherwise)")
      app.ctx.tooltip("md-mode-1",
        "Cluster cells into palette-feasible colour groups; each group keeps " &
        "its colours VERBATIM (lossless). Metatiles over 15 colours get " &
        "hi-colour palettes instead of being averaged")
      app.ctx.tooltip("md-mode-2",
        "Don't index the colours for now: up to 255 colours are kept verbatim " &
        "on an extended palette (fully lossless for <= 255). Exporting warns " &
        "and maps honestly until you index or group")
      by += sc(30)
      if app.importMode == imGrouped:
        text("Merge threshold dE00 " & $app.importGroupThreshold, bandX, by,
             FontSmall, TextDim)
        if slider(app.ctx, "md-grpthr", bandX + sc(150), by - sc(2),
                  bandW - sc(150), sc(16), app.importGroupThreshold, 2, 40):
          discard
        app.ctx.tooltip("md-grpthr",
          "Ranks which groups merge first; merging only happens when the " &
          "combined colours still fit one palette - every setting is lossless")
        by += sc(26)
      # colour-quality warning: > 15 unique colours means indexing degrades
      if colourWarn:
        DrawRectangleLinesEx(rect(bandX.float32, (by - sc(2)).float32,
                                  bandW.float32, sc(32).float32), 1, Amber)
        text("! " & $app.importUniqueColors & " unique colours - a single " &
          "16-colour palette must merge colours (quality loss).",
          bandX + sc(8), by + sc(2), FontSmall, Amber)
        var advice = "Colour-group or Raw keeps the source colours verbatim."
        if app.importMode == imGrouped:
          advice = if app.importUniqueColors > MaxColorGroups * OpaqueColorsPerPalette:
            "May not fit the 16 GBA palette slots - some metatiles go hi-colour."
          else:
            "Colour-grouping keeps them verbatim when they fit 16 palettes."
        elif app.importMode == imRaw:
          advice = if app.importUniqueColors > 255:
            "Raw keeps the 255 most frequent verbatim; " &
            $(app.importUniqueColors - 255) & " rarer colours shift to nearest."
          else:
            "Raw keeps every colour verbatim on an extended palette."
        text(advice, bandX + sc(8), by + sc(18), FontSmall, TextDim)
        by += sc(38)
      # GBA-limits prompt: offer the sub-tileset builder for oversized imports
      if overLimits:
        DrawRectangle(bandX, by - sc(2), bandW, sc(54), Amber)
        text("GBA LIMITS - ~" & $cells & " metatiles" &
          (if est >= 0: " / ~" & $est & " subtiles" else: "") &
          ": pokeemerald caps a tileset at " & $MaxMetatilesPerSegment &
          " metatiles and " & $MaxTilesPerSegment & " subtiles;", bandX + sc(8),
          by + sc(2), FontSmall, color(30, 20, 0, 255))
        text("the export must split into segments. Carve GBA-sized sub-tilesets instead?",
          bandX + sc(8), by + sc(18), FontSmall, color(30, 20, 0, 255))
        if toggle(app.ctx, "md-openbuilder", bandX + sc(8), by + sc(32),
                  bandW - sc(16), sc(20),
                  "Open the sub-tileset builder after import",
                  app.importOpenBuilder):
          app.importOpenBuilder = not app.importOpenBuilder
        app.ctx.tooltip("md-openbuilder",
          "When the import finishes, the sub-tileset builder opens: select " &
          "metatiles and copy them into smaller 512-metatile tilesets - the " &
          "original layout is never touched")
        by += sc(58)
      # footer
      y = my + mh - sc(48)
      if button(app.ctx, "md-import", mx + mw - sc(190), y, sc(84), sc(30), "Import", accent = true):
        app.startImportJob()   # modal stays up: it switches to progress mode
      if button(app.ctx, "md-import-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
        app.modal = mkNone
      if app.ctx.inp.keyPressed == KeyEscape:
        app.modal = mkNone
      app.ctx.tooltip("md-srctile",
        "Source grid of the PNG - Smart runs the tile indexer (any pitch " &
        "4..64, origin offsets, separator gaps); Custom takes any size " &
        "4..128; cells are resampled to 16px (area / nearest)")
    else:
      # ---- PNG decode failed to produce a preview: minimal fallback ----
      text("File: " & truncTo(fi.name & fi.ext, mw - sc(32)), mx + sc(16), y, FontMedium, TextMain)
      y += sc(30)
      text("The PNG is quantized to one 16-colour GBA palette and sliced into 16x16 metatiles.", mx + sc(16), y, FontSmall, TextDim)
      y = my + mh - sc(48)
      if button(app.ctx, "md-import", mx + mw - sc(190), y, sc(84), sc(30), "Import", accent = true):
        app.startImportJob()
      if button(app.ctx, "md-import-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
        app.modal = mkNone
      if app.ctx.inp.keyPressed == KeyEscape:
        app.modal = mkNone
  of mkExportOpts:
    let canSplit = app.sheet.groups.len > 1
    let nPrefabs = app.prefabLibrary.len
    text("Layout for " & $app.sheet.blocks.len & " metatiles" &
      (if canSplit: " in " & $app.sheet.groups.len & " colour groups" else: ""),
      mx + sc(16), y, FontMedium, TextMain)
    y += sc(30)
    if canSplit:
      if toggle(app.ctx, "md-splitgroups", mx + sc(16), y, mw - sc(32), sc(28),
                "Split colour groups into tileset folders (groups/)",
                app.pendingGroupSplit):
        app.pendingGroupSplit = not app.pendingGroupSplit
      app.ctx.tooltip("md-splitgroups",
        "Each colour group becomes its own single-palette Porymap tileset")
    else:
      text("(colour-group split needs a sheet with more than one colour group)",
           mx + sc(16), y + sc(6), FontSmall, TextFaint)
    y += sc(34)
    if nPrefabs > 0:
      if toggle(app.ctx, "md-prefabsjson", mx + sc(16), y, mw - sc(32), sc(28),
                "Include prefabs.json (" & $nPrefabs & " prefabs)",
                app.pendingPrefabsJson):
        app.pendingPrefabsJson = not app.pendingPrefabsJson
      app.ctx.tooltip("md-prefabsjson",
        "Documents how prefab structures map to labeled metatiles")
    else:
      text("(prefab library is empty - open a project with prefabs or capture some)",
           mx + sc(16), y + sc(6), FontSmall, TextFaint)
    y += sc(40)
    if app.pendingGroupSplit and canSplit:
      text("Each colour group becomes its own single-palette Porymap tileset;",
           mx + sc(16), y, FontSmall, TextDim)
      y += sc(20)
      text("metatile ids re-base per folder (mapping in the README).",
           mx + sc(16), y, FontSmall, TextDim)
    else:
      text("Standard layout: one tileset (segmented when over the 512-metatile",
           mx + sc(16), y, FontSmall, TextDim)
      y += sc(20)
      text("limit); colour groups map onto the 16 GBA palette slots.",
           mx + sc(16), y, FontSmall, TextDim)
    y = my + mh - sc(48)
    if button(app.ctx, "md-exp-opts-ok", mx + mw - sc(190), y, sc(84), sc(30),
              "Export", accent = true):
      app.modal = mkNone
      let path = saveZipDialog(
        (if app.projectName.len > 0: app.projectName else: "tileset") & "_porymap.zip")
      if path.len > 0:
        app.doExport(path, app.pendingGroupSplit, app.pendingPrefabsJson)
    if button(app.ctx, "md-exp-opts-no", mx + mw - sc(96), y, sc(80), sc(30), "Cancel"):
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
