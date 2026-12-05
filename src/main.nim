## GBA Tileset Studio — native desktop entry point.
##
##   gba-tileset-studio              launch the GUI
##   gba-tileset-studio --software   launch the GUI, forcing Mesa
##                                   software OpenGL (llvmpipe) — for
##                                   systems with a broken GLX stack
##   gba-tileset-studio --selftest   run the headless engine test-suite
##   gba-tileset-studio --export-demo <file.zip>
##                                   export the demo tileset as a Porymap ZIP
##   gba-tileset-studio --version    print version
import std/[os, strutils]
import gts/[demo, exporter, selftest]
import ui/app as appmod

const AppVersion* = "1.2.0"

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
