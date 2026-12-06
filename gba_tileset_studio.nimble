# Nim package metadata. NOTE: the supported build path is ./build.sh
# (it compiles raylib statically and links the X11/OpenGL system libs).
version       = "2.2.1"
author        = "GBA Tileset Studio contributors"
description   = "Native Nim desktop studio for pokeemerald tilesets (Porymap metatile editor + ZIP exporter)"
license       = "MIT"
srcDir        = "src"
bin           = @["gba-tileset-studio"
                 ]

skipDirs = @[".build", "build", "release", "third_party"]
