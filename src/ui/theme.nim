## Emerald/amber dark theme — the original studio identity, plus layout
## metrics shared by every view.
import raylib

const
  # palette (emerald / amber on charcoal)
  BgDeep* = color(13, 17, 22, 255)
  BgPanel* = color(21, 27, 34, 255)
  BgPanelHi* = color(27, 35, 44, 255)
  BgSunken* = color(15, 20, 26, 255)
  Border* = color(38, 48, 60, 255)
  BorderHi* = color(52, 66, 82, 255)
  TextMain* = color(224, 232, 238, 255)
  TextDim* = color(136, 152, 166, 255)
  TextFaint* = color(90, 104, 118, 255)
  Accent* = color(52, 211, 153, 255)      # emerald 400
  AccentDark* = color(16, 122, 87, 255)
  AccentDim* = color(23, 63, 50, 255)
  Amber* = color(251, 191, 36, 255)       # amber 400
  AmberDim* = color(88, 66, 15, 255)
  Danger* = color(248, 113, 113, 255)
  SelectionGlow* = color(52, 211, 153, 200)
  HoverGlow* = color(255, 255, 255, 22)
  CheckerDark* = color(38, 44, 52, 255)
  CheckerLight* = color(52, 59, 68, 255)
  ScrollBar* = color(48, 60, 74, 255)

  FontSmall* = 12
  FontMedium* = 14
  FontLarge* = 18
  FontTitle* = 22

  HeaderH* = 68
  StatusH* = 26
  LeftPanelW* = 172
  RightPanelW* = 296
  EditorH* = 268
  Pad* = 8

proc drawPanel*(x, y, w, h: int, sunken = false) =
  let bg = if sunken: BgSunken else: BgPanel
  DrawRectangle(x.cint, y.cint, w.cint, h.cint, bg)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, Border)
