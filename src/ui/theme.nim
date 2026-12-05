## Theme engine: colour palettes (dark / light / system), UI scale and the
## layout metrics shared by every view.
##
## Everything here is a runtime VAR, not a const, so the Settings view can
## swap them live:
##   * applyThemeKind() installs the dark or light palette; "system" asks the
##     desktop which one it prefers (gsettings / KDE / XFCE / GTK config /
##     GTK_THEME env, defaulting to dark);
##   * setUiScale() rescales every font size and layout metric, and sc()
##     scales the remaining hardcoded geometry at the call sites.
import std/[os, strutils, osproc]
import raylib

type
  ThemeKind* = enum
    thDark        # emerald on charcoal — the original studio identity
    thLight       # paper palette for bright environments
    thSystem      # follow the desktop's colour scheme

  Palette = object
    bgDeep, bgPanel, bgPanelHi, bgSunken: Color
    border, borderHi: Color
    textMain, textDim, textFaint: Color
    accent, accentDark, accentDim: Color
    amber, amberDim, danger: Color
    selectionGlow, hoverGlow: Color
    checkerDark, checkerLight, scrollBar: Color
    panelHover, accentHover, dangerHoverBg, accentBright: Color
    fieldBgFocus, scrollBarDim: Color
    hoverOutline, hoverCell: Color
    tipBg: Color
    tipShadow: Color
    toastBg, toastOk, toastBad: Color
    overlayDim: Color
    gridA, gridB, gridSub: Color
    gridPixel, gridPixelStrong: Color
    splitter, splitterHover: Color

let DarkPal = Palette(
  bgDeep: color(13, 17, 22, 255), bgPanel: color(21, 27, 34, 255),
  bgPanelHi: color(27, 35, 44, 255), bgSunken: color(15, 20, 26, 255),
  border: color(38, 48, 60, 255), borderHi: color(52, 66, 82, 255),
  textMain: color(224, 232, 238, 255), textDim: color(136, 152, 166, 255),
  textFaint: color(90, 104, 118, 255),
  accent: color(52, 211, 153, 255), accentDark: color(16, 122, 87, 255),
  accentDim: color(23, 63, 50, 255),
  amber: color(251, 191, 36, 255), amberDim: color(88, 66, 15, 255),
  danger: color(248, 113, 113, 255),
  selectionGlow: color(52, 211, 153, 200), hoverGlow: color(255, 255, 255, 22),
  checkerDark: color(38, 44, 52, 255), checkerLight: color(52, 59, 68, 255),
  scrollBar: color(48, 60, 74, 255),
  panelHover: color(38, 48, 60, 255), accentHover: color(30, 92, 72, 255),
  dangerHoverBg: color(120, 40, 40, 255), accentBright: color(120, 240, 200, 255),
  fieldBgFocus: color(11, 15, 20, 255), scrollBarDim: color(40, 50, 62, 255),
  hoverOutline: color(255, 255, 255, 200), hoverCell: color(255, 255, 255, 180),
  tipBg: color(8, 10, 13, 255),          # fully opaque: busy UI behind a tip
  tipShadow: color(0, 0, 0, 70),         # must never bleed through it
  toastBg: color(16, 22, 28, 230), toastOk: color(180, 240, 214, 255),
  toastBad: color(248, 130, 130, 255),
  overlayDim: color(0, 0, 0, 160),
  gridA: color(30, 38, 48, 200), gridB: color(24, 30, 38, 200),
  gridSub: color(20, 25, 32, 160),
  gridPixel: color(18, 23, 30, 220), gridPixelStrong: color(8, 10, 14, 255),
  splitter: color(46, 58, 72, 255), splitterHover: color(52, 211, 153, 180),
)

let LightPal = Palette(
  bgDeep: color(224, 228, 233, 255), bgPanel: color(248, 249, 251, 255),
  bgPanelHi: color(233, 237, 242, 255), bgSunken: color(220, 224, 231, 255),
  border: color(197, 204, 214, 255), borderHi: color(156, 167, 181, 255),
  textMain: color(26, 32, 40, 255), textDim: color(88, 100, 114, 255),
  textFaint: color(134, 146, 160, 255),
  accent: color(5, 150, 105, 255), accentDark: color(4, 110, 78, 255),
  accentDim: color(198, 240, 222, 255),
  amber: color(191, 118, 4, 255), amberDim: color(250, 235, 200, 255),
  danger: color(211, 47, 47, 255),
  selectionGlow: color(5, 150, 105, 220), hoverGlow: color(20, 30, 40, 16),
  checkerDark: color(214, 219, 227, 255), checkerLight: color(245, 246, 248, 255),
  scrollBar: color(172, 181, 194, 255),
  panelHover: color(226, 232, 239, 255), accentHover: color(163, 224, 199, 255),
  dangerHoverBg: color(246, 205, 205, 255), accentBright: color(4, 128, 90, 255),
  fieldBgFocus: color(253, 254, 255, 255), scrollBarDim: color(203, 211, 222, 255),
  hoverOutline: color(20, 30, 40, 170), hoverCell: color(20, 30, 40, 150),
  tipBg: color(250, 251, 253, 255),      # opaque tip background (light theme)
  tipShadow: color(30, 40, 55, 60),
  toastBg: color(252, 253, 254, 235), toastOk: color(5, 125, 90, 255),
  toastBad: color(200, 45, 45, 255),
  overlayDim: color(30, 40, 55, 110),
  gridA: color(178, 187, 199, 200), gridB: color(196, 204, 214, 190),
  gridSub: color(205, 212, 221, 160),
  gridPixel: color(205, 210, 218, 220), gridPixelStrong: color(148, 156, 168, 255),
  splitter: color(172, 181, 194, 255), splitterHover: color(5, 150, 105, 200),
)

# ---------------------------------------------------------------------------
# current theme colours (mutated by applyThemeKind)
# ---------------------------------------------------------------------------

var
  BgDeep* = DarkPal.bgDeep
  BgPanel* = DarkPal.bgPanel
  BgPanelHi* = DarkPal.bgPanelHi
  BgSunken* = DarkPal.bgSunken
  Border* = DarkPal.border
  BorderHi* = DarkPal.borderHi
  TextMain* = DarkPal.textMain
  TextDim* = DarkPal.textDim
  TextFaint* = DarkPal.textFaint
  Accent* = DarkPal.accent
  AccentDark* = DarkPal.accentDark
  AccentDim* = DarkPal.accentDim
  Amber* = DarkPal.amber
  AmberDim* = DarkPal.amberDim
  Danger* = DarkPal.danger
  SelectionGlow* = DarkPal.selectionGlow
  HoverGlow* = DarkPal.hoverGlow
  CheckerDark* = DarkPal.checkerDark
  CheckerLight* = DarkPal.checkerLight
  ScrollBar* = DarkPal.scrollBar
  PanelHover* = DarkPal.panelHover
  AccentHover* = DarkPal.accentHover
  DangerHoverBg* = DarkPal.dangerHoverBg
  AccentBright* = DarkPal.accentBright
  FieldBgFocus* = DarkPal.fieldBgFocus
  ScrollBarDim* = DarkPal.scrollBarDim
  HoverOutline* = DarkPal.hoverOutline
  HoverCell* = DarkPal.hoverCell
  TipBg* = DarkPal.tipBg
  TipShadow* = DarkPal.tipShadow
  ToastBg* = DarkPal.toastBg
  ToastOk* = DarkPal.toastOk
  ToastBad* = DarkPal.toastBad
  OverlayDim* = DarkPal.overlayDim
  GridA* = DarkPal.gridA
  GridB* = DarkPal.gridB
  GridSub* = DarkPal.gridSub
  GridPixel* = DarkPal.gridPixel
  GridPixelStrong* = DarkPal.gridPixelStrong
  Splitter* = DarkPal.splitter
  SplitterHover* = DarkPal.splitterHover

# ---------------------------------------------------------------------------
# system theme detection
# ---------------------------------------------------------------------------

proc tryCmdOut(cmd: string): string =
  ## Run a short helper command, return trimmed stdout ("" when the tool is
  ## missing or fails — never raises).
  try:
    let (outp, code) = execCmdEx(cmd)
    if code == 0: result = outp.strip()
  except CatchableError:
    discard

proc detectSystemPrefersDark*(): bool =
  ## Best-effort probe of the desktop colour scheme: GNOME/MATE/Cinnamon
  ## (gsettings), KDE (kreadconfig), XFCE (xfconf-query), GTK settings.ini,
  ## $GTK_THEME. Falls back to dark — the studio's original identity — on
  ## plain X11 / WM-only / undetectable sessions.
  when defined(macosx):
    let osx = tryCmdOut("defaults read -g AppleInterfaceStyle")
    if osx.len > 0:
      return osx.toLowerAscii().contains("dark")
  # GNOME & most GTK-based desktops
  let gs = tryCmdOut("gsettings get org.gnome.desktop.interface color-scheme")
  if gs.len > 0:
    let s = gs.toLowerAscii()
    if s.contains("dark"): return true
    if s.contains("light"): return false
  # KDE Plasma
  for kr in ["kreadconfig6", "kreadconfig5"]:
    let ks = tryCmdOut(kr & " --group General --key ColorScheme")
    if ks.len > 0:
      return ks.toLowerAscii().contains("dark")
  # XFCE
  let xf = tryCmdOut("xfconf-query -c xsettings -p /ThemeName")
  if xf.len > 0:
    return xf.toLowerAscii().contains("dark")
  # GTK config files
  for gtkver in ["gtk-3.0", "gtk-4.0"]:
    let ini = getHomeDir() / ".config" / gtkver / "settings.ini"
    if fileExists(ini):
      try:
        for ln in readFile(ini).splitLines():
          let l = ln.strip().toLowerAscii()
          if l.startsWith("gtk-application-prefer-dark-theme") and l.contains("true"):
            return true
          if l.startsWith("gtk-theme-name") and l.contains("dark"):
            return true
      except CatchableError:
        discard
  if existsEnv("GTK_THEME"):
    let t = getEnv("GTK_THEME").toLowerAscii()
    if t.contains("dark"): return true
    if t.contains("light"): return false
  result = true

var sysDarkCache = -1

proc systemPrefersDark*(): bool =
  ## Cached result of detectSystemPrefersDark() (probing spawns processes).
  if sysDarkCache < 0:
    sysDarkCache = if detectSystemPrefersDark(): 1 else: 0
  sysDarkCache == 1

# ---------------------------------------------------------------------------
# theme application
# ---------------------------------------------------------------------------

var
  gThemeKind* = thDark       # user-chosen setting
  gResolvedDark* = true      # what actually got applied

proc themeIsDark*: bool = gResolvedDark

proc applyPalette(p: Palette) =
  BgDeep = p.bgDeep
  BgPanel = p.bgPanel
  BgPanelHi = p.bgPanelHi
  BgSunken = p.bgSunken
  Border = p.border
  BorderHi = p.borderHi
  TextMain = p.textMain
  TextDim = p.textDim
  TextFaint = p.textFaint
  Accent = p.accent
  AccentDark = p.accentDark
  AccentDim = p.accentDim
  Amber = p.amber
  AmberDim = p.amberDim
  Danger = p.danger
  SelectionGlow = p.selectionGlow
  HoverGlow = p.hoverGlow
  CheckerDark = p.checkerDark
  CheckerLight = p.checkerLight
  ScrollBar = p.scrollBar
  PanelHover = p.panelHover
  AccentHover = p.accentHover
  DangerHoverBg = p.dangerHoverBg
  AccentBright = p.accentBright
  FieldBgFocus = p.fieldBgFocus
  ScrollBarDim = p.scrollBarDim
  HoverOutline = p.hoverOutline
  HoverCell = p.hoverCell
  TipBg = p.tipBg
  TipShadow = p.tipShadow
  ToastBg = p.toastBg
  ToastOk = p.toastOk
  ToastBad = p.toastBad
  OverlayDim = p.overlayDim
  GridA = p.gridA
  GridB = p.gridB
  GridSub = p.gridSub
  GridPixel = p.gridPixel
  GridPixelStrong = p.gridPixelStrong
  Splitter = p.splitter
  SplitterHover = p.splitterHover

proc applyThemeKind*(k: ThemeKind) =
  ## Install the palette for `k` into every theme var (live, no restart).
  gThemeKind = k
  let dark = case k
             of thDark: true
             of thLight: false
             of thSystem: systemPrefersDark()
  gResolvedDark = dark
  applyPalette(if dark: DarkPal else: LightPal)

# ---------------------------------------------------------------------------
# UI scale
# ---------------------------------------------------------------------------

const
  BaseFontSmall = 12
  BaseFontMedium = 14
  BaseFontLarge = 18
  BaseFontTitle = 22
  BaseHeaderH = 68
  BaseStatusH = 26
  BaseLeftPanelW = 172
  BaseRightPanelW = 296
  BaseEditorH = 268
  BasePad = 8

var uiScale* = 1.0'f32

proc sc*(v: int): int {.inline.} =
  ## Scale a base-geometry pixel by the current UI scale.
  int(v.float32 * uiScale + 0.5'f32)

var
  FontSmall* = BaseFontSmall
  FontMedium* = BaseFontMedium
  FontLarge* = BaseFontLarge
  FontTitle* = BaseFontTitle
  HeaderH* = BaseHeaderH
  StatusH* = BaseStatusH
  LeftPanelW* = BaseLeftPanelW
  RightPanelW* = BaseRightPanelW
  EditorH* = BaseEditorH
  Pad* = BasePad

proc setUiScale*(s: float32) =
  ## Rescale every font/metric var (clamped to 0.5x .. 2.5x).
  uiScale = min(2.5'f32, max(0.5'f32, s))
  FontSmall = sc(BaseFontSmall)
  FontMedium = sc(BaseFontMedium)
  FontLarge = sc(BaseFontLarge)
  FontTitle = sc(BaseFontTitle)
  HeaderH = sc(BaseHeaderH)
  StatusH = sc(BaseStatusH)
  LeftPanelW = sc(BaseLeftPanelW)
  RightPanelW = sc(BaseRightPanelW)
  EditorH = sc(BaseEditorH)
  Pad = max(4, sc(BasePad))

# ---------------------------------------------------------------------------
# shared drawing helpers
# ---------------------------------------------------------------------------

proc drawPanel*(x, y, w, h: int, sunken = false) =
  let bg = if sunken: BgSunken else: BgPanel
  DrawRectangle(x, y, w, h, bg)
  DrawRectangleLinesEx(rect(x.float32, y.float32, w.float32, h.float32), 1, Border)
