# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
proc drawStatusBar(app: App, L: Layout) =
  DrawRectangle(0, L.H - StatusH, L.W, StatusH, BgPanel)
  DrawRectangle(0, (L.H - StatusH - 1).cint, L.W, 1, Border)
  let hints = "B/E/I/F tools | T layer | G grid | C/V/X clipboard | Del delete | Shift+Del clear | Ctrl+Z/Y history | Ctrl+S save"
  let hintsW = MeasureText(hints.cstring, FontSmall.cint).int
  let ty = L.H - StatusH + sc(6)
  if app.statsCache.len > 0:
    let stats = app.statsCache.join("   |   ")
    let avail = L.W - Pad * 2 - hintsW - sc(24)
    if avail >= sc(120):
      text(truncTo(stats, avail, FontSmall), Pad, ty, FontSmall, TextDim)
    else:
      text(truncTo(app.statsCache[0], L.W - Pad * 2 - hintsW - sc(24), FontSmall),
           Pad, ty, FontSmall, TextDim)
  else:
    text("empty project", Pad, ty, FontSmall, TextFaint)
  textR(hints, L.W - Pad, ty, FontSmall, TextFaint)

# ------------------------------------------------------------------
# settings view
# ------------------------------------------------------------------
