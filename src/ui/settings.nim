## Persistent user settings — theme (dark / light / system), UI scale and
## pane sizes — stored as a tiny JSON file in
## ~/.local/share/gba-tileset-studio/settings.json. Reading is
## failure-tolerant: a missing or malformed file just yields the defaults
## (settings must never keep the app from starting).
import std/[os, json, strutils]
import theme

export theme.ThemeKind

type
  Settings* = object
    theme*: ThemeKind
    scale*: float32
    # pane sizes in BASE px (at 1.0 UI scale; they multiply by the current
    # scale so a saved layout follows font/zoom changes). 0 = theme default.
    paneLeft*: int
    paneRight*: int
    paneEditH*: int
    # remembered window bounds (P2-5); 0 = default size/position
    winX*: int
    winY*: int
    winW*: int
    winH*: int
    # recently opened .tilesetproj files (most recent first, max 6)
    recentFiles*: seq[string]

proc defaultSettings*(): Settings =
  Settings(theme: thDark, scale: 1.0'f32)

proc settingsPath*(): string =
  getHomeDir() / ".local" / "share" / "gba-tileset-studio" / "settings.json"

proc themeToString*(k: ThemeKind): string =
  case k
  of thDark: "dark"
  of thLight: "light"
  of thSystem: "system"

proc themeFromString*(s: string): ThemeKind =
  case s.toLowerAscii()
  of "light": thLight
  of "system": thSystem
  else: thDark

proc clampPane(v, lo, hi: int): int {.inline.} =
  if v == 0: 0
  else: max(lo, min(hi, v))

proc loadSettings*(): Settings =
  result = defaultSettings()
  try:
    let j = parseFile(settingsPath())
    if j.hasKey("theme"):
      result.theme = themeFromString(j["theme"].getStr())
    if j.hasKey("scale"):
      let s = j["scale"].getFloat()
      if s >= 0.75 and s <= 2.0:
        result.scale = s.float32
    if j.hasKey("paneLeft"):
      result.paneLeft = clampPane(j["paneLeft"].getInt(), 130, 560)
    if j.hasKey("paneRight"):
      result.paneRight = clampPane(j["paneRight"].getInt(), 200, 700)
    if j.hasKey("paneEditH"):
      result.paneEditH = clampPane(j["paneEditH"].getInt(), 110, 700)
    if j.hasKey("winX"):
      result.winX = j["winX"].getInt()
    if j.hasKey("winY"):
      result.winY = j["winY"].getInt()
    if j.hasKey("winW"):
      result.winW = j["winW"].getInt()
    if j.hasKey("winH"):
      result.winH = j["winH"].getInt()
    if j.hasKey("recentFiles") and j["recentFiles"].kind == JArray:
      for v in j["recentFiles"]:
        if v.kind == JString and result.recentFiles.len < 6:
          result.recentFiles.add v.getStr()
  except CatchableError:
    discard

proc saveSettings*(s: Settings) =
  try:
    createDir(settingsPath().parentDir())
    let j = %*{"theme": themeToString(s.theme), "scale": s.scale.float,
               "paneLeft": s.paneLeft, "paneRight": s.paneRight,
               "paneEditH": s.paneEditH,
               "winX": s.winX, "winY": s.winY, "winW": s.winW, "winH": s.winH,
               "recentFiles": s.recentFiles}
    writeFile(settingsPath(), j.pretty())
  except CatchableError:
    discard

proc applySettings*(s: Settings) =
  ## Install theme colours + UI scale into the theme engine.
  applyThemeKind(s.theme)
  setUiScale(s.scale)
