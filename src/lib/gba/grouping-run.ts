// Orchestrators that combine the grouping engine with the compute worker.
// Kept separate from grouping.ts (pure engine) to avoid an import cycle:
// worker-client ↔ worker ↔ grouping.
'use client';

import type { Tilesheet } from './types';
import { MAX_COLOR_GROUPS, OPAQUE_COLORS_PER_PALETTE } from './types';
import { TRANSPARENT_COLOR } from './color';
import { opaqueCount, effectivePalette } from './palette';
import type { GroupingReport, GroupedQuantize } from './grouping';
import {
  blockColorStats,
  buildGroupPalettes,
  colorGroupsFromReport,
  groupBlocks,
  cellColorStats,
  assembleGroupedQuantize,
} from './grouping';
import { groupStatsAsync } from './worker-client';

/**
 * Cluster the CURRENT sheet's blocks into palette-feasible colour groups
 * (pre-indexing preview source). Per-block histograms are computed on the
 * main thread (fast) and shipped to the worker — the clustering runs there
 * when available, else synchronously on the same stats.
 *
 * Slot-0 invariant: a hi-colour group (> 15 opaque colours) is never left on
 * id 0 — that id renders with the sheet's 16-entry PRIMARY palette, which
 * cannot hold hi-colour indices. Exactly like the import path, every group
 * shifts +1 and slot 0 stays an unused transparent filler.
 */
export async function computeSheetGroups(
  sheet: Tilesheet,
  threshold: number,
): Promise<{ report: GroupingReport; groups: ReturnType<typeof colorGroupsFromReport> }> {
  const stats = blockColorStats(sheet.blocks, (b) => effectivePalette(sheet, b));
  const report =
    (await groupStatsAsync({ stats, threshold, maxGroups: MAX_COLOR_GROUPS })) ??
    groupBlocks(stats, threshold, MAX_COLOR_GROUPS);
  const palettes = buildGroupPalettes(report);
  let groups = colorGroupsFromReport(report, palettes);
  if (opaqueCount(groups[0]?.palette ?? []) > OPAQUE_COLORS_PER_PALETTE) {
    groups = [
      {
        id: 0,
        name: 'Primary',
        palette: Array.from({ length: 16 }, () => ({ ...TRANSPARENT_COLOR })),
        blockIds: [],
      },
      ...groups.map((g) => ({ ...g, id: g.id + 1 })),
    ];
  }
  return { report, groups };
}

/**
 * Grouped quantization of a raw image at import time: per-16×16-cell stats →
 * cluster (worker) → per-group palettes → pixel mapping.
 */
export async function quantizeImageGrouped(
  img: ImageData,
  cellPx: number,
  threshold: number,
): Promise<GroupedQuantize> {
  const stats = cellColorStats(img, cellPx);
  const report =
    (await groupStatsAsync({ stats, threshold, maxGroups: MAX_COLOR_GROUPS })) ??
    groupBlocks(stats, threshold, MAX_COLOR_GROUPS);
  return assembleGroupedQuantize(img, cellPx, report);
}
