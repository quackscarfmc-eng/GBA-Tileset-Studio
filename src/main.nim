## GBA Tileset Studio — native desktop entry point.
##
##   gba-tileset-studio              launch the GUI
##   gba-tileset-studio --selftest   run the headless engine test-suite
##   gba-tileset-studio --export-demo <file.zip>
##                                   export the demo tileset as a Porymap ZIP
##   gba-tileset-studio --version    print version
import std/[os, strutils]
import gts/[demo, exporter, selftest]
import ui/app as appmod

const AppVersion* = "1.0.0"

proc main() =
  let args = commandLineParams()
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
      var i = 1
      while i < args.len:
        case args[i]
        of "--frames":
          inc i
          if i < args.len: appmod.gScreenshotFrame = parseInt(args[i])
        of "--load-demo":
          appmod.gLoadDemoOnStart = true
        else:
          appmod.gScreenshotPath = args[i]
        inc i
      appmod.runUi()
      quit(0)
    of "--help", "-h":
      echo "GBA Tileset Studio (Nim) v", AppVersion
      echo ""
      echo "  (no arguments)          launch the GUI"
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
      echo "Use --selftest or --export-demo for headless operation."
      quit(1)
  runUi()

when isMainModule:
  main()
