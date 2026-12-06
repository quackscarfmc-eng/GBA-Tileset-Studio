## Thin, hand-written raylib 6.x C binding — only what the studio UI needs.
## raylib is compiled STATICALLY into the binary by build.sh (zlib license).
# ---- core types (must match raylib.h exactly) ----
type
  Vector2* {.bycopy.} = object
    x*: cfloat
    y*: cfloat

  Color* {.bycopy.} = object
    r*: uint8
    g*: uint8
    b*: uint8
    a*: uint8

  Rectangle* {.bycopy.} = object
    x*: cfloat
    y*: cfloat
    width*: cfloat
    height*: cfloat

  Image* {.bycopy.} = object
    data*: pointer
    width*: cint
    height*: cint
    mipmaps*: cint
    format*: cint

  Texture* {.bycopy.} = object
    id*: cuint
    width*: cint
    height*: cint
    mipmaps*: cint
    format*: cint

{.push callconv: cdecl, importc.}

# ---- core ----
proc InitWindow*(width: cint, height: cint, title: cstring)
proc CloseWindow*()
proc IsWindowReady*(): bool
proc WindowShouldClose*(): bool
proc SetTargetFPS*(fps: cint)
proc GetScreenWidth*(): cint
proc GetScreenHeight*(): cint
proc GetWindowPosition*(): Vector2
proc SetWindowPosition*(x: cint, y: cint)
proc GetTime*(): cdouble
proc SetExitKey*(key: cint)
proc SetConfigFlags*(flags: cuint)
proc GetRandomValue*(min: cint, max: cint): cint
proc SetWindowSize*(width: cint, height: cint)
proc GetCurrentMonitor*(): cint
proc GetMonitorWidth*(monitor: cint): cint
proc GetMonitorHeight*(monitor: cint): cint

# ---- input ----
proc IsKeyPressed*(key: cint): bool
proc IsKeyDown*(key: cint): bool
proc IsKeyReleased*(key: cint): bool
proc GetKeyPressed*(): cint
proc GetCharPressed*(): cint
proc IsMouseButtonPressed*(button: cint): bool
proc IsMouseButtonDown*(button: cint): bool
proc IsMouseButtonReleased*(button: cint): bool
proc GetMousePosition*(): Vector2
proc GetMouseWheelMove*(): cfloat
proc SetMouseCursor*(cursor: cint)
proc SetMousePosition*(x: cint, y: cint)
proc GetTouchX*(): cint
proc GetTouchY*(): cint

# ---- clipboard ----
proc SetClipboardText*(text: cstring)
proc GetClipboardText*(): cstring

# ---- drawing ----
proc BeginDrawing*()
proc EndDrawing*()
proc ClearBackground*(color: Color)
proc BeginScissorMode*(x: cint, y: cint, width: cint, height: cint)
proc EndScissorMode*()

# ---- shapes / text ----
proc DrawRectangle*(posX: cint, posY: cint, width: cint, height: cint, color: Color)
proc DrawRectangleLines*(posX: cint, posY: cint, width: cint, height: cint, color: Color)
proc DrawRectangleLinesEx*(rect: Rectangle, lineThick: cfloat, color: Color)
proc DrawText*(text: cstring, posX: cint, posY: cint, fontSize: cint, color: Color)
proc MeasureText*(text: cstring, fontSize: cint): cint
proc Fade*(color: Color, alpha: cfloat): Color

# ---- textures ----
proc LoadTextureFromImage*(image: Image): Texture
proc UnloadTexture*(texture: Texture)
proc UpdateTexture*(texture: Texture, pixels: pointer)
proc SetTextureFilter*(texture: Texture, filter: cint)
proc DrawTexture*(texture: Texture, posX: cint, posY: cint, tint: Color)
proc DrawTexturePro*(texture: Texture, source: Rectangle, dest: Rectangle,
                     origin: Vector2, rotation: cfloat, tint: Color)
proc GenImageColor*(width: cint, height: cint, color: Color): Image
proc UnloadImage*(image: Image)

{.pop.}

# ---- constants ----
const
  MouseLeft* = 0
  MouseRight* = 1
  MouseMiddle* = 2

  KeyNull* = 0
  KeySpace* = 32
  KeyApostrophe* = 39
  KeyComma* = 44
  KeyMinus* = 45
  KeyPeriod* = 46
  KeySlash* = 47
  KeyZero* = 48
  KeyNine* = 57
  KeySemicolon* = 59
  KeyEqual* = 61
  KeyA* = 65
  KeyB* = 66
  KeyC* = 67
  KeyD* = 68
  KeyE* = 69
  KeyF* = 70
  KeyG* = 71
  KeyH* = 72
  KeyI* = 73
  KeyJ* = 74
  KeyK* = 75
  KeyL* = 76
  KeyM* = 77
  KeyN* = 78
  KeyO* = 79
  KeyP* = 80
  KeyQ* = 81
  KeyR* = 82
  KeyS* = 83
  KeyT* = 84
  KeyU* = 85
  KeyV* = 86
  KeyW* = 87
  KeyX* = 88
  KeyY* = 89
  KeyZ* = 90
  KeyEscape* = 256
  KeyEnter* = 257
  KeyTab* = 258
  KeyBackspace* = 259
  KeyRight* = 262
  KeyLeft* = 263
  KeyDown* = 264
  KeyUp* = 265
  KeyDelete* = 261
  KeyEnd* = 269
  KeyLeftControl* = 341
  KeyLeftShift* = 342
  KeyLeftAlt* = 343
  KeyRightControl* = 345
  KeyRightShift* = 346
  KeyKpAdd* = 334
  KeyKpSubtract* = 333
  KeyKpEnter* = 335

  FlagWindowResizable* = 0x00000004
  FlagVsyncHint* = 0x00000040
  FlagMsaa4xHint* = 0x00000020

  MouseCursorDefault* = 0
  MouseCursorResizeEW* = 10      # <->
  MouseCursorResizeNS* = 11      # up/down arrows

  TextFilterPoint* = 0
  PixelFormatUncompressedR8G8B8A8* = 1

proc color*(r, g, b, a: uint8 or int): Color {.inline.} =
  Color(r: uint8(r), g: uint8(g), b: uint8(b), a: uint8(a))

proc rect*(x, y, w, h: float32): Rectangle {.inline.} =
  Rectangle(x: x, y: y, width: w, height: h)

proc v2*(x, y: float32): Vector2 {.inline.} =
  Vector2(x: x, y: y)

proc DrawTriangle*(v1: Vector2, v2: Vector2, v3: Vector2, c: Color) {.cdecl, importc.}

type
  FilePathList* {.bycopy.} = object
    capacity*: cuint
    count*: cuint
    paths*: ptr ptr cchar

proc IsFileDropped*(): bool {.cdecl, importc.}
proc LoadDroppedFiles*(): FilePathList {.cdecl, importc.}
proc UnloadDroppedFiles*(files: FilePathList) {.cdecl, importc.}
proc DrawCircle*(centerX: cint, centerY: cint, radius: cfloat, c: Color) {.cdecl, importc.}
proc SetWindowMinSize*(w: cint, h: cint) {.cdecl, importc.}

# int-arg conveniences (Nim int -> cint/cfloat) so UI code can pass plain ints
proc DrawRectangle*(x, y, w, h: int, c: Color) {.inline.} =
  DrawRectangle(x.cint, y.cint, w.cint, h.cint, c)

proc DrawCircle*(cx, cy, r: int, c: Color) {.inline.} =
  DrawCircle(cx.cint, cy.cint, r.cfloat, c)

proc BeginScissorMode*(x, y, w, h: int) {.inline.} =
  BeginScissorMode(x.cint, y.cint, w.cint, h.cint)

proc SetWindowMinSize*(w, h: int) {.inline.} =
  SetWindowMinSize(w.cint, h.cint)

proc SetWindowSize*(w, h: int) {.inline.} =
  SetWindowSize(w.cint, h.cint)

proc SetMousePosition*(x, y: int) {.inline.} =
  SetMousePosition(x.cint, y.cint)

proc TakeScreenshot*(fileName: cstring) {.cdecl, importc.}
proc IsWindowState*(flag: cuint): bool {.cdecl, importc.}
