# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
proc drawSettingsPage(app: App, L: Layout) =
  ## Theme (dark / light / system), UI scale and pane layout. Everything
  ## applies live. The page scrolls when the content outgrows the window
  ## (large UI scales on short windows) — the Done button stays pinned.
  let x = Pad
  let y = HeaderH + Pad
  let w = L.W - 2 * Pad
  let h = L.H - HeaderH - StatusH - 2 * Pad
  drawPanel(x, y, w, h)
  let innerX = x + 1
  let innerY = y + 1
  let innerW = w - 2
  let innerH = h - 2
  let scrollable = app.setContentH > innerH
  let viewW = if scrollable: innerW - sc(10) else: innerW
  if scrollable:
    let viewMax = app.setContentH - innerH
    if app.ctx.inp.wheel != 0 and app.ctx.inp.mouse.pointIn(x, y, w, h):
      app.setScroll = max(0, min(viewMax,
        app.setScroll - int(app.ctx.inp.wheel * sc(48).float32)))
    app.setScroll = max(0, min(app.setScroll, viewMax))
    BeginScissorMode(innerX, innerY, viewW, innerH)
    app.ctx.clipOn = true
    app.ctx.clipX = innerX
    app.ctx.clipY = innerY
    app.ctx.clipW = viewW
    app.ctx.clipH = innerH
  let cx = x + sc(24)
  var yy = y + sc(18) - app.setScroll
  text("SETTINGS", cx, yy, FontTitle, TextMain)
  DrawRectangle(cx, yy + FontTitle + sc(6), w - sc(48), 1, Border)
  yy += FontTitle + sc(30)

  # --- theme ------------------------------------------------------
  text("THEME", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  let themeNames = ["Dark", "Light", "System"]
  let themeTips = ["Emerald on charcoal - the original studio look",
                   "Paper palette for bright rooms",
                   "Follow your desktop's colour scheme"]
  let btnW = sc(110)
  let btnH = sc(30)
  for i, n in themeNames:
    let on = app.settings.theme == ThemeKind(i)
    if tabButton(app.ctx, "settheme" & $i, cx + i * (btnW + sc(10)), yy, btnW, btnH,
                 n, on):
      if not on: app.setTheme(ThemeKind(i))
    app.ctx.tooltip("settheme" & $i, themeTips[i])
  yy += btnH + sc(12)
  let themeNote = case app.settings.theme
    of thSystem: "System - your desktop prefers " &
                 (if themeIsDark(): "dark" else: "light")
    of thDark: "Dark - emerald on charcoal"
    of thLight: "Light - paper"
  text(themeNote, cx, yy, FontSmall, TextFaint)
  yy += sc(40)

  # --- UI scale ---------------------------------------------------
  text("UI SCALE", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  let scaleSteps = [0.75'f32, 1.0'f32, 1.25'f32, 1.5'f32, 1.75'f32]
  let scaleLabels = ["75%", "100%", "125%", "150%", "175%"]
  for i, s in scaleSteps:
    let on = abs(app.settings.scale - s) < 0.01'f32
    if tabButton(app.ctx, "setscale" & $i, cx + i * (sc(84) + sc(10)), yy, sc(84), btnH,
                 scaleLabels[i], on):
      if not on: app.setScale(s)
    app.ctx.tooltip("setscale" & $i, "Interface at " & scaleLabels[i])
  yy += btnH + sc(12)
  text("Scales fonts, panels and controls - applied instantly and saved.",
       cx, yy, FontSmall, TextFaint)
  yy += sc(40)

  # --- pane layout ------------------------------------------------
  text("PANE LAYOUT", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  text("Drag the bars between panels to resize the tools palette, the",
       cx, yy, FontSmall, TextMain)
  yy += sc(20)
  text("metatile panel and the pixel editor. Sizes are remembered.",
       cx, yy, FontSmall, TextMain)
  yy += sc(26)
  let custom = app.leftBase > 0 or app.rightBase > 0 or app.editBase > 0
  if button(app.ctx, "resetpanes", cx, yy, sc(180), btnH, "Reset pane layout",
            enabled = custom):
    app.leftBase = 0
    app.rightBase = 0
    app.editBase = 0
    app.savePaneSizes()
  app.ctx.tooltip("resetpanes", "Back to the default panel sizes")
  yy += btnH + sc(28)

  # --- about ------------------------------------------------------
  text("ABOUT", cx, yy, FontSmall, TextDim)
  yy += sc(24)
  text("GBA Tileset Studio v" & AppVersion & " - native Nim + raylib",
       cx, yy, FontMedium, TextMain)
  yy += sc(26)
  text("Settings are stored in " & settingsPath(), cx, yy, FontSmall, TextFaint)
  yy += sc(22)
  text("Prefab library: " & $app.prefabLibrary.len & " prefabs" &
       (if app.prefabs.len > 0: " (this project embeds " & $app.prefabs.len & ")" else: "") &
       " - " & prefabLibraryPath(), cx, yy, FontSmall, TextFaint)
  # content height for next frame's scrollability check (+ bottom padding so
  # the last section can scroll clear of the pinned Done button)
  app.setContentH = yy + sc(26) + sc(56) - (y + sc(18))
  if scrollable:
    EndScissorMode()
    app.ctx.clipOn = false
    discard vScrollBar(app.ctx, innerX + innerW - sc(10), innerY, sc(10), innerH,
                       app.setContentH, app.setScroll)
  else:
    app.setScroll = 0

  # done -> back to the editor (bottom-LEFT: the bottom-right corner is
  # where toasts appear). Pinned: always visible regardless of scroll.
  if button(app.ctx, "setdone", x + Pad, y + h - sc(38) - Pad,
            sc(104), sc(30), "Done", accent = true):
    app.view = mvEditor
  app.ctx.tooltip("setdone", "Back to the editor (Esc)")

# ------------------------------------------------------------------
# modals + toasts
# ------------------------------------------------------------------
