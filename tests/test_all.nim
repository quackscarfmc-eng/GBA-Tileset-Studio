## Engine test-suite entry point.
## Run:  nim c -r --path:src --path:third_party/zippy/src --path:third_party/nimpng tests/test_all.nim
import gts/selftest

when isMainModule:
  quit(runSelfTests())
