#!/usr/bin/env python3
"""Regenerate src/gts/behaviors.nim from a pokeemerald(-expansion)
include/constants/metatile_behaviors.h header.

The behavior table is GENERATED data: updating it must never be a hand edit.
This tool parses the upstream header (local file or URL) and emits the Nim
module in the exact committed format.

Usage:
  tools/gen_behaviors.py <metatile_behaviors.h>            write src/gts/behaviors.nim
  tools/gen_behaviors.py <header> -o <file>                write elsewhere
  tools/gen_behaviors.py <header> --check                  diff only, exit 1 on drift
  tools/gen_behaviors.py --selftest                        regenerate from the
                                                            committed fixture and
                                                            verify byte-identity
                                                            (no network needed)

Header formats understood (both used by pret / rh-hideout forks):
  #define MB_NORMAL 0x00
  MB_NORMAL = 0x00,            (enum members; implicit +1 continuation)

`unused: true` is set for names starting with MB_UNUSED — the studio greys
those out in its behavior picker.
"""
import re
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUT = ROOT / "src" / "gts" / "behaviors.nim"
FIXTURE = ROOT / "tools" / "fixtures" / "metatile_behaviors.h"

HEADER_COMMENT = """\
# AUTO-GENERATED from pokeemerald-expansion include/constants/metatile_behaviors.h
# (rh-hideout/pokeemerald-expansion) via the original GBA-Tileset-Studio
# behaviors.ts. Do not edit values by hand.

import std/[strutils]

type
  BehaviorDef* = object
    name*: string
    value*: int
    unused*: bool

const METATILE_BEHAVIORS*: seq[BehaviorDef] = @[
"""

FOOTER = """
const COMMON_BEHAVIORS*: seq[string] = @[
  "MB_NORMAL",
  "MB_TALL_GRASS",
  "MB_LONG_GRASS",
  "MB_SHORT_GRASS",
  "MB_POND_WATER",
  "MB_DEEP_WATER",
  "MB_OCEAN_WATER",
  "MB_SHALLOW_WATER",
  "MB_PUDDLE",
  "MB_SAND",
  "MB_DEEP_SAND",
  "MB_CAVE",
  "MB_SIGNPOST",
  "MB_COUNTER",
  "MB_PC",
  "MB_LADDER",
  "MB_ICE",
  "MB_SEAWEED",
  "MB_IMPASSABLE_NORTH",
  "MB_IMPASSABLE_SOUTH",
  "MB_IMPASSABLE_WEST",
  "MB_IMPASSABLE_EAST",
]

const TERRAIN_NAMES*: seq[string] = @[
  "Normal", "Grass", "Long Grass", "Puddle", "Sand", "Deep Sand", "Mud", "Ice",
]

const LAYER_TYPE_NAMES*: seq[string] = @[
  "Normal", "Covered", "Split",
]

proc resolveBehavior*(raw: string): int =
  ## Resolve a behavior label ('MB_NORMAL'), a hex string ('0x2F') or a
  ## decimal string to its 9-bit value. Unknown labels resolve to 0 (Normal).
  for entry in METATILE_BEHAVIORS:
    if entry.name == raw:
      return entry.value
  let s = raw.strip()
  if s.len > 2 and s[0..1].toLowerAscii == "0x" and s[2..^1].toLowerAscii.allCharsInSet(HexDigits):
    try: return parseHexInt(s)
    except ValueError: discard
  if s.len > 0 and s.allCharsInSet(Digits):
    try: return parseInt(s)
    except ValueError: discard
  result = 0

proc behaviorByValue*(value: int): string =
  ## Label for a 9-bit behavior value (used by the metatile property editor).
  for entry in METATILE_BEHAVIORS:
    if entry.value == value and not entry.unused:
      return entry.name
  for entry in METATILE_BEHAVIORS:
    if entry.value == value:
      return entry.name
  "0x" & value.toHex(2)
"""

DEFINE_RE = re.compile(r"^\s*#define\s+(MB_[A-Z0-9_]+)\s+(0x[0-9A-Fa-f]+|\d+)\s*$")
ENUM_RE = re.compile(r"^\s*(MB_[A-Z0-9_]+)\s*(?:=\s*(0x[0-9A-Fa-f]+|\d+))?\s*,?\s*$")


def parse_header(text: str):
    """-> [(name, value, unused)] in header order (values resolved)."""
    entries = []
    next_value = 0
    seen = set()
    for line in text.splitlines():
        m = DEFINE_RE.match(line)
        if m:
            name, val = m.group(1), m.group(2)
            value = int(val, 0)
        else:
            m = ENUM_RE.match(line)
            if not m or (line.strip().startswith("#")):
                continue
            name, val = m.group(1), m.group(2)
            value = int(val, 0) if val else next_value
        if value > 0x1FF:
            continue  # attribute word has 9 behavior bits
        if name in seen:
            continue  # #ifndef guard redefinitions etc.
        seen.add(name)
        entries.append((name, value, name.startswith("MB_UNUSED")))
        next_value = value + 1
    return entries


def render(entries) -> str:
    out = [HEADER_COMMENT]
    for name, value, unused in entries:
        out.append('  BehaviorDef(name: "%s", value: %d, unused: %s),\n'
                   % (name, value, "true" if unused else "false"))
    out.append("]\n")
    out.append(FOOTER)
    return "".join(out)


def load_header_source(path_or_url: str) -> str:
    if path_or_url.startswith(("http://", "https://")):
        with urllib.request.urlopen(path_or_url, timeout=30) as r:
            return r.read().decode("utf-8", "replace")
    return Path(path_or_url).read_text(encoding="utf-8")


def main(argv):
    args = list(argv[1:])
    if not args:
        print(__doc__)
        return 2
    if args[0] == "--selftest":
        generated = render(parse_header(FIXTURE.read_text(encoding="utf-8")))
        committed = DEFAULT_OUT.read_text(encoding="utf-8")
        if generated == committed:
            print("gen_behaviors selftest OK: fixture regenerates "
                  "src/gts/behaviors.nim byte-identically "
                  "(%d entries)" % committed.count("BehaviorDef(name:"))
            return 0
        print("gen_behaviors selftest FAILED: output differs from the "
              "committed src/gts/behaviors.nim")
        return 1

    src = args[0]
    out_path = DEFAULT_OUT
    check = False
    i = 1
    while i < len(args):
        if args[i] == "-o" and i + 1 < len(args):
            out_path = Path(args[i + 1])
            i += 2
        elif args[i] == "--check":
            check = True
            i += 1
        else:
            print("unknown argument:", args[i], file=sys.stderr)
            return 2

    entries = parse_header(load_header_source(src))
    if not entries:
        print("no MB_* behaviors found in", src, file=sys.stderr)
        return 1
    generated = render(entries)

    if check:
        current = out_path.read_text(encoding="utf-8")
        if generated == current:
            print("behaviors.nim up to date (%d entries)" % len(entries))
            return 0
        print("behaviors.nim is OUT OF DATE for this header "
              "(%d entries now, %d committed)" %
              (len(entries), current.count("BehaviorDef(name:")))
        return 1

    out_path.write_text(generated, encoding="utf-8")
    print("wrote %s (%d behaviors)" % (out_path, len(entries)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
