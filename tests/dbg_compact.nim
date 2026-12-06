import std/[strutils, sequtils, tables, sets]
import gts/[types, color, ciede, sheet]

var sh = Tilesheet(name: "compact", columns: 2, rows: 1,
                   palette: newSeqWith(16, TransparentColor))
sh.palette[1] = GbaColor(r: 10, g: 20, b: 30)
sh.palette[2] = GbaColor(r: 1, g: 2, b: 3)
sh.palette[3] = GbaColor(r: 8, g: 8, b: 8)
sh.palette[5] = GbaColor(r: 31, g: 31, b: 0)
sh.palette[7] = sh.palette[2]
var blk = newBlankBlock(0)
for i in 0 ..< 256:
  blk.bottom[i] = uint8(1 + i mod 3)
sh.blocks.add blk
sh.blocks.add newBlankBlock(1)
let palBefore = sh.palette
let pxBefore = sh.blocks[0].bottom
compactPalette(sh)
echo "opaque after: ", opaqueCount(sh.palette)
for i, c in sh.palette:
  if not isMagenta(c): echo "  slot ", i, ": ", c
for i in 0 ..< 256:
  let o = int(pxBefore[i]); let n = int(sh.blocks[0].bottom[i])
  if bgr15(palBefore[o]) != bgr15(sh.palette[n]):
    echo "MISMATCH at ", i, ": old idx ", o, " ", palBefore[o], " -> new idx ", n, " ", sh.palette[n]
    break
echo "done"
