'use client';

// Right pane: block ("metatile") list + attributes editor + live 16×16
// composite preview. Pixel content is edited on the sheet / pixel editor —
// this pane only manages identity, behavior and layer attributes.
//
// Perf: previews render straight into 16×16 canvases via renderBlockImageData
// (no PNG encode), and the list is windowed — only rows near the viewport are
// mounted, so thousand-block sheets stay snappy.
import { memo, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { toast } from 'sonner';
import { Copy, Plus, Trash2 } from 'lucide-react';
import { Badge } from '@/components/ui/badge';
import { Card } from '@/components/ui/card';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group';
import {
  Select,
  SelectContent,
  SelectGroup,
  SelectItem,
  SelectLabel,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select';
import { Separator } from '@/components/ui/separator';
import { Switch } from '@/components/ui/switch';
import { useStudio } from '@/store/studio';
import type { Block, Tilesheet } from '@/lib/gba/types';
import { BLOCK_PX } from '@/lib/gba/types';
import { renderBlockImageData } from '@/lib/gba/render';
import { effectivePalette } from '@/lib/gba/palette';
import { IconBtn, SectionTitle, errorMessage, groupChipColor } from '@/components/studio/widgets';
import {
  COMMON_BEHAVIORS,
  LAYER_TYPE_NAMES,
  METATILE_BEHAVIORS,
  TERRAIN_NAMES,
  resolveBehavior,
} from '@/lib/gba/behaviors';
import { cn } from '@/lib/utils';

const CUSTOM = '__custom__';

const LAYER_HINTS: Record<0 | 1 | 2, string> = {
  0: 'Normal: the block renders normally (bottom layer is the base).',
  1: 'Covered: the top layer covers the block (e.g. signposts).',
  2: 'Split: bottom and top are drawn as separate layers (e.g. tall trees).',
};

/* ---------- previews ---------- */

const BlockPreview = memo(function BlockPreview({
  block,
  palette,
  scale,
  className,
}: {
  block: Block;
  palette: Tilesheet['palette'];
  scale: number;
  className?: string;
}) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const c = ref.current;
    if (!c) return;
    const ctx = c.getContext('2d');
    if (!ctx) return;
    ctx.clearRect(0, 0, BLOCK_PX, BLOCK_PX);
    ctx.putImageData(renderBlockImageData(block, palette, { checker: true }), 0, 0);
  }, [block, palette]);
  return (
    <canvas
      ref={ref}
      width={BLOCK_PX}
      height={BLOCK_PX}
      style={{ width: BLOCK_PX * scale, height: BLOCK_PX * scale }}
      aria-label={`Block ${block.id} preview`}
      role="img"
      className={cn('pixelated shrink-0 rounded-sm', className)}
      draggable={false}
    />
  );
});

/* ---------- small building blocks (IconBtn + SectionTitle live in widgets.tsx) ---------- */

function BehaviorEditor({ block }: { block: Block }) {
  const updateBlock = useStudio((s) => s.updateBlock);
  const isKnown = METATILE_BEHAVIORS.some((b) => b.name === block.behavior);
  const selectValue = isKnown ? block.behavior : CUSTOM;
  const resolved = resolveBehavior(block.behavior);

  return (
    <div className="flex flex-col gap-2">
      <div className="flex items-center justify-between gap-2">
        <Label htmlFor="mt-behavior">Behavior</Label>
        <Badge
          variant="outline"
          className="font-mono text-[10px] text-muted-foreground"
          title="Resolved numeric behavior (9 bits in metatile_attributes.bin)"
        >
          = 0x{resolved.toString(16).toUpperCase().padStart(2, '0')}
        </Badge>
      </div>
      <Select
        value={selectValue}
        onValueChange={(v) => {
          if (v === CUSTOM) {
            updateBlock(block.id, {
              behavior: '0x' + resolved.toString(16).toUpperCase().padStart(2, '0'),
            });
          } else {
            updateBlock(block.id, { behavior: v });
          }
        }}
      >
        <SelectTrigger id="mt-behavior" aria-label="Metatile behavior" className="w-full font-mono text-xs">
          <SelectValue placeholder="Behavior" />
        </SelectTrigger>
        <SelectContent className="nice-scroll max-h-72">
          <SelectGroup>
            <SelectLabel>Common</SelectLabel>
            {COMMON_BEHAVIORS.map((name) => (
              <SelectItem key={name} value={name} className="font-mono text-xs">
                {name}
              </SelectItem>
            ))}
          </SelectGroup>
          <SelectGroup>
            <SelectLabel>All behaviors</SelectLabel>
            {METATILE_BEHAVIORS.filter(
              (b) => !b.unused && !COMMON_BEHAVIORS.includes(b.name),
            ).map((b) => (
              <SelectItem key={b.name} value={b.name} className="font-mono text-xs">
                {b.name}
              </SelectItem>
            ))}
          </SelectGroup>
          <SelectGroup>
            <SelectLabel>Special</SelectLabel>
            <SelectItem value={CUSTOM} className="font-mono text-xs">
              Custom value…
            </SelectItem>
          </SelectGroup>
        </SelectContent>
      </Select>
      {!isKnown && (
        <Input
          value={block.behavior}
          onChange={(e) => updateBlock(block.id, { behavior: e.target.value })}
          placeholder="0x2F"
          aria-label="Raw behavior value"
          className="h-8 font-mono text-xs uppercase"
        />
      )}
    </div>
  );
}

/* ---------- main pane ---------- */

export const MetatilePane = memo(function MetatilePane() {
  const sheet = useStudio((s) => s.sheet);
  const activeBlockId = useStudio((s) => s.activeBlockId);
  const selectedBlock = useStudio((s) => s.selectedBlock);

  const block = useMemo(() => {
    if (!sheet || sheet.blocks.length === 0) return null;
    return (
      sheet.blocks.find((b) => b.id === activeBlockId) ?? sheet.blocks[selectedBlock] ?? null
    );
  }, [sheet, activeBlockId, selectedBlock]);

  const layerCounts = useMemo(() => {
    if (!block) return { bottom: 0, top: 0 };
    const count = (layer: number[]) => layer.reduce((n, p) => (p !== 0 ? n + 1 : n), 0);
    return { bottom: count(block.bottom), top: count(block.top) };
  }, [block]);

  /* ---------- virtualized block list ---------- */
  const ROW_H = 44; // px per row (32px preview + 2×6px padding)
  const OVERSCAN = 8;
  const listRef = useRef<HTMLDivElement>(null);
  const [range, setRange] = useState({ start: 0, end: 24 });

  const recomputeRange = useCallback(() => {
    const el = listRef.current;
    const total = sheet?.blocks.length ?? 0;
    if (!el || total === 0) {
      setRange({ start: 0, end: 0 });
      return;
    }
    const start = Math.max(0, Math.floor(el.scrollTop / ROW_H) - OVERSCAN);
    const end = Math.min(total, start + Math.ceil(el.clientHeight / ROW_H) + OVERSCAN * 2);
    setRange((r) => (r.start === start && r.end === end ? r : { start, end }));
  }, [sheet]);

  // clamp/mount range whenever the list size or scroll container changes
  // (rAF: measure after layout, avoids synchronous setState-in-effect)
  useEffect(() => {
    const id = requestAnimationFrame(recomputeRange);
    return () => cancelAnimationFrame(id);
  }, [recomputeRange, sheet?.blocks.length]);

  if (!sheet) return null;

  const onDeleteSelected = () => {
    const n = useStudio.getState().deleteSelectedBlocks();
    if (n) toast.success(`Removed ${n} metatile${n === 1 ? '' : 's'}`);
  };

  const selectById = (id: number) => {
    const idx = sheet.blocks.findIndex((b) => b.id === id);
    if (idx >= 0) useStudio.getState().selectBlock(idx);
  };

  const visible: Block[] = sheet.blocks.slice(range.start, range.end);

  return (
    <div className="flex h-full min-h-0 flex-col gap-3">
      {/* list card */}
      <Card className="gap-3 rounded-lg p-4 shadow-sm">
        <div className="flex items-center gap-2">
          <SectionTitle>Blocks (metatiles)</SectionTitle>
          <Badge variant="secondary" className="font-mono text-[10px]">
            {sheet.blocks.length}
          </Badge>
          <div className="ml-auto flex items-center gap-0.5">
            <IconBtn
              label="Add blank block"
              className="h-9 w-9 lg:h-10 lg:w-10"
              onClick={() => useStudio.getState().addBlock()}
              disabled={!sheet}
            >
              <Plus className="size-4" />
            </IconBtn>
            <IconBtn
              label="Duplicate active block"
              className="h-9 w-9 lg:h-10 lg:w-10"
              onClick={() => {
                if (block) useStudio.getState().duplicateBlock(block.id);
              }}
              disabled={!block}
            >
              <Copy className="size-4" />
            </IconBtn>
            <IconBtn
              label="Delete selected metatiles (or active block)"
              className="h-9 w-9 lg:h-10 lg:w-10"
              destructive
              onClick={onDeleteSelected}
              disabled={!block}
            >
              <Trash2 className="size-4" />
            </IconBtn>
          </div>
        </div>

        {sheet.blocks.length === 0 ? (
          <p className="py-4 text-center text-xs text-muted-foreground">
            No blocks yet — press <span className="font-medium">+</span> to add one.
          </p>
        ) : (
          <div
            ref={listRef}
            onScroll={recomputeRange}
            className="nice-scroll h-44 overflow-y-auto lg:h-56"
            aria-label="Block list"
          >
            <div className="relative w-full" style={{ height: sheet.blocks.length * ROW_H }}>
              {visible.map((b, vi) => {
                const i = range.start + vi;
                const active = block !== null && b.id === block.id;
                const slot = b.palette ?? 0;
                return (
                  <button
                    key={b.id}
                    type="button"
                    onClick={() => selectById(b.id)}
                    aria-label={`Select block ${b.id}: ${b.label || b.behavior}`}
                    aria-pressed={active}
                    className={cn(
                      'absolute left-0 right-0 flex items-center gap-2 rounded-md border border-transparent px-2 py-1.5 text-left transition-colors',
                      'hover:bg-accent focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-emerald-500',
                      active && 'ring-2 ring-emerald-500 bg-emerald-500/5 border-emerald-500/30',
                    )}
                    style={{ top: i * ROW_H, height: ROW_H }}
                  >
                    <BlockPreview block={b} palette={effectivePalette(sheet, b)} scale={2} />
                    <span className="min-w-0 flex-1">
                      <span className="flex items-center gap-1.5">
                        <Badge variant="outline" className="font-mono text-[10px]">
                          #{b.id}
                        </Badge>
                        {slot > 0 && (
                          <span
                            className="size-1.5 shrink-0 rounded-full"
                            style={{ backgroundColor: groupChipColor(slot) }}
                            title={
                              sheet.groups?.find((g) => g.id === slot)?.name ??
                              `Palette slot ${slot}`
                            }
                            aria-hidden
                          />
                        )}
                        <span className="truncate text-xs font-medium">
                          {b.label || <span className="text-muted-foreground">(unlabeled)</span>}
                        </span>
                      </span>
                      <span className="mt-0.5 block truncate font-mono text-[10px] text-muted-foreground">
                        {b.behavior}
                      </span>
                    </span>
                  </button>
                );
              })}
            </div>
          </div>
        )}
      </Card>

      {/* editor card */}
      <Card className="flex min-h-0 flex-1 flex-col gap-4 overflow-hidden rounded-lg p-4 shadow-sm">
        {!block ? (
          <div className="flex flex-1 items-center justify-center rounded-md border border-dashed p-6 text-center">
            <p className="text-sm text-muted-foreground">
              No block selected. Add or pick one above to edit label, behavior and attributes.
            </p>
          </div>
        ) : (
          <div className="nice-scroll flex min-h-0 flex-1 flex-col gap-4 overflow-y-auto pr-1">
            {/* live composite preview */}
            <section className="flex shrink-0 items-center gap-4">
              <div className="rounded-md border bg-neutral-100 p-1 dark:bg-neutral-900/60">
                <BlockPreview
                  block={block}
                  palette={effectivePalette(sheet, block)}
                  scale={8}
                  className="block"
                />
              </div>
              <div className="flex min-w-0 flex-col gap-1.5">
                <SectionTitle>Live preview · composite</SectionTitle>
                <div className="flex flex-wrap gap-1.5">
                  <Badge variant="outline" className="text-[10px]">
                    {LAYER_TYPE_NAMES[block.layerType]}
                  </Badge>
                  <Badge
                    variant="outline"
                    className={cn(
                      'text-[10px]',
                      layerCounts.bottom > 0 &&
                        'border-emerald-500/40 bg-emerald-500/10 text-emerald-700 dark:text-emerald-400',
                    )}
                    title="Non-transparent pixels on the bottom layer"
                  >
                    bottom {layerCounts.bottom}/256
                  </Badge>
                  <Badge
                    variant="outline"
                    className={cn(
                      'text-[10px]',
                      layerCounts.top > 0 &&
                        'border-amber-500/40 bg-amber-500/15 text-amber-700 dark:text-amber-400',
                    )}
                    title="Non-transparent pixels on the top layer"
                  >
                    top {layerCounts.top}/256
                  </Badge>
                </div>
              </div>
            </section>

            <Separator />

            {/* identity */}
            <section className="flex shrink-0 flex-col gap-3">
              <SectionTitle>Identity</SectionTitle>
              <div className="grid gap-2">
                <Label htmlFor="mt-label">Label</Label>
                <Input
                  id="mt-label"
                  value={block.label}
                  onChange={(e) => useStudio.getState().setBlockLabel(block.id, e.target.value.toUpperCase())}
                  className="h-8 font-mono text-xs uppercase"
                  aria-label="Metatile label"
                  spellCheck={false}
                />
              </div>
              <BehaviorEditor block={block} />
            </section>

            <Separator />

            {/* colour group (only in multi-palette / smart-grouping mode) */}
            {sheet.groups && sheet.groups.length > 0 && (
              <>
                <section className="flex shrink-0 flex-col gap-3">
                  <SectionTitle>Colour group</SectionTitle>
                  <Select
                    value={String(block.palette ?? 0)}
                    onValueChange={(v) => {
                      const slot = Number(v);
                      const target = slot === 0 ? undefined : sheet.groups?.find((g) => g.id === slot);
                      const label =
                        slot === 0
                          ? 'Primary palette (slot 0)'
                          : target
                            ? `${target.name} (slot ${target.id}, ${target.blockIds.length} blocks)`
                            : `palette slot ${slot}`;
                      try {
                        const ok = useStudio.getState().setBlockGroup(block.id, slot);
                        if (ok) toast.success(`Block #${block.id} moved to ${label}`);
                        else toast.error(`Block #${block.id} could not move to ${label}`);
                      } catch (err) {
                        toast.error('Group change failed', {
                          description: errorMessage(err),
                        });
                      }
                    }}
                  >
                    <SelectTrigger
                      aria-label="Colour group palette slot"
                      className="w-full font-mono text-xs"
                    >
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent className="nice-scroll">
                      <SelectItem value="0">Primary palette (slot 0)</SelectItem>
                      {sheet.groups.map((g) => (
                        <SelectItem key={g.id} value={String(g.id)} className="font-mono text-xs">
                          {g.name} (slot {g.id}, {g.blockIds.length} blocks)
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                  <p className="text-xs text-muted-foreground">
                    Manual reassignment remaps this block’s indices into the target palette
                    (nearest colour).
                  </p>
                </section>
                <Separator />
              </>
            )}

            {/* layer type + attributes */}
            <section className="flex shrink-0 flex-col gap-3">
              <SectionTitle>Layer type &amp; attributes</SectionTitle>
              <RadioGroup
                value={String(block.layerType)}
                onValueChange={(v) => useStudio.getState().updateBlock(block.id, { layerType: Number(v) as 0 | 1 | 2 })}
                className="flex flex-wrap gap-4"
                aria-label="Layer type"
              >
                {LAYER_TYPE_NAMES.map((name, i) => (
                  <Label
                    key={name}
                    htmlFor={`lt-${i}`}
                    className="flex cursor-pointer items-center gap-2 font-normal"
                  >
                    <RadioGroupItem id={`lt-${i}`} value={String(i)} />
                    {name}
                  </Label>
                ))}
              </RadioGroup>
              <p className="text-xs text-muted-foreground">{LAYER_HINTS[block.layerType]}</p>
              <div className="flex flex-col gap-2">
                {(
                  [
                    ['Encounter', 'encounter', block.encounter],
                    ['Priority', 'priority', block.priority],
                    ['Background', 'background', block.background],
                  ] as const
                ).map(([label, key, value]) => (
                  <div key={key} className="flex w-full items-center justify-between gap-2">
                    <Label htmlFor={`mt-${key}`} className="text-sm">
                      {label}
                    </Label>
                    <Switch
                      id={`mt-${key}`}
                      checked={value}
                      onCheckedChange={(v) =>
                        useStudio.getState().updateBlock(
                          block.id,
                          key === 'encounter'
                            ? { encounter: v }
                            : key === 'priority'
                              ? { priority: v }
                              : { background: v },
                        )
                      }
                      aria-label={label}
                      className="data-[state=checked]:bg-emerald-600"
                    />
                  </div>
                ))}
                <div className="flex w-full items-center justify-between gap-2">
                  <Label htmlFor="mt-terrain" className="text-sm">
                    Terrain
                  </Label>
                  <Select
                    value={String(block.terrain)}
                    onValueChange={(v) => useStudio.getState().updateBlock(block.id, { terrain: Number(v) })}
                  >
                    <SelectTrigger id="mt-terrain" aria-label="Terrain type" className="h-8 w-40 text-xs">
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {TERRAIN_NAMES.map((name, i) => (
                        <SelectItem key={name} value={String(i)} className="text-xs">
                          {i} · {name}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
              </div>
            </section>

            <Separator />

            <p className="shrink-0 text-[11px] text-muted-foreground">
              Paint this block’s pixels on the sheet or in the pixel editor — edits follow the
              selected block and active layer.
            </p>
          </div>
        )}
      </Card>
    </div>
  );
});
