## Native file dialogs + message boxes via tinyfiledialogs (zlib licence,
## vendored in third_party/). Falls back to console prompts when no dialog
## helper (zenity/kdialog/…) exists — still fully usable over SSH.
{.compile: "../../third_party/tinyfiledialogs/tinyfiledialogs.c".}

{.push cdecl, importc.}
proc tinyfd_openFileDialog*(aTitle: cstring, aDefaultPathAndFile: cstring,
                            aNumOfFilterPatterns: cint,
                            aFilterPatterns: cstringArray,
                            aSingleFilterDescription: cstring,
                            aAllowMultipleSelects: cint): cstring
proc tinyfd_saveFileDialog*(aTitle: cstring, aDefaultPathAndFile: cstring,
                            aNumOfFilterPatterns: cint,
                            aFilterPatterns: cstringArray,
                            aSingleFilterDescription: cstring): cstring
proc tinyfd_messageBox*(aTitle: cstring, aMessage: cstring, aDialogType: cstring,
                        aIconType: cstring, aDefaultButton: cint): cint
proc tinyfd_notifyPopup*(aTitle: cstring, aMessage: cstring, aIconType: cstring)
{.pop.}

import std/[os]

proc openPngDialog*(defaultPath: string): string =
  var patterns = allocCstringArray(["*.png"])
  defer: patterns.deallocCstringArray()
  let res = tinyfd_openFileDialog("Import PNG tilesheet",
                                  defaultPath.cstring, 1, patterns,
                                  "PNG image".cstring, 0)
  if not res.isNil: $res else: ""

proc openTilesheetDialog*(defaultPath: string): string =
  ## PNG tilesheet OR Porymap ZIP / exported tileset — one import entry point.
  var patterns = allocCstringArray(["*.png", "*.zip"])
  defer: patterns.deallocCstringArray()
  let res = tinyfd_openFileDialog("Import tilesheet (PNG or Porymap ZIP)",
                                  defaultPath.cstring, 2, patterns,
                                  "PNG image or Porymap tileset ZIP".cstring, 0)
  if not res.isNil: $res else: ""

proc openProjectDialog*(defaultPath: string): string =
  var patterns = allocCstringArray(["*.tilesetproj"])
  defer: patterns.deallocCstringArray()
  let res = tinyfd_openFileDialog("Open .tilesetproj project",
                                  defaultPath.cstring, 1, patterns,
                                  "GBA Tileset Studio project".cstring, 0)
  if not res.isNil: $res else: ""

proc saveProjectDialog*(defaultPath: string): string =
  var patterns = allocCstringArray(["*.tilesetproj"])
  defer: patterns.deallocCstringArray()
  let res = tinyfd_saveFileDialog("Save .tilesetproj project",
                                  defaultPath.cstring, 1, patterns,
                                  "GBA Tileset Studio project".cstring)
  if not res.isNil: $res else: ""

proc saveZipDialog*(defaultPath: string): string =
  var patterns = allocCstringArray(["*.zip"])
  defer: patterns.deallocCstringArray()
  let res = tinyfd_saveFileDialog("Export Porymap ZIP",
                                  defaultPath.cstring, 1, patterns,
                                  "Porymap tileset ZIP".cstring)
  if not res.isNil: $res else: ""

proc openPaletteDialog*(defaultPath: string): string =
  ## JASC .pal or GIMP .gpl picker; "" on cancel.
  var patterns = allocCstringArray(["*.pal", "*.gpl"])
  defer: patterns.deallocCstringArray()
  let res = tinyfd_openFileDialog("Import palette",
                                  defaultPath.cstring, 2, patterns,
                                  "JASC-PAL or GIMP palette".cstring, 0)
  if not res.isNil: $res else: ""

proc savePaletteDialog*(defaultPath: string): string =
  var patterns = allocCstringArray(["*.pal", "*.gpl"])
  defer: patterns.deallocCstringArray()
  let res = tinyfd_saveFileDialog("Export palette",
                                  defaultPath.cstring, 2, patterns,
                                  "JASC-PAL or GIMP palette".cstring)
  if not res.isNil: $res else: ""

proc askConfirm*(title, message: string): bool =
  tinyfd_messageBox(title.cstring, message.cstring, "yesno".cstring,
                    "question".cstring, 1) == 1

proc notifyInfo*(title, message: string) =
  tinyfd_notifyPopup(title.cstring, message.cstring, "info".cstring)
