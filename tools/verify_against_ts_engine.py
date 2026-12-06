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

# ---- 6. prefab project (serialize + parse + stamp plan) ----
tpf = load(REF/'ref_prefabs.json')
npf = load(REF/'nim_prefabs.json')
ts_ser, nm_ser = dict(tpf['serialized']), dict(npf['serialized'])
for skip in ('savedAt',):
    ts_ser.pop(skip, None); nm_ser.pop(skip, None)
cmp(ts_ser, nm_ser, 'prefabProject')
for key in ('parsedCount', 'parsedNames', 'parsedIds', 'parsedPixels', 'stampLabels', 'stampPixels'):
    if tpf[key] != npf[key]:
        fail(f"prefab {key} differs")
print(f"[6] prefab project: serialized+parsed+stamp {'IDENTICAL' if ok else 'DIFFERS'} "
      f"({tpf['parsedCount']} prefabs, {len(tpf['stampPixels'])} stamp pixels)")

# ---- 7. ZIP re-import round-trip ----
trz = load(REF/'ref_zip_reimport.json')
nrz = load(REF/'nim_zip_reimport.json')
if trz['name'] != nrz['name']: fail(f"reimport name {trz['name']} vs {nrz['name']}")
if trz['source'] != nrz['source']: fail(f"reimport source {trz['source']} vs {nrz['source']}")
if trz['palette'] != nrz['palette']: fail("reimport palette differs")
rt_pix = 0
for i, (a, b) in enumerate(zip(trz['blocks'], nrz['blocks'])):
    if a['bottom'] != b['bottom']: rt_pix += 1
    if a['top'] != b['top']: rt_pix += 1
    for k in ('label', 'behavior', 'layerType', 'encounter', 'terrain',
              'priority', 'background', 'palette'):
        if a[k] != b[k]:
            fail(f"reimport block {i} {k}: {a[k]!r} vs {b[k]!r}")
print(f"[7] ZIP re-import: {len(trz['blocks'])} blocks via {trz['source']}, "
      f"{'ALL PIXELS IDENTICAL' if rt_pix == 0 else str(rt_pix)+' pixel diffs'}")

# ---- 8. export options (groupSplit + prefabs.json) ----
topt = load(REF/'ref_export_opts.json')
nopt = load(REF/'nim_export_opts.json')
for key in ('fileName', 'groups', 'segments', 'lossless', 'warnings'):
    if topt[key] != nopt[key]:
        fail(f"export-opts {key}: {topt[key]!r} vs {nopt[key]!r}")
opt_diffs = [k for k in set(topt['entries']) | set(nopt['entries'])
             if topt['entries'].get(k) != nopt['entries'].get(k)]
for k in opt_diffs:
    fail(f"export-opts entry differs: {k}")
print(f"[8] export options: groups={topt['groups']}, "
      f"{len(topt['entries'])} hashed entries "
      f"{'ALL IDENTICAL' if not opt_diffs else 'DIFFER: ' + str(opt_diffs)}")

# ---- 9. grouping engine (demo sheet + 6,144-metatile stress) ----
def cmp_grouping(tag, t, n):
    # report
    if len(t['report']['groups']) != len(n['report']['groups']):
        fail(f"{tag}: group count {len(t['report']['groups'])} vs {len(n['report']['groups'])}")
    for gi, (ga, gb) in enumerate(zip(t['report']['groups'], n['report']['groups'])):
        if ga['memberIds'] != gb['memberIds']:
            bad = [i for i, (x, y) in enumerate(zip(ga['memberIds'], gb['memberIds'])) if x != y][:5]
            fail(f"{tag}: group {gi} memberIds differ (first at {bad}, lens {len(ga['memberIds'])} vs {len(gb['memberIds'])})")
        if ga['union'] != gb['union']:
            fail(f"{tag}: group {gi} union differs "
                 f"({len(ga['union'])} vs {len(gb['union'])} entries)")
    if t['report']['overflow'] != n['report']['overflow']:
        fail(f"{tag}: overflow {t['report']['overflow']} vs {n['report']['overflow']}")
    if t['report']['mergeLog'] != n['report']['mergeLog']:
        fail(f"{tag}: mergeLog differs:\n  TS : {t['report']['mergeLog']}\n  NIM: {n['report']['mergeLog']}")
    tc, nc = t['report']['lastMergeCost'], n['report']['lastMergeCost']
    if (tc is None) != (nc is None) or (tc is not None and tc != nc):
        fail(f"{tag}: lastMergeCost {tc} vs {nc}")
    # groups (ColorGroup assembly)
    if len(t['groups']) != len(n['groups']):
        fail(f"{tag}: colorgroup count differs")
    for gi, (ga, gb) in enumerate(zip(t['groups'], n['groups'])):
        for k in ('id', 'name', 'palette', 'blockIds'):
            if ga[k] != gb[k]:
                fail(f"{tag}: colorgroup {gi} {k} differs")
    return len(t['report']['groups'])

tg = load(REF/'ref_grouping.json')
ng = load(REF/'nim_grouping.json')
if 'palettes' in tg and 'palettes' in ng and tg['palettes'] != ng['palettes']:
    fail("grouping palettes differ")
g9a = cmp_grouping("grouping[9a]", tg, ng)
print(f"[9a] grouping demo: {g9a} groups, members/unions/mergeLog/palettes "
      f"{'IDENTICAL' if ok else 'DIFFER'}")

tgs = load(REF/'ref_grouping_stress.json')
ngs = load(REF/'nim_grouping_stress.json')
g9b = cmp_grouping("grouping[9b]", tgs, ngs)
indexed_same = tgs['indexedB64'] == ngs['indexedB64']
if not indexed_same:
    import base64
    ta = base64.b64decode(tgs['indexedB64']); na = base64.b64decode(ngs['indexedB64'])
    bad = sum(1 for x, y in zip(ta, na) if x != y)
    fail(f"grouping[9b]: indexed pixels differ at {bad} positions")
for k in ('transparentCount', 'lossless', 'lossPixels'):
    if tgs[k] != ngs[k]:
        fail(f"grouping[9b]: {k} {tgs[k]!r} vs {ngs[k]!r}")
print(f"[9b] grouping stress: {g9b} groups, {len(tgs['groups'])} colorgroups, "
      f"{tgs['transparentCount']} transparent, lossless={tgs['lossless']} "
      f"({tgs['lossPixels']} loss px), indexed "
      f"{'BIT-EXACT' if indexed_same else 'DIFFERS'}")


print()
perfect = (ok and mismatch == 0 and pix_diffs == 0 and rt_pix == 0
           and not opt_diffs and g9a >= 0 and indexed_same)
print("CROSS-ENGINE VERDICT:", "PERFECT — port is bit-exact with the TS engine" if perfect else "DIFFERENCES FOUND")
sys.exit(0 if perfect else 1)
