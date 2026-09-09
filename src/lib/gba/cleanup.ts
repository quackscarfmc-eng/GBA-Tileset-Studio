// Automatic empty-metatile cleanup (import post-processing).
// A metatile is "empty" when BOTH 16×16 layers are entirely index 0 — i.e. the
// block is fully transparent. Such blocks carry no visual information; the
// import flow drops them, re-indexes the survivors 0..n-1 and reports exactly
// which ids were removed so the user gets a log.
import type { Block } from './types';

export function isBlockEmpty(block: Block): boolean {
  for (let i = 0; i < block.bottom.length; i++) {
    if ((block.bottom[i] ?? 0) !== 0) return false;
  }
  for (let i = 0; i < block.top.length; i++) {
    if ((block.top[i] ?? 0) !== 0) return false;
  }
  return true;
}

export interface EmptyBlockCleanup {
  /** Surviving blocks, re-indexed 0..n-1 (attributes and pixels preserved). */
  blocks: Block[];
  /** Original ids of the removed empty metatiles, ascending. */
  removedIds: number[];
}

/**
 * Remove all-empty metatiles and re-index survivors. Blocks are processed in
 * order; each survivor gets a fresh sequential id. Labels/behaviors/layer
 * attributes of survivors are kept verbatim.
 */
export function removeEmptyBlocks(blocks: readonly Block[]): EmptyBlockCleanup {
  const removedIds: number[] = [];
  const kept: Block[] = [];
  for (const b of blocks) {
    if (isBlockEmpty(b)) removedIds.push(b.id);
    else kept.push(b);
  }
  const reindexed = kept.map((b, i) => (b.id === i ? b : { ...b, id: i }));
  return { blocks: reindexed, removedIds };
}

/** Human log line for a cleanup result. */
export function describeCleanup(result: EmptyBlockCleanup): string | null {
  if (result.removedIds.length === 0) return null;
  const ids = result.removedIds.map((id) => `#${id}`);
  const shown = ids.length > 12 ? `${ids.slice(0, 12).join(', ')} +${ids.length - 12} more` : ids.join(', ');
  return `Removed ${result.removedIds.length} empty metatile${result.removedIds.length === 1 ? '' : 's'}: ${shown}`;
}
