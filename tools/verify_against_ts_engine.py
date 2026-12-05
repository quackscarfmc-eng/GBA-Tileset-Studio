"""Cross-engine verification: run the ORIGINAL TypeScript engine (under Bun)
and the Nim port on identical inputs, then diff every output.

Usage:
  1. copy the original repo's src/ + package.json to a directory, `bun install`
  2. bun run tools/ts_engine_reference_dump.ts   (writes .ref/*)
  3. nim c -r --path:src --path:third_party/zippy/src \
       --path:third_party/nimpng tests/nim_ref_dump.nim   (REF_DIR=.ref)
  4. python3 tools/verify_against_ts_engine.py

Expects the reference files in /home/z/my-project/.ref by default — adjust REF
below (or copy the files next to this script) for your machine.
"""
import json, zipfile, struct, sys
from pathlib import Path

REF = Path('/home/z/my-project/.ref')
ok = True

def fail(msg):
    global ok
    ok = False
    print("DIFF:", msg)

def load(p):
    return json.loads(Path(p).read_text())

# ---- 1. quantizer ----
tq = load(REF/'ref_quantize.json')
nq = load(REF/'nim_quantize.json')
if tq['transparentCount'] != nq['transparentCount']:
    fail(f"transparentCount {tq['transparentCount']} vs {nq['transparentCount']}")
if tq['indexed'] != nq['indexed']:
    bad = [i for i,(a,b) in enumerate(zip(tq['indexed'], nq['indexed'])) if a != b]
    fail(f"indexed pixels differ at {len(bad)} positions (first: {bad[:5]})")
if tq['palette'] != nq['palette']:
    fail(f"palette differs:\n  TS : {tq['palette']}\n  NIM: {nq['palette']}")
print(f"[1] quantizer: {len(tq['indexed'])} pixels, palette {'IDENTICAL' if tq['palette']==nq['palette'] else 'DIFFERS'}")

# ---- 2. project serialization (semantic JSON compare) ----
tp = load(REF/'ref_project.json')
np_ = load(REF/'nim_project.json')
def cmp(a, b, path=""):
    if type(a) != type(b):
        fail(f"{path}: type {type(a)} vs {type(b)}"); return
    if isinstance(a, dict):
        for k in set(a) | set(b):
            if k not in a: fail(f"{path}.{k}: missing in TS ref"); continue
            if k not in b: fail(f"{path}.{k}: missing in Nim"); continue
            cmp(a[k], b[k], f"{path}.{k}")
    elif isinstance(a, list):
        if len(a) != len(b):
            fail(f"{path}: len {len(a)} vs {len(b)}"); return
        for i, (x, y) in enumerate(zip(a, b)):
            cmp(x, y, f"{path}[{i}]")
    else:
        if a != b:
            fail(f"{path}: {a!r} vs {b!r}")
for skip in ('savedAt',):
    tp.pop(skip, None); np_.pop(skip, None)
cmp(tp, np_)
print(f"[2] project serialization: {'SEMANTICALLY IDENTICAL' if ok else 'DIFFERS'}")

# ---- 3. demo blocks (RNG + motifs + flips, pixel-exact) ----
tb = load(REF/'ref_demo_blocks.json')
nb = load(REF/'nim_demo_blocks.json')
pix_diffs = 0
for i, (a, b) in enumerate(zip(tb, nb)):
    if a['bottom'] != b['bottom']: pix_diffs += 1
    if a['top'] != b['top']: pix_diffs += 1
    if a['label'] != b['label'] or a['behavior'] != b['behavior'] or a['layerType'] != b['layerType']:
        fail(f"block {i} meta differs")
print(f"[3] demo blocks: {len(tb)} blocks, pixel diffs in {pix_diffs} layers {'— ALL PIXELS IDENTICAL' if pix_diffs == 0 else ''}")

# ---- 4. ZIP export ----
tz = zipfile.ZipFile(REF/'ref_export.zip')
nz = zipfile.ZipFile(REF/'nim_export.zip')
tn = sorted(tz.namelist())
nn = sorted(nz.namelist())
if tn != nn:
    fail(f"zip file lists differ: only-TS={set(tn)-set(nn)} only-Nim={set(nn)-set(tn)}")
else:
    diffs = []
    for name in tn:
        if name == 'tiles.png':
            continue  # fake bytes in the TS reference; compared below
        a, b = tz.read(name), nz.read(name)
        if a != b:
            diffs.append((name, len(a), len(b)))
    if diffs:
        for d in diffs: fail(f"zip entry differs: {d}")
    else:
        print(f"[4] ZIP export: {len(tn)} files, {len(tn)-1} byte-identical (tiles.png checked below)")

# ---- 5. tiles.png content vs the TS fillRect recording ----
from PIL import Image
import io
recording = load(REF/'ref_tiles_pixels.json')
img = Image.open(io.BytesIO(nz.read('tiles.png'))).convert('RGBA')
width, height = img.size
pixels = img.load()
mismatch = 0
for key, rgb in recording.items():
    xs, ys = key.split(',')
    x, y = int(xs), int(ys)
    r, g, b, a = pixels[x, y]
    got = f"rgb({r},{g},{b})"
    if got != rgb:
        if mismatch < 5:
            print("   pixel", x, y, "expected", rgb, "got", got, "alpha", a)
        mismatch += 1
print(f"[5] tiles.png: {width}x{height}, {len(recording)} recorded pixels, {mismatch} mismatches")

print()
print("CROSS-ENGINE VERDICT:", "PERFECT — port is bit-exact with the TS engine" if ok and mismatch == 0 and pix_diffs == 0 else "DIFFERENCES FOUND")
sys.exit(0 if ok and mismatch == 0 and pix_diffs == 0 else 1)
