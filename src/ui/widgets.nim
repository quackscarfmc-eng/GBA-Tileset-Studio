## Minimal immediate-mode widget toolkit on raylib: buttons, toggles, text
## fields, dropdowns (with deferred popup layer), sliders, tooltips and
## scrollbars. State is a per-frame input snapshot + per-widget string ids.
import std/[strutils, unicode]
import raylib, theme

type
  Input* = object
    mouse*: Vector2
    leftPressed*: bool
    leftDown*: bool
    leftReleased*: bool
    rightPressed*: bool
    rightDown*: bool
    wheel*: float32
    ctrl*: bool
    shift*: bool
    chars*: string       # utf8 chars typed this frame
    keyPressed*: int     # one raw key pressed this frame
    anyKeyPressed*: bool

  PopupDraw = proc() {.closure.}

  WidgetCtx* = ref object
    inp*: Input
    time*: float64
    hot*: string             # hovered widget id (tooltip source)
    focusText*: string       # focused text field id
    activeCombo*: string     # open dropdown id
    comboScroll*: float32
    popups*: seq[PopupDraw]  # deferred draw layer (open dropdown lists)

proc pointIn*(p: Vector2, x, y, w, h: int): bool {.inline.} =
  p.x >= x.float32 and p.x < (x + w).float32 and
    p.y >= y.float32 and p.y < (y + h).float32

proc consumeClick*(ctx: WidgetCtx, x, y, w, h: int): bool =
  ## True when the left button was pressed inside the rect this frame.
  ctx.inp.leftPressed and ctx.inp.mouse.pointIn(x, y, w, h)

proc hovered*(ctx: WidgetCtx, x, y, w, h: int, id = ""): bool =
  if ctx.inp.mouse.pointIn(x, y, w, h):
    if id.len > 0: ctx.hot = id
    result = true

# ------------------------------------------------------------------
# text helpers
# ------------------------------------------------------------------

proc text*(s: string, x, y: int, size = FontMedium, c = TextMain) =
  DrawText(s.cstring, x.cint, y.cint, size.cint, c)

proc textC*(s: string, x, y, w: int, size = FontMedium, c = TextMain) =
  ## horizontally centered in [x, x+w)
  let tw = MeasureText(s.cstring, size.cint)
  DrawText(s.cstring, (x + (w - tw.int) div 2).cint, y.cint, size.cint, c)

proc textR*(s: string, right, y: int, size = FontMedium, c = TextMain) =
  let tw = MeasureText(s.cstring, size.cint).int
  DrawText(s.cstring, (right - tw).cint, y.cint, size.cint, c)

proc truncTo*(s: string, wpx: int, size = FontMedium): string =
  var outp = ""
  for r in s.runes:
    if MeasureText((outp & $r).cstring, size.cint).int + 8 > wpx: break
    outp.add $r
  if outp.len < s.len: outp.add "..."
  outp

# ------------------------------------------------------------------
# buttons / toggles
# ------------------------------------------------------------------

proc button*(ctx: WidgetCtx, id: string, x, y, w, h: int, label: string,
             enabled = true, accent = false, danger = false): bool =
  let hov = enabled and ctx.hovered(x, y, w, h, id)
  var bg = BgPanelHi
  var border = BorderHi
  if accent:
    bg = AccentDim; border = AccentDark
  if danger and hov:
    bg = color(120, 40, 40, 255); border = Danger
  if hov:
    bg = if accent: color(30, 92, 72, 255) else: color(38, 48, 60, 255)
  DrawRectangle(x.cint, y.cint, w.cint, h.cint, bg)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, border)
  let fg = if enabled: (if accent: Accent else: TextMain) else: TextFaint
  textC(label, x, y + (h - FontMedium - 4) div 2, w, FontMedium, fg)
  result = enabled and ctx.consumeClick(x, y, w, h)

proc toggle*(ctx: WidgetCtx, id: string, x, y, w, h: int, label: string,
             on: bool): bool =
  ## Returns the NEW state (old state when not clicked).
  let hov = ctx.hovered(x, y, w, h, id)
  let bg = if on: AccentDim elif hov: BgPanelHi else: BgPanel
  let border = if on: Accent else: BorderHi
  DrawRectangle(x.cint, y.cint, w.cint, h.cint, bg)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, border)
  textC(label, x, y + (h - FontMedium - 4) div 2, w, FontMedium,
        if on: Accent else: TextMain)
  result = on
  if ctx.consumeClick(x, y, w, h):
    result = not on

proc tabButton*(ctx: WidgetCtx, id: string, x, y, w, h: int, label: string,
                on: bool): bool =
  let hov = ctx.hovered(x, y, w, h, id)
  if on:
    DrawRectangle(x.cint, y.cint, w.cint, h.cint, AccentDim)
    DrawRectangle(x.cint, (y + h - 2).cint, w.cint, 2, Accent)
  elif hov:
    DrawRectangle(x.cint, y.cint, w.cint, h.cint, HoverGlow)
  textC(label, x, y + (h - FontMedium - 4) div 2, w, FontMedium,
        if on: Accent else: TextMain)
  result = ctx.consumeClick(x, y, w, h)

# ------------------------------------------------------------------
# text field
# ------------------------------------------------------------------

proc textField*(ctx: WidgetCtx, id: string, x, y, w, h: int,
                textBuf: var string, placeholder = "", numeric = false): bool =
  ## Single-line text field. Returns true when the text changed this frame.
  let focused = ctx.focusText == id
  let hov = ctx.hovered(x, y, w, h, id)
  let bg = if focused: color(11, 15, 20, 255) else: BgSunken
  DrawRectangle(x.cint, y.cint, w.cint, h.cint, bg)
  let border = if focused: Accent elif hov: BorderHi else: Border
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, border)
  let display = if textBuf.len > 0: textBuf else: placeholder
  let fg = if textBuf.len > 0: TextMain else: TextFaint
  DrawText(display.cstring, (x + 8).cint, (y + (h - FontMedium - 4) div 2).cint,
           FontMedium.cint, fg)
  if focused:
    let tw = MeasureText(textBuf.cstring, FontMedium.cint).int
    if int(ctx.time * 2.0) mod 2 == 0:
      DrawRectangle((x + 8 + tw + 1).cint, (y + 5).cint, 1, (h - 10).cint, Accent)
  if ctx.consumeClick(x, y, w, h):
    ctx.focusText = id
  elif ctx.inp.leftPressed and not hov:
    if ctx.focusText == id: ctx.focusText = ""
  result = false
  if focused:
    var changed = false
    if ctx.inp.keyPressed == KeyBackspace and textBuf.len > 0:
      var cut = textBuf.len - 1
      while cut > 0 and (textBuf[cut].ord and 0xC0) == 0x80: dec cut
      textBuf.delete(cut, textBuf.len - 1)
      changed = true
    for r in ctx.inp.chars.runes:
      if r.int >= 32 and r.int != 127:
        let ch = $r
        if ch.len == 1:
          let c = ch[0]
          let ok = if numeric: c in {'0'..'9'} else: c >= ' ' and c != '\t'
          if ok and (not numeric or textBuf.len < 9):
            textBuf.add c
            changed = true
    if ctx.inp.keyPressed in [KeyEnter, KeyKpEnter, KeyEscape, KeyTab]:
      ctx.focusText = ""
    if changed: result = true

# ------------------------------------------------------------------
# dropdown (combo) with deferred popup list
# ------------------------------------------------------------------

proc dropdown*(ctx: WidgetCtx, id: string, x, y, w, h: int,
               items: openArray[string], selected: int,
               onPick: proc(i: int) {.closure.}) =
  ## Closed state draws the current item; the popup list is deferred to the
  ## popup layer so it renders above everything else. `onPick` fires when a
  ## row is chosen (mutate app state there).
  let open = ctx.activeCombo == id
  let label = if selected in 0 ..< items.len: items[selected] else: "-"
  let hov = ctx.hovered(x, y, w, h, id) and not open
  DrawRectangle(x.cint, y.cint, w.cint, h.cint, if hov: BgPanelHi else: BgSunken)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1,
                       if open: Accent elif hov: BorderHi else: Border)
  text(truncTo(label, w - 40), x + 8, y + (h - FontMedium - 4) div 2, FontMedium, TextMain)
  let cx = x + w - 16
  let cy = y + h div 2
  DrawTriangle(v2(cx.float32, (cy - 3).float32), v2((cx + 8).float32, (cy - 3).float32),
               v2((cx + 4).float32, (cy + 3).float32), if open: Accent else: TextDim)
  if ctx.consumeClick(x, y, w, h):
    if open: ctx.activeCombo = ""
    else:
      ctx.activeCombo = id
      ctx.comboScroll = 0
  if not open: return
  let itemsSeq = @items
  let headerRect = (x, y, w, h)
  let listH = min(items.len, 10) * 24 + 2
  let pw = max(w, 200)
  ctx.popups.add proc() =
    let px = x
    let py = y + h + 2
    DrawRectangle(px.cint, py.cint, pw.cint, listH.cint, BgPanel)
    DrawRectangleLinesEx(rect(px.float32, py.float32, pw.float32, listH.float32), 1, BorderHi)
    BeginScissorMode(px.cint, py.cint, pw.cint, listH.cint)
    let rowH = 24
    for i in 0 ..< itemsSeq.len:
      let rowY = py + 2 + i * rowH - int(ctx.comboScroll)
      if rowY < py - rowH or rowY > py + listH: continue
      let isSel = i == selected
      let isHov = ctx.inp.mouse.pointIn(px + 1, rowY, pw - 2, rowH)
      if isSel:
        DrawRectangle((px + 1).cint, rowY.cint, (pw - 2).cint, rowH.cint, AccentDim)
      elif isHov:
        DrawRectangle((px + 1).cint, rowY.cint, (pw - 2).cint, rowH.cint, HoverGlow)
      text(truncTo(itemsSeq[i], pw - 20), px + 10, rowY + (rowH - FontSmall - 4) div 2,
           FontSmall, if isSel: Accent else: TextMain)
      if ctx.inp.leftPressed and isHov:
        ctx.activeCombo = ""
        if onPick != nil: onPick(i)
    EndScissorMode()
    if ctx.inp.wheel != 0 and ctx.inp.mouse.pointIn(px, py, pw, listH):
      ctx.comboScroll = max(0.0,
        min(float32(max(0, itemsSeq.len * 24 - listH)), ctx.comboScroll - ctx.inp.wheel * 24))
    # click outside popup (and outside the header) closes
    if ctx.inp.leftPressed and
        not ctx.inp.mouse.pointIn(px, py, pw, listH) and
        not ctx.inp.mouse.pointIn(headerRect[0], headerRect[1], headerRect[2], headerRect[3]):
      ctx.activeCombo = ""

# ------------------------------------------------------------------
# slider (int range)
# ------------------------------------------------------------------

proc slider*(ctx: WidgetCtx, id: string, x, y, w, h: int,
             value: var int, minv, maxv: int): bool =
  ## Horizontal slider; returns true when the value changed.
  result = false
  let hov = ctx.hovered(x, y, w, h, id)
  let trackY = y + h div 2
  DrawRectangle(x.cint, trackY.cint, w.cint, 4, BgSunken)
  let frac = if maxv > minv: (value - minv).float32 / (maxv - minv).float32 else: 0.0
  DrawRectangle(x.cint, trackY.cint, int(frac * w.float32).cint, 4, AccentDim)
  let knobX = x + int(frac * (w - 10).float32)
  let knobColor = if hov: color(120, 240, 200, 255) else: Accent
  DrawRectangle(knobX.cint, (trackY - 6).cint, 10, 16, knobColor)
  if hov and ctx.inp.leftDown:
    let rel = ctx.inp.mouse.x - x.float32
    let f = max(0.0, min(1.0, rel / max(1, w - 10).float32))
    let v = minv + int(f * (maxv - minv).float32 + 0.5)
    if v != value:
      value = v
      result = true

# ------------------------------------------------------------------
# tooltip + scrollbar
# ------------------------------------------------------------------

proc tooltip*(ctx: WidgetCtx, id, tip: string) =
  if ctx.hot == id and tip.len > 0:
    let tw = MeasureText(tip.cstring, FontSmall.cint).int
    let tx = min(ctx.inp.mouse.x.int + 14, GetScreenWidth().int - tw - 20)
    let ty = min(ctx.inp.mouse.y.int + 18, GetScreenHeight().int - 24)
    DrawRectangle(tx.cint, ty.cint, (tw + 10).cint, 20, color(8, 10, 13, 235))
    DrawRectangleLinesEx(rect(tx.float32, ty.float32, (tw + 10).float32, 20), 1, BorderHi)
    text(tip, tx + 5, ty + 3, FontSmall, TextMain)

proc vScrollBar*(ctx: WidgetCtx, x, y, w, h, viewH: int, scroll: var int): bool =
  ## Vertical scrollbar for a view of height viewH inside height h.
  result = false
  if viewH <= h:
    scroll = 0
    return
  let maxScroll = viewH - h
  scroll = max(0, min(scroll, maxScroll))
  let barH = max(30, int(h.float32 * h.float32 / viewH.float32))
  let barY = y + int(scroll.float32 / maxScroll.float32 * (h - barH).float32)
  DrawRectangle(x.cint, y.cint, w.cint, h.cint, BgSunken)
  let hov = ctx.hovered(x, y, w, h)
  if ctx.inp.leftDown and (hov or ctx.hot == "scrollbar-drag"):
    ctx.hot = "scrollbar-drag"
    let rel = ctx.inp.mouse.y - y.float32 - barH.float32 / 2
    let f = max(0.0, min(1.0, rel / max(1, h - barH).float32))
    scroll = int(f * maxScroll.float32)
    result = true
  DrawRectangle((x + 2).cint, barY.cint, (w - 4).cint, barH.cint,
                if hov: ScrollBar else: color(40, 50, 62, 255))

proc hScrollBar*(ctx: WidgetCtx, x, y, w, viewW: int, scroll: var int): bool =
  ## Horizontal scrollbar for a view of width viewW inside width w.
  result = false
  if viewW <= w:
    scroll = 0
    return
  let maxScroll = viewW - w
  scroll = max(0, min(scroll, maxScroll))
  let barW = max(30, int(w.float32 * w.float32 / viewW.float32))
  let barX = x + int(scroll.float32 / maxScroll.float32 * (w - barW).float32)
  DrawRectangle(x.cint, y.cint, w.cint, 10, BgSunken)
  let hov = ctx.hovered(x, y, w, 10)
  if ctx.inp.leftDown and (hov or ctx.hot == "hscrollbar-drag"):
    ctx.hot = "hscrollbar-drag"
    let rel = ctx.inp.mouse.x - x.float32 - barW.float32 / 2
    let f = max(0.0, min(1.0, rel / max(1, w - barW).float32))
    scroll = int(f * maxScroll.float32)
    result = true
  DrawRectangle(barX.cint, (y + 2).cint, barW.cint, 6,
                if hov: ScrollBar else: color(40, 50, 62, 255))
