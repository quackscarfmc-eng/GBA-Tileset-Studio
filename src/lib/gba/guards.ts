// Shared unknown-data guards for the three JSON boundaries (persist migration,
// Porymap ZIP studio_meta.json, .tilesetproj files). One definition — the
// tolerant/strict POLICIES stay with their callers; only the predicates are
// shared, so the v1/v2 readers can never drift apart on shape checks.

export function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v);
}

export function isInt(v: unknown): v is number {
  return typeof v === 'number' && Number.isInteger(v);
}

export function isFiniteInt(v: unknown): v is number {
  return typeof v === 'number' && Number.isFinite(v) && Number.isInteger(v);
}

export function asObject(v: unknown): Record<string, unknown> | null {
  return isRecord(v) ? v : null;
}

export function readBool(v: unknown): boolean {
  return v === true;
}

export function readString(v: unknown, fallback = ''): string {
  return typeof v === 'string' ? v : fallback;
}

export function readIntIn(v: unknown, min: number, max: number, fallback: number): number {
  return isInt(v) && v >= min && v <= max ? v : fallback;
}
