// Global prefab library — persistent across sessions AND projects.
// Prefabs are reusable metatile structures captured from source tilesheets in
// the import dialog; they are stamped into sheets via studio.stampPrefab and
// documented in Porymap exports as prefabs.json.
'use client';

import { create } from 'zustand';
import { persist } from 'zustand/middleware';
import type { Prefab } from '@/lib/gba/prefabs';
import { prefabFromBlocks } from '@/lib/gba/prefabs';
import type { Block, GbaColor } from '@/lib/gba/types';

export interface PrefabLibrary {
  prefabs: Prefab[];
  add: (prefab: Prefab) => void;
  remove: (id: string) => void;
  rename: (id: string, name: string) => void;
  /** Merge project prefabs; returns how many new ones were added. */
  mergeFromProject: (prefabs: readonly Prefab[]) => number;
}

export const usePrefabs = create<PrefabLibrary>()(
  persist(
    (set, get) => ({
      prefabs: [],

      add: (prefab) => set({ prefabs: [prefab, ...get().prefabs] }),

      remove: (id) => set({ prefabs: get().prefabs.filter((p) => p.id !== id) }),

      rename: (id, name) =>
        set({ prefabs: get().prefabs.map((p) => (p.id === id ? { ...p, name } : p)) }),

      mergeFromProject: (prefabs) => {
        const existing = new Set(get().prefabs.map((p) => p.id));
        const fresh = prefabs.filter((p) => !existing.has(p.id));
        if (fresh.length) set({ prefabs: [...fresh, ...get().prefabs] });
        return fresh.length;
      },
    }),
    {
      name: 'gts-prefab-library',
      version: 1,
      partialize: (s) => ({ prefabs: s.prefabs }),
    },
  ),
);

/**QA hook: window.__prefabs */
if (typeof window !== 'undefined') {
  (window as unknown as Record<string, unknown>).__prefabs = usePrefabs;
}

/** Helper for the import dialog: build + register a prefab in one call. */
export function savePrefab(
  name: string,
  cols: number,
  blocks: readonly Block[],
  palette: readonly GbaColor[],
  source?: string,
): Prefab {
  const prefab = prefabFromBlocks(name, cols, blocks, palette, source);
  usePrefabs.getState().add(prefab);
  return prefab;
}

export type { Prefab };
