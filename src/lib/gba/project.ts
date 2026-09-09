// .tilesetproj — GBA Tileset Studio project files.
//
// JSON container with EMBEDDED BINARY tile data: every block layer (256
// palette indices) is packed into a Uint8Array and stored base64-encoded
// (`bottomB64`/`topB64`), which is ~4× smaller than a JSON number array.
// The parser also accepts plain `bottom`/`top` arrays for forward
// compatibility and hand-edited files.
//
// Versioned (`version`), self-describing (`format`), and includes the whole
// editable state: sheet + groups, the prefab library, UI settings and the
// source-file provenance. Auto-save stays in localStorage (store persist);
// this file is the explicit, portable save.
import type { Block, ColorGroup, GbaColor, Tilesheet, Tool, BlockLayer } from './types';
import { BLOCK_PX } from './types';
import { TRANSPARENT_COLOR } from './color';
import { isInt, isRecord, readString } from './guards';
import type { Prefab } from './prefabs';

export const PROJECT_FORMAT = 'gba-tileset-studio/project';
export const PROJECT_VERSION = 3;
export const PROJECT_EXTENSION = '.tilesetproj';

export class ProjectFileError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ProjectFileError';
  }
}

/* ---------------- base64 helpers (binary layer embedding) ---------------- */

export function bytesToBase64(bytes: Uint8Array): string {
  let bin = '';
  const CHUNK = 0x8000;
  for (let i = 0; i < bytes.length; i += CHUNK) {
    bin += String.fromCharCode(...bytes.subarray(i, i + CHUNK));
  }
  return btoa(bin);
}

export function base64ToBytes(b64: string, expected: number): Uint8Array {
  const bin = atob(b64);
  if (bin.length !== expected) {
    throw new ProjectFileError(`Embedded layer data is ${bin.length} bytes, expected ${expected}.`);
  }
  const out = new Uint8Array(expected);
  for (let i = 0; i < expected; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/* ---------------- serialization ---------------- */

export interface SerializedProjectUi {
  zoom: number;
  showGrid: boolean;
  activeColor: number;
  activeLayer: BlockLayer;
  tool: Tool;
}

export interface SerializedProject {
  format: typeof PROJECT_FORMAT;
  version: number;
  name: string;
  savedAt: string;
  generator: string;
  sourceFile: string | null;
  ui: SerializedProjectUi;
  sheet: {
    name: string;
    columns: number;
    rows: number;
    palette: GbaColor[];
    groups?: ColorGroup[];
    blocks: Array<
      Omit<Block, 'bottom' | 'top'> & { bottomB64: string; topB64: string }
    >;
  };
  prefabs: Prefab[];
}

interface SheetInput {
  name: string;
  columns: number;
  rows: number;
  palette: GbaColor[];
  groups?: ColorGroup[];
  blocks: Block[];
}

export function serializeProject(input: {
  name: string;
  sheet: SheetInput;
  prefabs: readonly Prefab[];
  ui: SerializedProjectUi;
  sourceFile: string | null;
}): string {
  const { sheet } = input;
  const blocks = sheet.blocks.map((b) => {
    const { bottom, top, ...rest } = b;
    void bottom;
    void top;
    return {
      ...rest,
      // layer indices are palette indices 0..255 (hi-colour groups can exceed
      // 15) — pack them VERBATIM, the old `& 15` mask corrupted hi-colour data
      bottomB64: bytesToBase64(Uint8Array.from(bottom, (v) => v & 255)),
      topB64: bytesToBase64(Uint8Array.from(top, (v) => v & 255)),
    };
  });
  const file: SerializedProject = {
    format: PROJECT_FORMAT,
    version: PROJECT_VERSION,
    name: input.name,
    savedAt: new Date().toISOString(),
    generator: 'GBA Tileset Studio',
    sourceFile: input.sourceFile,
    ui: input.ui,
    sheet: {
      name: sheet.name,
      columns: sheet.columns,
      rows: sheet.rows,
      palette: sheet.palette.map((c) => ({ ...c })),
      ...(sheet.groups ? { groups: sheet.groups } : {}),
      blocks,
    },
    prefabs: input.prefabs.map((p) => structuredClone(p) as Prefab),
  };
  return JSON.stringify(file);
}

/* ---------------- parsing ---------------- */

function parseGbaColor(raw: unknown, what: string): GbaColor {
  const o = isRecord(raw) ? raw : {};
  const r = o['r'];
  const g = o['g'];
  const b = o['b'];
  if (!isInt(r) || !isInt(g) || !isInt(b) || r < 0 || r > 31 || g < 0 || g > 31 || b < 0 || b > 31) {
    throw new ProjectFileError(`${what} is not a 5-bit GBA color.`);
  }
  return { r, g, b };
}

function parsePalette(raw: unknown, what: string): GbaColor[] {
  if (!Array.isArray(raw) || raw.length !== 16) {
    throw new ProjectFileError(`${what} must have exactly 16 entries.`);
  }
  return raw.map((c, i) => parseGbaColor(c, `${what}[${i}]`));
}

/**
 * Colour-GROUP palettes are EXACT and variable-length: 1..256 entries
 * (hi-colour groups from the lossless indexing engine keep every colour).
 * Legacy 16-entry files parse unchanged.
 */
function parseGroupPalette(raw: unknown, what: string): GbaColor[] {
  if (!Array.isArray(raw) || raw.length < 1 || raw.length > 256) {
    throw new ProjectFileError(`${what} must have 1–256 entries.`);
  }
  const parsed = raw.map((c, i) => parseGbaColor(c, `${what}[${i}]`));
  while (parsed.length < 16) parsed.push({ ...TRANSPARENT_COLOR });
  return parsed;
}

function parseLayer(raw: unknown, what: string): number[] {
  if (Array.isArray(raw)) {
    if (raw.length !== BLOCK_PX * BLOCK_PX) {
      throw new ProjectFileError(`${what} must have ${BLOCK_PX * BLOCK_PX} entries.`);
    }
    // indices may reach 255 (hi-colour group palettes hold up to 256 entries)
    return raw.map((p) => (isInt(p) && p >= 0 && p <= 255 ? p : 0));
  }
  if (typeof raw === 'string') {
    const bytes = base64ToBytes(raw, BLOCK_PX * BLOCK_PX);
    return Array.from(bytes);
  }
  throw new ProjectFileError(`${what} is missing (expected base64 or index array).`);
}

function parseBlock(raw: unknown, index: number): Block {
  const o = isRecord(raw) ? raw : {};
  const layerType = o['layerType'];
  const terrain = o['terrain'];
  const palette = o['palette'];
  return {
    id: isInt(o['id']) && o['id'] >= 0 ? o['id'] : index,
    label: readString(o['label']),
    behavior: readString(o['behavior']) || 'MB_NORMAL',
    layerType: layerType === 1 || layerType === 2 ? layerType : 0,
    encounter: o['encounter'] === true,
    terrain: isInt(terrain) && terrain >= 0 && terrain <= 7 ? terrain : 0,
    priority: o['priority'] === true,
    background: o['background'] === true,
    ...(isInt(palette) && palette >= 0 && palette <= 255 ? { palette } : {}),
    bottom: parseLayer(o['bottomB64'] ?? o['bottom'], `block ${index}.bottom`),
    top: parseLayer(o['topB64'] ?? o['top'], `block ${index}.top`),
  };
}

function parseGroups(raw: unknown): ColorGroup[] | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (!Array.isArray(raw)) throw new ProjectFileError('sheet.groups must be an array.');
  if (raw.length === 0) return undefined;
  return raw.map((g, i) => {
    const o = isRecord(g) ? g : {};
    const id = o['id'];
    const blockIds = o['blockIds'];
    return {
      // group ids are studio-internal (slot mapping happens at export);
      // hi-colour rebasing can push them past 15, so allow 0..255
      id: isInt(id) && id >= 0 && id <= 255 ? id : i,
      name: readString(o['name']) || `Palette ${i + 1}`,
      palette: parseGroupPalette(o['palette'], `groups[${i}].palette`),
      blockIds: Array.isArray(blockIds) ? blockIds.filter((v) => isInt(v) && v >= 0) : [],
    };
  });
}

function parsePrefabs(raw: unknown): Prefab[] {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw new ProjectFileError('prefabs must be an array.');
  return raw.flatMap((p, pi) => {
    const o = isRecord(p) ? p : {};
    const cols = o['cols'];
    const rows = o['rows'];
    const blocksRaw = o['blocks'];
    const palette = o['palette'];
    if (
      !isInt(cols) ||
      !isInt(rows) ||
      cols < 1 ||
      rows < 1 ||
      !Array.isArray(blocksRaw) ||
      blocksRaw.length !== cols * rows ||
      !Array.isArray(palette) ||
      palette.length !== 16
    ) {
      return []; // skip corrupt prefabs rather than fail the whole project
    }
    const blocks = blocksRaw.map((pair) => {
      const b = isRecord(pair) ? pair : {};
      return {
        bottom: Array.isArray(b['bottom']) ? b['bottom'].map((v: unknown) => (isInt(v) ? v & 15 : 0)) : [],
        top: Array.isArray(b['top']) ? b['top'].map((v: unknown) => (isInt(v) ? v & 15 : 0)) : [],
      };
    });
    if (blocks.some((b) => b.bottom.length !== BLOCK_PX * BLOCK_PX || b.top.length !== BLOCK_PX * BLOCK_PX)) {
      return [];
    }
    return [
      {
        id: readString(o['id']) || `p_${pi}`,
        name: readString(o['name']) || 'Prefab',
        cols,
        rows,
        blocks,
        palette: palette.map((c, ci) => parseGbaColor(c, `prefabs[${pi}].palette[${ci}]`)),
        createdAt: isInt(o['createdAt']) ? o['createdAt'] : Date.now(),
        ...(typeof o['source'] === 'string' ? { source: o['source'] } : {}),
      } satisfies Prefab,
    ];
  });
}

export interface ParsedProject {
  name: string;
  sheet: Tilesheet;
  prefabs: Prefab[];
  ui: SerializedProjectUi | null;
  sourceFile: string | null;
  savedAt: string | null;
}

/**
 * Parse a .tilesetproj payload (string or parsed JSON). Throws
 * ProjectFileError with a UI-friendly message on structural problems.
 */
export function parseProject(json: unknown): ParsedProject {
  const root = isRecord(json) ? json : null;
  if (!root) throw new ProjectFileError('Project file is not valid JSON.');
  const format = root['format'];
  const version = root['version'];
  if (format !== PROJECT_FORMAT) {
    throw new ProjectFileError(
      `Not a GBA Tileset Studio project (format: ${readString(format) || 'unknown'}).`,
    );
  }
  if (!isInt(version) || version < 1 || version > PROJECT_VERSION) {
    throw new ProjectFileError(`Unsupported project version: ${readString(String(version))}.`);
  }

  const sheetRaw = isRecord(root['sheet']) ? root['sheet'] : null;
  if (!sheetRaw) throw new ProjectFileError('Project file is missing the sheet.');
  const columns = sheetRaw['columns'];
  const rows = sheetRaw['rows'];
  const blocksRaw = sheetRaw['blocks'];
  if (!isInt(columns) || columns <= 0 || !isInt(rows) || rows <= 0 || !Array.isArray(blocksRaw)) {
    throw new ProjectFileError('Project sheet has invalid geometry.');
  }
  if (blocksRaw.length !== columns * rows) {
    throw new ProjectFileError(
      `Project sheet block count (${blocksRaw.length}) does not match ${columns}×${rows}.`,
    );
  }

  const blocks = blocksRaw.map((b, i) => parseBlock(b, i));
  const groups = parseGroups(sheetRaw['groups']);
  const name = readString(root['name']) || readString(sheetRaw['name']) || 'project';

  const uiRaw = isRecord(root['ui']) ? root['ui'] : null;
  const zoom = uiRaw?.['zoom'];
  const activeColor = uiRaw?.['activeColor'];
  const layer = uiRaw?.['activeLayer'];
  const tool = uiRaw?.['tool'];

  return {
    name,
    sheet: {
      name: readString(sheetRaw['name']) || name,
      columns,
      rows,
      palette: parsePalette(sheetRaw['palette'], 'sheet.palette'),
      ...(groups ? { groups } : {}),
      blocks,
    },
    prefabs: parsePrefabs(root['prefabs']),
    ui:
      uiRaw && isInt(zoom) && isInt(activeColor)
        ? {
            zoom: Math.max(1, Math.min(8, zoom)),
            showGrid: uiRaw['showGrid'] !== false,
            activeColor: Math.max(0, Math.min(15, activeColor)),
            activeLayer: layer === 'top' ? 'top' : 'bottom',
            tool: (tool === 'eraser' || tool === 'picker' || tool === 'fill' ? tool : 'pencil') as Tool,
          }
        : null,
    sourceFile: typeof root['sourceFile'] === 'string' ? root['sourceFile'] : null,
    savedAt: typeof root['savedAt'] === 'string' ? root['savedAt'] : null,
  };
}
