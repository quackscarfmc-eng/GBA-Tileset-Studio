# include of ui/app.nim (P2-0 per-view split) — shares app.nim imports/types
proc drawToasts(app: App, L: Layout) =
  var y = L.H - StatusH - sc(44)
  for i in countdown(app.toasts.len - 1, max(0, app.toasts.len - 4)):
    let t = app.toasts[i]
    let age = GetTime() - t.born
    if age > 3.8: continue
    let alpha = if age < 3.3: 1.0 else: 1.0 - (age - 3.3) / 0.5
    let tw = MeasureText(t.msg.cstring, FontMedium.cint).int
    let tx = L.W - tw - sc(46)
    let boxW = tw + sc(24)
    let boxH = sc(30)
    DrawRectangle(tx, y, boxW, boxH,
                  color(ToastBg.r.int, ToastBg.g.int, ToastBg.b.int,
                        int(ToastBg.a.float32 * alpha)))
    DrawRectangleLinesEx(rect(tx.float32, y.float32, boxW.float32, boxH.float32), 1,
                         if t.bad: Danger else: Accent)
    let tc = if t.bad: ToastBad else: ToastOk
    DrawText(t.msg.cstring, (tx + sc(12)).cint, (y + sc(7)).cint, FontMedium.cint,
             color(tc.r.int, tc.g.int, tc.b.int, int(255'f32 * alpha)))
    dec y, sc(36)

# ------------------------------------------------------------------
# shortcuts + frame
# ------------------------------------------------------------------
