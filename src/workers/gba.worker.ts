// Studio compute worker — multithreading for the two heavy paths:
//   1. `quantize`:     RGBA → indexed GBA palette (large PNG imports)
//   2. `group-stats`:  smart colour-group clustering (CIEDE2000 agglomerative)
// Both run off the main thread so the UI never stalls; worker-client.ts falls
// back to synchronous execution when workers are unavailable.
import { quantizeToGba } from '../lib/gba/quantize';
import { groupBlocks } from '../lib/gba/grouping';
import type { GbaColor } from '../lib/gba/types';

/// <reference lib="webworker" />

export interface WorkerQuantizeRequest {
  id: number;
  type: 'quantize';
  buffer: ArrayBuffer;
  width: number;
  height: number;
  reserveTransparent: boolean;
}

export interface WorkerGroupStatsRequest {
  id: number;
  type: 'group-stats';
  /** Precomputed per-cell colour histograms (grouping.ts BlockColorStats). */
  stats: Array<{ blockId: number; keys: number[]; counts: number[]; totalPixels: number }>;
  threshold: number;
  maxGroups: number;
}

export type WorkerRequest = WorkerQuantizeRequest | WorkerGroupStatsRequest;

export type WorkerGroupResponse = {
  id: number;
  type: 'group';
  result: {
    groups: Array<{ memberIds: number[]; union: Array<[number, number]> }>;
    overflow: boolean;
    mergeLog: string[];
    lastMergeCost: number | null;
  };
};

export type WorkerQuantizeResponse = {
  id: number;
  type: 'quantize';
  result: {
    indexed: ArrayBuffer;
    width: number;
    height: number;
    transparentCount: number;
    palette: GbaColor[];
  };
};

export type WorkerResponse = WorkerQuantizeResponse | WorkerGroupResponse | { id: number; type: 'error'; message: string };

const post = (msg: WorkerResponse, transfer?: Transferable[]): void => {
  (self as unknown as Worker).postMessage(msg, transfer ?? []);
};

function postGroupResult(id: number, report: ReturnType<typeof groupBlocks>): void {
  post({
    id,
    type: 'group',
    result: {
      groups: report.groups.map((g) => ({ memberIds: g.memberIds, union: [...g.union.entries()] })),
      overflow: report.overflow,
      mergeLog: report.mergeLog,
      lastMergeCost: report.lastMergeCost,
    },
  });
}

self.onmessage = (e: MessageEvent<WorkerRequest>) => {
  const req = e.data;
  try {
    if (req.type === 'quantize') {
      const data = new Uint8ClampedArray(req.buffer);
      const img =
        typeof ImageData !== 'undefined'
          ? new ImageData(data, req.width, req.height)
          : ({ width: req.width, height: req.height, data } as ImageData);
      const result = quantizeToGba(img, { reserveTransparent: req.reserveTransparent });
      const indexedCopy = result.indexed.slice(); // fresh buffer, transferable
      const indexedBuf = indexedCopy.buffer as ArrayBuffer;
      post(
        {
          id: req.id,
          type: 'quantize',
          result: {
            indexed: indexedBuf,
            width: result.width,
            height: result.height,
            transparentCount: result.transparentCount,
            palette: result.palette,
          },
        },
        [indexedBuf],
      );
      return;
    }
    if (req.type === 'group-stats') {
      const report = groupBlocks(req.stats, req.threshold, req.maxGroups);
      postGroupResult(req.id, report);
      return;
    }
    post({ id: (req as { id?: number }).id ?? -1, type: 'error', message: 'Unknown worker command.' });
  } catch (err) {
    post({
      id: (req as { id?: number }).id ?? -1,
      type: 'error',
      message: err instanceof Error ? err.message : String(err),
    });
  }
};
