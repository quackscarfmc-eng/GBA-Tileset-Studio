// Reference dump of the ORIGINAL TypeScript engine, run under Bun with a
// canvas shim.
import { buildDemoSheet } from '/tmp/ts-ref/src/lib/gba/demo'
import { buildPorymapZip } from '/tmp/ts-ref/src/lib/gba/export'
import { serializeProject, parseProject } from '/tmp/ts-ref/src/lib/gba/project'
import { quantizeToGba } from '/tmp/ts-ref/src/lib/gba/quantize'
import { prefabFromBlocks, planPrefabStamp } from '/tmp/ts-ref/src/lib/gba/prefabs'
import { parsePorymapZip } from '/tmp/ts-ref/src/lib/gba/import-zip'
import {
  blockColorStats, groupBlocks, buildGroupPalettes, colorGroupsFromReport,
  cellColorStats, assembleGroupedQuantize,
} from '/tmp/ts-ref/src/lib/gba/grouping'
import { writeFileSync } from 'fs'
import JSZip from '/tmp/ts-ref/node_modules/jszip'

/* ---------------- canvas shim (records fillRect pixels) ---------------- */
let recording: Record<string, string> = {}
const ctxStub = {
  fillStyle: '',
  fillRect(x: number, y: number, w: number, h: number) {
    recording[`${x},${y}`] = String(this.fillStyle)
  },
  putImageData() {},
  drawImage() {},
  getImageData(x: number, y: number, w: number, h: number) {
    return { width: w, height: h, data: new Uint8ClampedArray(w * h * 4) }
  },
  set willReadFrequently(v: boolean) {},
}
const canvasStub = {
  width: 0,
  height: 0,
  getContext: () => ctxStub,
  toBlob(cb: (b: Blob | null) => void) {
    cb(new Blob([new Uint8Array([1, 2, 3])]))
  },
}
;(globalThis as any).document = {
  createElement: () => ({ ...canvasStub }),
  body: { appendChild() {} },
}
// jszip's blob path needs FileReader (absent under Bun) — polyfill it so
// `zip.file('tiles.png', blob)` resolves through readAsArrayBuffer.
;(globalThis as any).FileReader = class {
  result: any = null
  onload: any = null
  onerror: any = null
  readAsArrayBuffer(blob: Blob) {
    blob.arrayBuffer().then((ab: ArrayBuffer) => {
      this.result = ab
      if (this.onload) this.onload({ target: this })
    }, (err: any) => {
      if (this.onerror) this.onerror({ target: { error: err } })
    })
  }
}

/* ---------------- 1. quantizer reference ---------------- */
const W = 48, H = 32
const data = new Uint8ClampedArray(W * H * 4)
for (let y = 0; y < H; y++) {
  for (let x = 0; x < W; x++) {
    const i = (y * W + x) * 4
    const mode = (x * 7 + y * 13) % 40
    if (mode === 0) { data[i] = 255; data[i + 1] = 0; data[i + 2] = 255; data[i + 3] = 255 }
    else if (mode === 1) { data[i] = 9; data[i + 1] = 9; data[i + 2] = 9; data[i + 3] = 40 }
    else {
      data[i] = (mode * 29) & 255
      data[i + 1] = (mode * 67 + x * 3) & 255
      data[i + 2] = (mode * 13 + y * 5) & 255
      data[i + 3] = 255
    }
  }
}
const img = { width: W, height: H, data } as ImageData
const q = quantizeToGba(img)
writeFileSync('/home/z/my-project/.ref/ref_quantize.json', JSON.stringify({
  palette: q.palette,
  indexed: Array.from(q.indexed),
  transparentCount: q.transparentCount,
  width: q.width,
  height: q.height,
}))
console.log('quantize ok:', q.transparentCount, 'transparent')

/* ---------------- 2. project serialization reference ---------------- */
const sheet = buildDemoSheet()
const projText = serializeProject({
  name: 'demo project',
  sheet,
  prefabs: [],
  ui: { zoom: 4, showGrid: true, activeColor: 3, activeLayer: 'top', tool: 'picker' },
  sourceFile: 'source.png',
})
writeFileSync('/home/z/my-project/.ref/ref_project.json', JSON.stringify(JSON.parse(projText)))
console.log('project ok:', projText.length, 'bytes')

/* ---------------- 3. ZIP export reference ---------------- */
recording = {}
const res = await buildPorymapZip('Demo Outdoor', sheet)
writeFileSync('/home/z/my-project/.ref/ref_export.zip', new Uint8Array(await res.blob.arrayBuffer()))
writeFileSync('/home/z/my-project/.ref/ref_tiles_pixels.json', JSON.stringify(recording))
console.log('export ok:', res.segments, 'segment(s), lossless =', res.lossless)

/* ---------------- 4. demo block data ---------------- */
writeFileSync('/home/z/my-project/.ref/ref_demo_blocks.json', JSON.stringify(sheet.blocks.map((b: any) => ({
  id: b.id, label: b.label, behavior: b.behavior, layerType: b.layerType,
  encounter: b.encounter, terrain: b.terrain, priority: b.priority,
  bottom: b.bottom, top: b.top,
}))))
console.log('demo blocks ok:', sheet.blocks.length)

/* ---------------- 5. prefab-carrying project ---------------- */
const pf1 = prefabFromBlocks('Big Tree', 2,
  [sheet.blocks[0], sheet.blocks[1], sheet.blocks[8], sheet.blocks[9]],
  sheet.palette, 'demo.png')
pf1.id = 'fixed-prefab-1'
pf1.createdAt = 1700000000000
const pf2 = prefabFromBlocks('House 3x2', 3,
  [sheet.blocks[0], sheet.blocks[1], sheet.blocks[2], sheet.blocks[8], sheet.blocks[9], sheet.blocks[10]],
  sheet.palette)
pf2.id = 'fixed-prefab-2'
pf2.createdAt = 1700000000001
const prefabText = serializeProject({
  name: 'prefab project',
  sheet,
  prefabs: [pf1, pf2],
  ui: { zoom: 2, showGrid: false, activeColor: 5, activeLayer: 'bottom', tool: 'fill' },
  sourceFile: 'src.png',
})
const parsedPf = parseProject(JSON.parse(prefabText))
const stamp = planPrefabStamp(pf1, sheet.palette)
writeFileSync('/home/z/my-project/.ref/ref_prefabs.json', JSON.stringify({
  serialized: JSON.parse(prefabText),
  parsedCount: parsedPf.prefabs.length,
  parsedNames: parsedPf.prefabs.map((p: any) => p.name),
  parsedIds: parsedPf.prefabs.map((p: any) => p.id),
  parsedPixels: parsedPf.prefabs[0].blocks[0].bottom,
  stampLabels: stamp.labels,
  stampPixels: stamp.blocks[0].bottom,
}))
console.log('prefabs ok:', parsedPf.prefabs.length, 'prefabs round-trip')

/* ---------------- 6. ZIP re-import (round-trip) ---------------- */
const rt = await parsePorymapZip('demo_outdoor_porymap.zip', await res.blob.arrayBuffer())
writeFileSync('/home/z/my-project/.ref/ref_zip_reimport.json', JSON.stringify({
  name: rt.name,
  source: rt.source,
  palette: rt.sheet.palette,
  blocks: rt.sheet.blocks.map((b: any) => ({
    id: b.id, label: b.label, behavior: b.behavior, layerType: b.layerType,
    encounter: b.encounter, terrain: b.terrain, priority: b.priority,
    background: b.background, palette: b.palette ?? 0,
    bottom: b.bottom, top: b.top,
  })),
}))
console.log('zip re-import ok:', rt.sheet.blocks.length, 'blocks via', rt.source)

/* ---------------- 8. export options: groupSplit + prefabs.json ---------------- */
const fnv1a = (s: string): string => {
  // hash the UTF-8 BYTES (parity with the Nim side, which iterates bytes)
  const bytes = new TextEncoder().encode(s)
  let h = 0xcbf29ce484222325n
  for (const b of bytes) {
    h ^= BigInt(b)
    h = (h * 0x100000001b3n) & 0xffffffffffffffffn
  }
  return h.toString(16).padStart(16, '0')
}
const waterIds = [16, 17, 18, 19, 20, 21, 22, 23]
const treeIds = [24, 25, 26, 27, 30, 31]
const gsheet = buildDemoSheet()
const paletteOf = (ids: number[]) => {
  const out: any[] = [{ ...gsheet.palette[0] }]
  for (const b of gsheet.blocks) {
    if (!ids.includes(b.id)) continue
    for (const p of [...b.bottom, ...b.top]) {
      if (p === 0) continue
      const c = gsheet.palette[p]
      if (!out.some((o: any) => o.r === c.r && o.g === c.g && o.b === c.b)) out.push({ ...c })
    }
  }
  while (out.length < 16) out.push({ ...gsheet.palette[0] })
  return out
}
gsheet.groups = [
  { id: 1, name: 'water', palette: paletteOf(waterIds), blockIds: waterIds },
  { id: 2, name: 'trees', palette: paletteOf(treeIds), blockIds: treeIds },
]
for (const b of gsheet.blocks) {
  if (waterIds.includes(b.id)) b.palette = 1
  else if (treeIds.includes(b.id)) b.palette = 2
}
const pfX = prefabFromBlocks('Tree Pair', 2,
  [gsheet.blocks[24], gsheet.blocks[25]], gsheet.palette)
pfX.id = 'fixed-export-prefab'
pfX.createdAt = 1700000000002
const optRes = await buildPorymapZip('grouped demo', gsheet, {
  groupSplit: true, prefabs: [pfX],
})
const optZip = await JSZip.loadAsync(await optRes.blob.arrayBuffer())
const optEntries: Record<string, string> = {}
for (const name of Object.keys(optZip.files)) {
  const file = optZip.files[name]
  if (file.dir || name.endsWith('tiles.png')) continue
  optEntries[name] = fnv1a(await file.async('string'))
}
writeFileSync('/home/z/my-project/.ref/ref_opts_readme.md', await optZip.file('README.md')!.async('string'))
writeFileSync('/home/z/my-project/.ref/ref_opts_studio_meta.json', await optZip.file('studio_meta.json')!.async('string'))
writeFileSync('/home/z/my-project/.ref/ref_export_opts.json', JSON.stringify({
  fileName: optRes.fileName,
  groups: optRes.groups,
  segments: optRes.segments,
  lossless: optRes.lossless,
  warnings: optRes.warnings,
  entries: optEntries,
}))
console.log('export opts ok:', optRes.groups, 'groups,', Object.keys(optEntries).length, 'hashed entries')

/* ---------------- 9. grouping engine ---------------- */
// 9a: sheet-level clustering of the demo sheet (single primary palette)
const gstats = blockColorStats(sheet.blocks, (b) => sheet.palette)
const greport = groupBlocks(gstats, 12, 16)
const gpalettes = buildGroupPalettes(greport)
const ggroups = colorGroupsFromReport(greport, gpalettes)
writeFileSync('/home/z/my-project/.ref/ref_grouping.json', JSON.stringify({
  report: {
    groups: greport.groups.map((g) => ({
      memberIds: g.memberIds,
      union: [...g.union.entries()],
    })),
    overflow: greport.overflow,
    mergeLog: greport.mergeLog,
    lastMergeCost: greport.lastMergeCost,
  },
  palettes: gpalettes.map((p) => p.map((c) => [c.r, c.g, c.b])),
  groups: ggroups.map((g) => ({
    id: g.id, name: g.name,
    palette: g.palette.map((c) => [c.r, c.g, c.b]),
    blockIds: g.blockIds,
  })),
}))
console.log('grouping ok:', greport.groups.length, 'groups from', sheet.blocks.length, 'blocks, overflow =', greport.overflow)

// 9b: stress image grouped quantization (6,144 metatiles = 128x48 cells).
// Deterministic integer arithmetic only — the Nim twin generates the exact
// same bytes. Mix: 28 normal colour families (9 shades each -> lossless
// merges down to 16 slots), 63 hi-colour cells in 2 signature classes
// (dedupe path), sparse transparent pixels.
const SW = 2048, SH = 768
const sdata = new Uint8ClampedArray(SW * SH * 4)
for (let y = 0; y < SH; y++) {
  for (let x = 0; x < SW; x++) {
    const i = (y * SW + x) * 4
    if ((x * 31 + y * 17) % 251 === 0) continue // alpha stays 0
    const cell = Math.floor(y / 16) * 128 + Math.floor(x / 16)
    const lx = x % 16, ly = y % 16
    if (cell % 97 === 0) {
      // hi-colour cell: two fixed signature classes
      if (cell % 194 === 0) {
        sdata[i] = (lx * 17) & 255
        sdata[i + 1] = (ly * 13) & 255
        sdata[i + 2] = ((lx + ly) * 7) & 255
      } else {
        sdata[i] = (lx * 5 + 40) & 255
        sdata[i + 1] = (ly * 23 + 60) & 255
        sdata[i + 2] = ((lx * 2 + ly * 3) * 9) & 255
      }
    } else {
      const fam = cell % 28
      const shade = (lx + ly * 3) % 9
      sdata[i] = (fam * 9 + shade * 3) & 255
      sdata[i + 1] = (fam * 5 + shade * 7) & 255
      sdata[i + 2] = (fam * 13 + shade * 11) & 255
    }
    sdata[i + 3] = 255
  }
}
const simg = { width: SW, height: SH, data: sdata } as ImageData
const sstats = cellColorStats(simg, 16)
const sreport = groupBlocks(sstats, 12, 16)
const sq = assembleGroupedQuantize(simg, 16, sreport)
writeFileSync('/home/z/my-project/.ref/ref_grouping_stress.json', JSON.stringify({
  report: {
    groups: sreport.groups.map((g) => ({
      memberIds: g.memberIds,
      union: [...g.union.entries()],
    })),
    overflow: sreport.overflow,
    mergeLog: sreport.mergeLog,
    lastMergeCost: sreport.lastMergeCost,
  },
  groups: sq.groups.map((g) => ({
    id: g.id, name: g.name,
    palette: g.palette.map((c) => [c.r, c.g, c.b]),
    blockIds: g.blockIds,
  })),
  indexedB64: Buffer.from(sq.indexed).toString('base64'),
  transparentCount: sq.transparentCount,
  lossless: sq.lossless,
  lossPixels: sq.lossPixels,
}))
console.log('grouping stress ok:', sreport.groups.length, 'groups,', sq.transparentCount,
  'transparent, lossless =', sq.lossless, '(', sq.lossPixels, 'loss pixels )')
