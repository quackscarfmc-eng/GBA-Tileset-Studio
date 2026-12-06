## GBA Tileset Studio — native desktop entry point.
##
##   gba-tileset-studio              launch the GUI
##   gba-tileset-studio --software   launch the GUI, forcing Mesa
##                                   software OpenGL (llvmpipe) — for
##                                   systems with a broken GLX stack
##   gba-tileset-studio --selftest   run the headless engine test-suite
##   gba-tileset-studio --export-demo <file.zip>
##                                   export the demo tileset as a Porymap ZIP
##   gba-tileset-studio --import-zip <file.zip|folder>
##                                   headless Porymap ZIP / tileset-folder
##                                   import summary (test/script path)
##   gba-tileset-studio --version    print version
import std/[os, strutils]
import gts/[demo, exporter, selftest, importzip, convert, rescale]
import ui/app as appmod

const AppVersion* = "2.2.1"

proc main() =
  var args = commandLineParams()
  # --software / --sw may appear anywhere and composes with other flags
  # (e.g. --screenshot): strip it and force Mesa software GL before any
  # window is created. GTS_GL_FALLBACK also tells runUi not to retry again.
  var i = 0
  while i < args.len:
    if args[i] == "--software" or args[i] == "--sw":
      args.delete(i)
      try:
        putEnv("__GLX_VENDOR_LIBRARY_NAME", "mesa")
        putEnv("LIBGL_ALWAYS_SOFTWARE", "1")
        putEnv(appmod.GlFallbackEnv, "1")
      except OSError:
        discard
    else:
      inc i
  if args.len > 0:
    case args[0].toLowerAscii()
    of "--selftest", "selftest":
      quit(runSelfTests())
    of "--version", "-v":
      echo "GBA Tileset Studio (Nim) v" & AppVersion
      quit(0)
    of "--export-demo", "export-demo":
      if args.len < 2:
        echo "usage: gba-tileset-studio --export-demo <output.zip>"
        quit(2)
      let sheet = buildDemoSheet()
      let res = buildPorymapZip("demo_outdoor", sheet)
      writeFile(args[1], res.zipBytes)
      echo "wrote ", args[1], " (", res.segments, " segment(s), lossless=",
        $res.lossless, ", warnings=", $res.warnings.len, ")"
      quit(0)
    of "convert":
      # headless build-pipeline verb: PNG | .tilesetproj | Porymap ZIP/folder
      #   gba-tileset-studio convert <input> -o <out.zip> [options]
      if args.len < 2:
        echo "usage: gba-tileset-studio convert <input> -o <output.zip> [options]"
        echo "  input                .png | .tilesetproj | .zip | tileset folder"
        echo "  -o, --output F.zip   output path (required)"
        echo "  --remove-empty       drop fully-transparent metatiles"
        echo "  --tile N|auto        PNG source grid: any size 8..128 (default 16) or"
        echo "                       auto = smart tile indexer (pitch/offset/gap scan)"
        echo "  --resample M         area | nearest | auto (default auto)"
        echo "  --grouped            exact colour-group indexing (lossless)"
        echo "  --no-index           raw import: keep up to 255 colours verbatim"
        echo "                          (no 16-colour palette; export warns)"
        echo "  --threshold N        grouping merge threshold dE00 (default 12)"
        echo "  --group-split        export colour groups as separate tilesets"
        echo "  --prefabs-json       include prefabs.json"
        quit(2)
      var cvt = defaultConvertOptions()
      var cvtInput = ""
      var i = 1
      while i < args.len:
        let a = args[i]
        case a
        of "-o", "--output":
          inc i
          if i < args.len: cvt.output = args[i] else: quit("convert: -o needs a path", 2)
        of "--remove-empty": cvt.removeEmpty = true
        of "--grouped": cvt.grouped = true
        of "--no-index": cvt.noIndex = true
        of "--group-split": cvt.groupSplit = true
        of "--prefabs-json": cvt.includePrefabs = true
        of "--tile":
          inc i
          if i >= args.len: quit("convert: --tile needs a value", 2)
          if args[i].toLowerAscii() == "auto": cvt.sourceTile = 0
          else:
            try: cvt.sourceTile = parseInt(args[i])
            except ValueError: quit("convert: bad --tile value: " & args[i], 2)
        of "--threshold":
          inc i
          if i >= args.len: quit("convert: --threshold needs a value", 2)
          try: cvt.groupThreshold = parseFloat(args[i])
          except ValueError: quit("convert: bad --threshold value: " & args[i], 2)
        of "--resample":
          inc i
          if i >= args.len: quit("convert: --resample needs a value", 2)
          case args[i].toLowerAscii()
          of "area": cvt.resample = rmArea
          of "nearest": cvt.resample = rmNearest
          of "auto": cvt.resample = rmAuto
          else: quit("convert: --resample wants area|nearest|auto", 2)
        elif a.startsWith("-"):
          quit("convert: unknown option: " & a, 2)
        else:
          if cvtInput.len > 0: quit("convert: one input at a time", 2)
          cvtInput = a
        inc i
      if cvtInput.len == 0:
        quit("convert: no input given (try --help)", 2)
      if cvt.output.len == 0:
        cvt.output = cvtInput.splitFile().dir / (cvtInput.splitFile().name & ".zip")
      let cres = convertPath(cvtInput, cvt)
      if cres.ok:
        stderr.writeLine(cres.summary)   # one line, stderr (build pipelines)
        quit(0)
      else:
        stderr.writeLine("convert failed: " & cres.err)
        quit(1)
    of "--import-zip", "import-zip":
      # headless Porymap ZIP / tileset-folder import (tests + scripts)
      if args.len < 2:
        echo "usage: gba-tileset-studio --import-zip <file.zip|folder>"
        quit(2)
      try:
        let imported = parsePorymapZipFile(args[1])
        echo "name: ", imported.name
        echo "metatiles: ", imported.sheet.blocks.len,
          " (grid ", imported.sheet.columns, "x", imported.sheet.rows, ")"
        echo "colour groups: ", imported.sheet.groups.len
        echo "source: ", case imported.source
                         of studioMeta: "studio_meta.json (verbatim restore)"
                         of porymap: "raw Porymap files (reconstructed)"
        quit(0)
      except CatchableError as e:
        echo "import failed: ", e.msg
        quit(1)
    of "--screenshot":
      # GUI smoke test: --screenshot <file.png> [--frames N] [--load-demo]
      #                 [--settings] [--hover X,Y] [--script "f m x,y|f d|f u|f k <code>"]
      var i = 1
      while i < args.len:
        case args[i]
        of "--frames":
          inc i
          if i < args.len: appmod.gScreenshotFrame = parseInt(args[i])
        of "--load-demo":
          appmod.gLoadDemoOnStart = true
        of "--import-file":
          inc i
          if i < args.len: appmod.gImportFileOnStart = args[i]
        of "--settings":
          appmod.gStartInSettings = true
        of "--hover":
          inc i
          if i < args.len:
            let parts = args[i].split(',')
            if parts.len == 2:
              appmod.gHoverX = parseInt(parts[0])
              appmod.gHoverY = parseInt(parts[1])
        of "--script":
          inc i
          if i < args.len:
            appmod.gScript = appmod.parseScript(args[i])
        else:
          appmod.gScreenshotPath = args[i]
        inc i
      appmod.runUi()
      quit(0)
    of "--help", "-h":
      echo "GBA Tileset Studio (Nim) v", AppVersion
      echo ""
      echo "  (no arguments)          launch the GUI"
      echo "  --software, --sw        launch the GUI with Mesa software OpenGL"
      echo "                          (for broken GPU driver stacks; the GUI"
      echo "                          also retries this automatically)"
      echo "  --selftest              run the headless engine test-suite"
      echo "  --export-demo <f.zip>   export the demo tileset as a Porymap ZIP"
      echo "  convert <in> -o out.zip headless conversion (PNG | .tilesetproj |"
      echo "                          Porymap ZIP/folder -> Porymap ZIP; see"
      echo "                          'gba-tileset-studio convert --help')"
      echo "  --import-zip <f.zip>    summarize a Porymap ZIP / folder import"
      echo "                          (headless; also accepts tileset folders)"
      echo "  --version               print version"
      quit(0)
    else:
      echo "unknown argument: ", args[0], " (try --help)"
      quit(2)
  # GUI path
  when not defined(noDisplayCheck):
    if not existsEnv("DISPLAY") and not existsEnv("WAYLAND_DISPLAY"):
      echo "No DISPLAY/WAYLAND_DISPLAY found — cannot open a window."
      echo "Use --selftest or --export-demo for headless operation, or run"
      echo "inside a graphical session / ssh -X."
      quit(1)
  runUi()

when isMainModule:
  main()
