'use client';

// Prefab library panel — reusable multi-metatile structures (2×2 trees,
// 3×2 houses…) captured in the Import dialog from any tilesheet.
// Rows render the prefab as a cols×rows grid of 16×16 blocks straight from its
// palette snapshot (renderBlockImageData → canvas, no PNG encode). The primary
// action is "Stamp": append the whole structure to the current sheet via
// studio.stampPrefab (source colours are palette-mapped per metatile).
import { memo, useEffect, useRef, useState } from 'react';
import { toast } from 'sonner';
import { Blocks, Check, Pencil, Stamp, Trash2, X } from 'lucide-react';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Input } from '@/components/ui/input';
import { usePrefabs } from '@/store/prefabs';
import { useStudio } from '@/store/studio';
import type { Prefab } from '@/lib/gba/prefabs';
import type { Block } from '@/lib/gba/types';
import { BLOCK_PX } from '@/lib/gba/types';
import { renderBlockImageData } from '@/lib/gba/render';
import { IconBtn, SectionTitle } from '@/components/studio/widgets';
import { cn } from '@/lib/utils';

/* ---------- small building blocks (IconBtn + SectionTitle live in widgets.tsx) ---------- */

/** Whole-prefab preview: cols×rows grid of 16×16 blocks blitted into one canvas. */
const PrefabPreview = memo(function PrefabPreview({
  prefab,
  scale = 1.5,
}: {
  prefab: Prefab;
  scale?: number;
}) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const c = ref.current;
    if (!c) return;
    const ctx = c.getContext('2d');
    if (!ctx) return;
    const w = prefab.cols * BLOCK_PX;
    const h = prefab.rows * BLOCK_PX;
    c.width = w;
    c.height = h;
    ctx.clearRect(0, 0, w, h);
    prefab.blocks.forEach((pair, i) => {
      const block: Block = {
        id: i,
        label: '',
        behavior: '',
        layerType: 0,
        encounter: false,
        terrain: 0,
        priority: false,
        background: false,
        bottom: pair.bottom,
        top: pair.top,
      };
      ctx.putImageData(
        renderBlockImageData(block, prefab.palette, { checker: true }),
        (i % prefab.cols) * BLOCK_PX,
        Math.floor(i / prefab.cols) * BLOCK_PX,
      );
    });
  }, [prefab]);
  return (
    <canvas
      ref={ref}
      role="img"
      aria-label={`Prefab ${prefab.name} preview (${prefab.cols}×${prefab.rows} metatiles)`}
      className="pixelated shrink-0 rounded-sm border bg-neutral-100 dark:bg-neutral-900/60"
      style={{ width: prefab.cols * BLOCK_PX * scale, height: prefab.rows * BLOCK_PX * scale }}
      draggable={false}
    />
  );
});

/* ---------- main panel ---------- */

export const PrefabPanel = memo(function PrefabPanel() {
  const prefabs = usePrefabs((s) => s.prefabs);
  // inline rename state (one row edits at a time)
  const [editingId, setEditingId] = useState<string | null>(null);
  const [draft, setDraft] = useState('');

  const startRename = (p: Prefab) => {
    setEditingId(p.id);
    setDraft(p.name);
  };

  const commitRename = () => {
    if (!editingId) return;
    const name = draft.trim();
    if (name) usePrefabs.getState().rename(editingId, name);
    setEditingId(null);
  };

  const onStamp = (p: Prefab) => {
    const n = useStudio.getState().stampPrefab(p);
    toast.success(`Stamped ${n} metatiles from "${p.name}"`);
  };

  const onDelete = (p: Prefab) => {
    if (!window.confirm(`Delete prefab "${p.name}"? This cannot be undone.`)) return;
    usePrefabs.getState().remove(p.id);
    if (editingId === p.id) setEditingId(null);
    toast.success(`Deleted prefab "${p.name}"`);
  };

  return (
    <Card className="gap-3 rounded-lg p-4 shadow-sm">
      <div className="flex items-center gap-2">
        <Blocks className="size-3.5 shrink-0 text-emerald-600 dark:text-emerald-400" aria-hidden />
        <SectionTitle>Prefab library</SectionTitle>
        <Badge variant="secondary" className="font-mono text-[10px]">
          {prefabs.length}
        </Badge>
      </div>

      {prefabs.length === 0 ? (
        <p className="py-4 text-center text-xs text-muted-foreground">
          No prefabs yet — capture them in the Import dialog from any tilesheet.
        </p>
      ) : (
        <div
          className="nice-scroll flex max-h-96 flex-col gap-1 overflow-y-auto pr-1"
          aria-label="Prefab list"
        >
          {prefabs.map((p) => (
            <div
              key={p.id}
              className={cn(
                'flex items-center gap-2 rounded-md border border-transparent px-2 py-1.5 transition-colors hover:bg-accent/60',
                editingId === p.id && 'border-emerald-500/30 bg-emerald-500/5',
              )}
            >
              <PrefabPreview prefab={p} scale={1.5} />
              <div className="min-w-0 flex-1">
                {editingId === p.id ? (
                  <div className="flex items-center gap-1">
                    <Input
                      value={draft}
                      onChange={(e) => setDraft(e.target.value)}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter') commitRename();
                        if (e.key === 'Escape') setEditingId(null);
                      }}
                      className="h-7 font-mono text-xs"
                      aria-label={`New name for prefab ${p.name}`}
                      autoFocus
                      spellCheck={false}
                    />
                    <IconBtn label="Confirm rename" className="h-7 w-7" onClick={commitRename}>
                      <Check className="size-3.5" />
                    </IconBtn>
                    <IconBtn label="Cancel rename" className="h-7 w-7" onClick={() => setEditingId(null)}>
                      <X className="size-3.5" />
                    </IconBtn>
                  </div>
                ) : (
                  <>
                    <div className="flex items-center gap-1.5">
                      <span className="truncate font-mono text-xs font-medium" title={p.name}>
                        {p.name}
                      </span>
                      <Badge variant="outline" className="shrink-0 font-mono text-[10px]">
                        {p.cols}×{p.rows}
                      </Badge>
                    </div>
                    <span
                      className="mt-0.5 block truncate font-mono text-[10px] text-muted-foreground"
                      title={p.source ? `Source: ${p.source}` : undefined}
                    >
                      {p.source ?? 'unknown source'}
                    </span>
                  </>
                )}
              </div>
              <div className="flex shrink-0 items-center gap-0.5">
                {editingId === p.id ? null : (
                  <>
                    <Button
                      size="sm"
                      onClick={() => onStamp(p)}
                      aria-label={`Stamp prefab ${p.name}`}
                      className="h-7 gap-1 bg-emerald-600 px-2 text-[11px] text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                    >
                      <Stamp className="size-3" aria-hidden />
                      Stamp
                    </Button>
                    <IconBtn label={`Rename prefab ${p.name}`} className="h-7 w-7" onClick={() => startRename(p)}>
                      <Pencil className="size-3.5" />
                    </IconBtn>
                    <IconBtn label={`Delete prefab ${p.name}`} className="h-7 w-7" destructive onClick={() => onDelete(p)}>
                      <Trash2 className="size-3.5" />
                    </IconBtn>
                  </>
                )}
              </div>
            </div>
          ))}
        </div>
      )}

      <p className="text-[11px] leading-relaxed text-muted-foreground">
        Stamp appends the structure to the current sheet (source colours are mapped onto the
        sheet palette). Capture new prefabs in the Import dialog by dragging on the source image.
      </p>
    </Card>
  );
});
