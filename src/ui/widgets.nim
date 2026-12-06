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
    # tooltip deferral: registered while widgets draw, flushed at the very
    # END of the frame by flushTooltip() so tips float in front of every
    # other layer (an inline-drawn tip is overpainted by later views).
    tipText*: string         # tooltip wanted this frame ("" = none)
    tipForId*: string        # id of the widget requesting it
    tipDwellFor*: string     # id accumulating hover-dwell time
    tipDwellSince*: float64
    noTipDelay*: bool        # bypass the dwell delay (screenshot smoke tests)
    # hit-test clip rect: while a scrolled panel draws its content, hover /
    # click only register inside this rect (content scrolled out of view is
    # inert even though its coordinates still overlap other views)
    clipOn*: bool
    clipX*, clipY*, clipW*, clipH*: int

proc pointIn*(p: Vector2, x, y, w, h: int): bool {.inline.} =
  p.x >= x.float32 and p.x < (x + w).float32 and
    p.y >= y.float32 and p.y < (y + h).float32

proc consumeClick*(ctx: WidgetCtx, x, y, w, h: int): bool =
  ## True when the left button was pressed inside the rect this frame.
  if ctx.clipOn and not ctx.inp.mouse.pointIn(ctx.clipX, ctx.clipY, ctx.clipW, ctx.clipH):
    return false
  ctx.inp.leftPressed and ctx.inp.mouse.pointIn(x, y, w, h)

proc hovered*(ctx: WidgetCtx, x, y, w, h: int, id = ""): bool =
  if ctx.clipOn and not ctx.inp.mouse.pointIn(ctx.clipX, ctx.clipY, ctx.clipW, ctx.clipH):
    return false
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
    bg = DangerHoverBg; border = Danger
  if hov:
    bg = if accent: AccentHover else: PanelHover
  DrawRectangle(x, y, w, h, bg)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, border)
  let fg = if enabled: (if accent: Accent else: TextMain) else: TextFaint
  textC(label, x, y + (h - FontMedium - sc(4)) div 2, w, FontMedium, fg)
  result = enabled and ctx.consumeClick(x, y, w, h)

proc toggle*(ctx: WidgetCtx, id: string, x, y, w, h: int, label: string,
             on: bool): bool =
  ## Returns TRUE only on the frame the toggle is clicked (like button/tabButton).
  ## Call sites flip their state in the body: `if toggle(.., on): state = not state`.
  ## (The old "returns the new state" contract caused silent double-flip bugs —
  ## e.g. a grid toggle that toggled itself straight back — so every caller now
  ## uses this one consistent clicked-this-frame semantic.)
  let hov = ctx.hovered(x, y, w, h, id)
  let bg = if on: AccentDim elif hov: BgPanelHi else: BgPanel
  let border = if on: Accent else: BorderHi
  DrawRectangle(x, y, w, h, bg)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, border)
  textC(label, x, y + (h - FontMedium - sc(4)) div 2, w, FontMedium,
        if on: Accent else: TextMain)
  result = ctx.consumeClick(x, y, w, h)

proc tabButton*(ctx: WidgetCtx, id: string, x, y, w, h: int, label: string,
                on: bool): bool =
  let hov = ctx.hovered(x, y, w, h, id)
  if on:
    DrawRectangle(x.cint, y.cint, w.cint, h.cint, AccentDim)
    DrawRectangle(x.cint, (y + h - 2).cint, w.cint, 2, Accent)
  elif hov:
    DrawRectangle(x, y, w, h, HoverGlow)
  textC(label, x, y + (h - FontMedium - sc(4)) div 2, w, FontMedium,
        if on: Accent else: TextMain)
  result = ctx.consumeClick(x, y, w, h)

# ------------------------------------------------------------------
# settings button (raised, with a sliders glyph — hard to miss)
# ------------------------------------------------------------------

proc drawSlidersIcon*(x, y, s: int, c: Color) =
  ## Tiny "settings sliders" glyph drawn from plain rects (s = square size).
  let l = max(2, s div 5)
  let rows = [y + s div 5, y + s div 2, y + (4 * s) div 5]
  for ry in rows:
    DrawRectangle(x, ry, s - l, l, c)
  let k = max(3, s div 3)
  let knobs = [x + (2 * s) div 5, x + (4 * s) div 5, x + s div 5]
  for i, kx in knobs:
    DrawRectangle(kx - k div 2, rows[i] - (k - l) div 2, k, k, c)

proc settingsButton*(ctx: WidgetCtx, id: string, x, y, w, h: int,
                     on: bool): bool =
  ## The always-visible Settings control: a raised, bordered button with a
  ## sliders icon, accent-tinted while the settings page is open.
  let hov = ctx.hovered(x, y, w, h, id)
  let bg = if on: AccentDim elif hov: PanelHover else: BgPanelHi
  let border = if on: Accent elif hov: Border else: BorderHi
  DrawRectangle(x, y, w, h, bg)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, border)
  let ic = sc(11)
  let fg = if on: Accent else: TextMain
  drawSlidersIcon(x + sc(8), y + (h - ic) div 2, ic, fg)
  textC("Settings", x + sc(20), y + (h - FontMedium - sc(4)) div 2, w - sc(24),
        FontMedium, fg)
  result = ctx.consumeClick(x, y, w, h)

# ------------------------------------------------------------------
# text field
# ------------------------------------------------------------------

proc textField*(ctx: WidgetCtx, id: string, x, y, w, h: int,
                textBuf: var string, placeholder = "", numeric = false): bool =
  ## Single-line text field. Returns true when the text changed this frame.
  let focused = ctx.focusText == id
  let hov = ctx.hovered(x, y, w, h, id)
  let bg = if focused: FieldBgFocus else: BgSunken
  DrawRectangle(x, y, w, h, bg)
  let border = if focused: Accent elif hov: BorderHi else: Border
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, border)
  let display = if textBuf.len > 0: textBuf else: placeholder
  let fg = if textBuf.len > 0: TextMain else: TextFaint
  DrawText(display.cstring, (x + sc(8)).cint, (y + (h - FontMedium - sc(4)) div 2).cint,
           FontMedium.cint, fg)
  if focused:
    let tw = MeasureText(textBuf.cstring, FontMedium.cint).int
    if int(ctx.time * 2.0) mod 2 == 0:
      DrawRectangle((x + sc(8) + tw + 1).cint, (y + sc(5)).cint, 1, (h - sc(10)).cint, Accent)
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
      textBuf.delete(cut..textBuf.len - 1)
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
  DrawRectangle(x, y, w, h, if hov: BgPanelHi else: BgSunken)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1,
                       if open: Accent elif hov: BorderHi else: Border)
  text(truncTo(label, w - sc(40)), x + sc(8), y + (h - FontMedium - sc(4)) div 2, FontMedium, TextMain)
  let cx = x + w - sc(16)
  let cy = y + h div 2
  DrawTriangle(v2(cx.float32, (cy - sc(3)).float32), v2((cx + sc(8)).float32, (cy - sc(3)).float32),
               v2((cx + sc(4)).float32, (cy + sc(3)).float32), if open: Accent else: TextDim)
  if ctx.consumeClick(x, y, w, h):
    if open: ctx.activeCombo = ""
    else:
      ctx.activeCombo = id
      ctx.comboScroll = 0
  if not open: return
  let itemsSeq = @items
  let headerRect = (x, y, w, h)
  let listH = min(items.len, 10) * sc(24) + sc(2)
  let pw = max(w, sc(200))
  ctx.popups.add proc() =
    let px = x
    let py = y + h + 2
    DrawRectangle(px, py, pw, listH, BgPanel)
    DrawRectangleLinesEx(rect(px.float32, py.float32, pw.float32, listH.float32), 1, BorderHi)
    BeginScissorMode(px, py, pw, listH)
    let rowH = sc(24)
    for i in 0 ..< itemsSeq.len:
      let rowY = py + sc(2) + i * rowH - int(ctx.comboScroll)
      if rowY < py - rowH or rowY > py + listH: continue
      let isSel = i == selected
      let isHov = ctx.inp.mouse.pointIn(px + 1, rowY, pw - 2, rowH)
      if isSel:
        DrawRectangle(px + 1, rowY, pw - 2, rowH, AccentDim)
      elif isHov:
        DrawRectangle(px + 1, rowY, pw - 2, rowH, HoverGlow)
      text(truncTo(itemsSeq[i], pw - sc(20)), px + sc(10), rowY + (rowH - FontSmall - sc(4)) div 2,
           FontSmall, if isSel: Accent else: TextMain)
      if ctx.inp.leftPressed and isHov:
        ctx.activeCombo = ""
        if onPick != nil: onPick(i)
    EndScissorMode()
    if ctx.inp.wheel != 0 and ctx.inp.mouse.pointIn(px, py, pw, listH):
      ctx.comboScroll = max(0.0,
        min(float32(max(0, itemsSeq.len * sc(24) - listH)), ctx.comboScroll - ctx.inp.wheel * sc(24).float32))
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
  DrawRectangle(x, trackY, w, sc(4), BgSunken)
  let frac = if maxv > minv: (value - minv).float32 / (maxv - minv).float32 else: 0.0
  DrawRectangle(x, trackY, int(frac * w.float32), sc(4), AccentDim)
  let knobX = x + int(frac * (w - sc(10)).float32)
  let knobColor = if hov: AccentBright else: Accent
  DrawRectangle(knobX, trackY - sc(6), sc(10), sc(16), knobColor)
  if hov and ctx.inp.leftDown:
    let rel = ctx.inp.mouse.x - x.float32
    let f = max(0.0, min(1.0, rel / max(1, w - sc(10)).float32))
    let v = minv + int(f * (maxv - minv).float32 + 0.5)
    if v != value:
      value = v
      result = true

# ------------------------------------------------------------------
# tooltip + scrollbar
# ------------------------------------------------------------------

const TipDwellSec* = 0.3   # hover time before a tooltip appears

proc tooltip*(ctx: WidgetCtx, id, tip: string) =
  ## Register a tooltip for the currently hovered widget `id`. The tip is
  ## NOT drawn here: it is deferred to flushTooltip(), called at the very
  ## end of the frame, so it renders in front of every other layer of the
  ## window instead of being hidden behind views that draw later.
  if tip.len == 0 or ctx.hot != id:
    return
  ctx.tipText = tip
  ctx.tipForId = id

proc flushTooltip*(ctx: WidgetCtx) =
  ## Draw this frame's tooltip. Call exactly once per frame, AFTER all
  ## views, modals, popups and toasts have been drawn.
  let tip = ctx.tipText
  let forId = ctx.tipForId
  ctx.tipText = ""
  ctx.tipForId = ""
  if tip.len == 0 or forId.len == 0:
    ctx.tipDwellFor = ""   # nothing hovered: restart dwell next time
    return
  if forId != ctx.tipDwellFor:
    ctx.tipDwellFor = forId
    ctx.tipDwellSince = ctx.time
    if not ctx.noTipDelay:
      return               # show after TipDwellSec of continuous hover
  if ctx.time - ctx.tipDwellSince < TipDwellSec and not ctx.noTipDelay:
    return
  let tw = MeasureText(tip.cstring, FontSmall.cint).int
  let bw = tw + sc(10)
  let bh = sc(20)
  let tx = min(ctx.inp.mouse.x.int + sc(14), GetScreenWidth().int - bw - sc(8))
  let ty = min(ctx.inp.mouse.y.int + sc(18), GetScreenHeight().int - bh - sc(4))
  # shadow first, then the opaque plate: the tip is the last thing drawn in
  # the frame, so it floats in front of views, panes, modals, popups and
  # toasts; the opaque background guarantees no busy UI bleeds through it.
  DrawRectangle(tx + sc(2), ty + sc(2), bw, bh, TipShadow)
  DrawRectangle(tx, ty, bw, bh, TipBg)
  DrawRectangleLinesEx(rect(tx.float32, ty.float32, bw.float32, bh.float32), 1, BorderHi)
  text(tip, tx + sc(5), ty + sc(3), FontSmall, TextMain)

proc vScrollBar*(ctx: WidgetCtx, x, y, w, h, viewH: int, scroll: var int): bool =
  ## Vertical scrollbar for a view of height viewH inside height h.
  result = false
  if viewH <= h:
    scroll = 0
    return
  let maxScroll = viewH - h
  scroll = max(0, min(scroll, maxScroll))
  let barH = max(sc(30), int(h.float32 * h.float32 / viewH.float32))
  let barY = y + int(scroll.float32 / maxScroll.float32 * (h - barH).float32)
  DrawRectangle(x, y, w, h, BgSunken)
  let hov = ctx.hovered(x, y, w, h)
  if ctx.inp.leftDown and (hov or ctx.hot == "scrollbar-drag"):
    ctx.hot = "scrollbar-drag"
    let rel = ctx.inp.mouse.y - y.float32 - barH.float32 / 2
    let f = max(0.0, min(1.0, rel / max(1, h - barH).float32))
    scroll = int(f * maxScroll.float32)
    result = true
  DrawRectangle(x + sc(2), barY, w - sc(4), barH,
                if hov: ScrollBar else: ScrollBarDim)

proc hScrollBar*(ctx: WidgetCtx, x, y, w, viewW: int, scroll: var int): bool =
  ## Horizontal scrollbar for a view of width viewW inside width w.
  result = false
  if viewW <= w:
    scroll = 0
    return
  let maxScroll = viewW - w
  scroll = max(0, min(scroll, maxScroll))
  let barW = max(sc(30), int(w.float32 * w.float32 / viewW.float32))
  let barX = x + int(scroll.float32 / maxScroll.float32 * (w - barW).float32)
  DrawRectangle(x, y, w, sc(10), BgSunken)
  let hov = ctx.hovered(x, y, w, sc(10))
  if ctx.inp.leftDown and (hov or ctx.hot == "hscrollbar-drag"):
    ctx.hot = "hscrollbar-drag"
    let rel = ctx.inp.mouse.x - x.float32 - barW.float32 / 2
    let f = max(0.0, min(1.0, rel / max(1, w - barW).float32))
    scroll = int(f * maxScroll.float32)
    result = true
  DrawRectangle(barX, y + sc(2), barW, sc(6),
                if hov: ScrollBar else: ScrollBarDim)
