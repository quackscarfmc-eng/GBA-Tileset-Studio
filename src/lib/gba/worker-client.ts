// Client-side worker access with graceful synchronous fallback.
// Every exported helper resolves to the worker result, or `null` when no
// worker could be spawned (callers then run the same computation inline).
'use client';

import type { GroupingReport } from './grouping';
import type { QuantizeResult } from './quantize';
import type { WorkerRequest, WorkerResponse } from '../../workers/gba.worker';

let shared: Worker | null | undefined;

function getWorker(): Worker | null {
  if (typeof window === 'undefined' || typeof Worker === 'undefined') return null;
  if (shared !== undefined) return shared;
  try {
    shared = new Worker(new URL('../../workers/gba.worker.ts', import.meta.url), {
      type: 'module',
      name: 'gba-studio-worker',
    });
    shared.onerror = () => {
      // poisoned worker → fall back to sync for the rest of the session
      shared = null;
    };
  } catch {
    shared = null;
  }
  return shared;
}

interface Pending {
  resolve: (value: WorkerResponse) => void;
  reject: (reason: Error) => void;
}

let nextId = 1;
const pending = new Map<number, Pending>();

function request(req: WorkerRequest): Promise<WorkerResponse | null> {
  const worker = getWorker();
  if (!worker) return Promise.resolve(null);
  return new Promise<WorkerResponse>((resolve, reject) => {
    const id = req.id;
    pending.set(id, { resolve, reject });
    worker.onmessage = (e: MessageEvent<WorkerResponse>) => {
      const p = pending.get(e.data.id);
      if (!p) return;
      pending.delete(e.data.id);
      if (e.data.type === 'error') p.reject(new Error(e.data.message));
      else p.resolve(e.data);
    };
    try {
      worker.postMessage(req);
    } catch (err) {
      pending.delete(id);
      reject(err instanceof Error ? err : new Error(String(err)));
    }
  }).catch(() => null);
}

/** Quantize RGBA pixels off the main thread. Resolves null → caller runs sync. */
export async function quantizeAsync(
  img: ImageData,
  reserveTransparent: boolean,
): Promise<QuantizeResult | null> {
  const id = nextId++;
  // copy so the caller keeps its buffer even though we don't transfer it
  const buffer = img.data.buffer.slice(0) as ArrayBuffer;
  const res = await request({
    id,
    type: 'quantize',
    buffer,
    width: img.width,
    height: img.height,
    reserveTransparent,
  });
  if (!res || res.type !== 'quantize') return null;
  return {
    palette: res.result.palette,
    indexed: new Uint8Array(res.result.indexed),
    width: res.result.width,
    height: res.result.height,
    transparentCount: res.result.transparentCount,
  };
}

export interface GroupStatsPayload {
  stats: Array<{ blockId: number; keys: number[]; counts: number[]; totalPixels: number }>;
  threshold: number;
  maxGroups: number;
}

/** Cluster colour groups from precomputed stats. Resolves null → caller runs sync. */
export async function groupStatsAsync(payload: GroupStatsPayload): Promise<GroupingReport | null> {
  const id = nextId++;
  const res = await request({ id, type: 'group-stats', ...payload });
  if (!res || res.type !== 'group') return null;
  return {
    groups: res.result.groups.map((g) => ({ memberIds: g.memberIds, union: new Map(g.union) })),
    overflow: res.result.overflow,
    mergeLog: res.result.mergeLog,
    lastMergeCost: res.result.lastMergeCost,
  };
}
