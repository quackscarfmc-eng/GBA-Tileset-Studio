// Reference dump of the ORIGINAL TypeScript engine, run under Bun with a
// canvas shim.
import { buildDemoSheet } from '/tmp/ts-ref/src/lib/gba/demo'
import { buildPorymapZip } from '/tmp/ts-ref/src/lib/gba/export'
import { serializeProject } from '/tmp/ts-ref/src/lib/gba/project'
import { quantizeToGba } from '/tmp/ts-ref/src/lib/gba/quantize'
import { writeFileSync } from 'fs'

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
