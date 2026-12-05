## Core data model for GBA Tileset Studio (Nim port, v2 — 16×16 block engine).
##
## The primary editing unit is a 16×16 "block" — what Porymap shows as a
## metatile. 8×8 hardware subtiles exist only at export/import granularity:
## `exporter` slices blocks into deduplicated subtile patches, the importer
## reassembles blocks from pixels. Structure mirrors the TypeScript engine
## (`src/lib/gba/types.ts`) so `.tilesetproj` files and Porymap ZIPs stay
## bit-compatible with the web app.
import std/[strutils]

const
  BlockColumns* = 8        ## blocks per sheet row (standard Porymap layout)
  BlockPx* = 16            ## pixels per block edge
  SubtilePx* = 8           ## hardware subtile edge (export/import granularity)
  LayerPixels* = BlockPx * BlockPx  ## entries per block layer (256)
  MaxColorGroups* = 16     ## GBA palette slots per tileset
  OpaqueColorsPerPalette* = 15      ## index 0 reserved for transparency
  MaxMetatilesPerSegment* = 512     ## pokeemerald tileset limit
  MaxTilesPerSegment* = 1024        ## pokeemerald hardware tile limit
  SubtileColumns* = 16              ## 8×8 subtiles per tiles.png row (128 px)

type
  GbaColor* = object
    ## A GBA hardware color: 5 bits per channel (0..31), 15-bit BGR packed.
    r*, g*, b*: int

  BlockLayerKind* {.pure.} = enum
    bottom = 0, top = 1

  ToolKind* {.pure.} = enum
    pencil = 0, eraser = 1, picker = 2, fill = 3

  TransparentMode* {.pure.} = enum
    checker = 0, magenta = 1

  Block* = object
    ## A 16×16 tile (Porymap "metatile"): two 256-entry index layers.
    id*: int                    ## metatile id (sequential)
    label*: string              ## metatile label
    behavior*: string           ## 'MB_NORMAL' etc, or custom hex like '0x2F'
    layerType*: int             ## 0=Normal 1=Covered 2=Split
    encounter*: bool            ## attribute bit 11
    terrain*: int               ## 0..7, attribute bits 12-14
    priority*: bool             ## studio metadata (sidecar json only)
    background*: bool           ## studio metadata (sidecar json only)
    bottom*: seq[uint8]         ## 256 palette indices, 0 = transparent
    top*: seq[uint8]            ## 256 palette indices
    palette*: int               ## GBA palette slot 0..15 (0 = primary)

  ColorGroup* = object
    ## Blocks that share one optimized 16-color palette (one GBA slot).
    id*: int
    name*: string
    palette*: seq[GbaColor]     ## 16 entries, index 0 transparent
    blockIds*: seq[int]

  Tilesheet* = object
    ## One palette + grid of 16×16 blocks.
    name*: string
    columns*: int               ## blocks per row, standard 8
    rows*: int
    palette*: seq[GbaColor]     ## always 16 entries — the primary (slot 0)
    blocks*: seq[Block]         ## length = columns * rows
    groups*: seq[ColorGroup]    ## empty = single-palette mode

const QuadOffsets* = [[0, 0], [SubtilePx, 0], [0, SubtilePx], [SubtilePx, SubtilePx]]
  ## TL,TR,BL,BR quadrant origins of one 16×16 block, in pixels.

proc ceilDiv*(a, b: int): int {.inline.} =
  ## (a + b - 1) div b for positive b.
  (a + b - 1) div b

proc newBlankBlock*(id: int): Block =
  ## A fresh all-transparent 16×16 block with sequential id.
  result = Block(
    id: id,
    label: "BLOCK_" & $id,
    behavior: "MB_NORMAL",
    layerType: 0,
    encounter: false,
    terrain: 0,
    priority: false,
    background: false,
    palette: 0,
  )
  newSeq(result.bottom, LayerPixels)
  newSeq(result.top, LayerPixels)

proc blankLayer*(): seq[uint8] =
  newSeq(result, LayerPixels)

proc rowsFor*(count, columns: int): int =
  ## Sheet rows for `count` blocks — shared by import/edit so splices agree.
  max(1, ceilDiv(max(count, 1), max(columns, 1)))

proc sanitizeTilesetName*(raw: string): string =
  ## Lowercase [a-z0-9_] identifier, trimmed — used for export folders/labels.
  var s = raw.strip().toLowerAscii()
  var outp = newStringOfCap(s.len)
  for c in s:
    if c in {'a'..'z', '0'..'9', '_'}:
      outp.add(c)
    else:
      outp.add('_')
  s = outp.strip(chars = {'_'})
  if s.len == 0: "custom_tileset" else: s

proc layerOf*(b: var Block, kind: BlockLayerKind): var seq[uint8] =
  ## The named layer of a block, as a mutable reference.
  if kind == bottom:
    return b.bottom
  return b.top
