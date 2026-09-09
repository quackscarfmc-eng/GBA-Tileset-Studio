'use client';

// "Smart colour grouping" dialog: clusters the sheet's blocks into
// palette-feasible colour groups (CIEDE2000 merge threshold), previews every
// block with its group chip colour, and applies the plan via
// store.applyGroups (indices are remapped into each group's palette).
// Manual reassignment lives in the Blocks pane (metatile-pane) — not here.
import { memo, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { motion } from 'framer-motion';
import {
  ChevronDown,
  Layers,
  Loader2,
  Palette,
  RefreshCw,
  ScrollText,
  Trash2,
  TriangleAlert,
} from 'lucide-react';
import { toast } from 'sonner';
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from '@/components/ui/collapsible';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Slider } from '@/components/ui/slider';
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip';
import { useStudio } from '@/store/studio';
import type { Block, ColorGroup, Tilesheet } from '@/lib/gba/types';
import { BLOCK_PX } from '@/lib/gba/types';
import { DEFAULT_GROUPING_THRESHOLD } from '@/lib/gba/grouping';
import { computeSheetGroups } from '@/lib/gba/grouping-run';
import { cssOf } from '@/lib/gba/color';
import { renderBlockImageData } from '@/lib/gba/render';
import { effectivePalette } from '@/lib/gba/palette';
import { FADE_IN, GROUP_CHIP_COLORS, errorMessage, groupChipColor } from '@/components/studio/widgets';
import { cn } from '@/lib/utils';

type Analysis = Awaited<ReturnType<typeof computeSheetGroups>>;

/* ---------- preview cell (block raster + group chip colour) ---------- */

const GroupCell = memo(function GroupCell({
  block,
  palette,
  chip,
}: {
  block: Block;
  palette: Tilesheet['palette'];
  chip: string;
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
    <div
      className="overflow-hidden rounded border"
      style={{ borderColor: chip }}
      title={`Block #${block.id}`}
    >
      <div className="h-[3px] w-full" style={{ background: chip }} aria-hidden />
      <canvas
        ref={ref}
        width={BLOCK_PX}
        height={BLOCK_PX}
        className="pixelated block h-8 w-8"
        aria-label={`Block ${block.id} preview`}
        role="img"
        draggable={false}
      />
    </div>
  );
});

/* ---------- main dialog ---------- */

export function GroupingDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const sheet = useStudio((s) => s.sheet);
  const [threshold, setThreshold] = useState(DEFAULT_GROUPING_THRESHOLD);
  const [computing, setComputing] = useState(false);
  const [result, setResult] = useState<Analysis | null>(null);
  const [names, setNames] = useState<Record<number, string>>({});
  const [logOpen, setLogOpen] = useState(false);

  const thresholdRef = useRef(DEFAULT_GROUPING_THRESHOLD);
  const runTokenRef = useRef(0); // stale-run cancellation
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  const clearTimer = useCallback(() => {
    if (timerRef.current) {
      clearTimeout(timerRef.current);
      timerRef.current = null;
    }
  }, []);

  const run = useCallback(async (thr: number) => {
    const s = useStudio.getState().sheet;
    if (!s || s.blocks.length === 0) return;
    const token = ++runTokenRef.current;
    setComputing(true);
    try {
      const res = await computeSheetGroups(s, thr);
      if (token !== runTokenRef.current) return; // stale run — drop it
      setResult(res);
      setNames({}); // fresh clustering → reset local name edits
      setLogOpen(false);
    } catch (err) {
      if (token !== runTokenRef.current) return;
      toast.error('Grouping analysis failed', {
        description: errorMessage(err),
      });
    } finally {
      if (token === runTokenRef.current) setComputing(false);
    }
  }, []);

  // analyse on open; cancel pending debounce + stale runs on close
  useEffect(() => {
    if (!open) return;
    void run(thresholdRef.current);
    return () => {
      clearTimer();
      runTokenRef.current++; // invalidate any in-flight result
    };
  }, [open, run, clearTimer]);

  // slider released → debounced re-analysis (stale runs cancelled via token)
  const commitThreshold = (v: number | number[]) => {
    const thr = Array.isArray(v) ? (v[0] ?? DEFAULT_GROUPING_THRESHOLD) : v;
    thresholdRef.current = thr;
    clearTimer();
    timerRef.current = setTimeout(() => {
      timerRef.current = null;
      void run(thr);
    }, 400);
  };

  const analyseNow = () => {
    clearTimer();
    void run(thresholdRef.current);
  };

  // block id → group index (for the preview grid chips)
  const assignment = useMemo(() => {
    const m = new Map<number, number>();
    result?.report.groups.forEach((g, gi) => g.memberIds.forEach((id) => m.set(id, gi)));
    return m;
  }, [result]);

  const onApply = () => {
    if (!result) return;
    const finalGroups: ColorGroup[] = result.groups.map((g) => ({
      ...g,
      name: (names[g.id] ?? g.name).trim() || g.name,
    }));
    const n = useStudio.getState().applyGroups(finalGroups);
    // applyGroups persists the passed groups INCLUDING their (edited) names —
    // no follow-up renameGroup write is needed (it would be a no-op second
    // write with identical names).
    toast.success(
      finalGroups.length > 1
        ? `${n} blocks assigned to ${finalGroups.length} exact palettes — zero pixels changed`
        : 'Tileset stays on a single exact palette',
      {
        description:
          'Every colour is the original 15-bit value. Undo (Ctrl+Z) restores the previous sheet.',
      },
    );
    onOpenChange(false);
  };

  const onClear = () => {
    useStudio.getState().clearGroups();
    toast.success('Colour groups cleared', {
      description: 'All blocks were remapped back to the primary palette.',
    });
    onOpenChange(false);
  };

  const groups = result?.groups ?? [];
  const hasOverflow = result?.report.overflow ?? false;

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="rounded-lg sm:max-w-2xl">
        <motion.div {...FADE_IN} className="flex flex-col gap-4">
          <DialogHeader>
            <DialogTitle className="flex items-center gap-2">
              <Palette className="size-4 text-emerald-600 dark:text-emerald-400" aria-hidden />
              Smart colour grouping
            </DialogTitle>
            <DialogDescription>
              Clusters blocks that share colour sets and gives each group its own EXACT palette —
              pixels are never rewritten. Metatiles needing more than 15 colours get verbatim
              "hi-colour" palettes instead of being averaged away.
            </DialogDescription>
          </DialogHeader>

          {!sheet ? (
            <p className="rounded-md border border-dashed p-4 text-center text-sm text-muted-foreground">
              Load or import a tileset first — there is nothing to group yet.
            </p>
          ) : (
            <div className="nice-scroll flex max-h-[62vh] flex-col gap-4 overflow-y-auto pr-1">
              {/* threshold control */}
              <div className="flex flex-col gap-2">
                <div className="flex items-center justify-between gap-2">
                  <Label htmlFor="group-threshold">Merge threshold (ΔE00)</Label>
                  <div className="flex items-center gap-2">
                    <Badge variant="outline" className="font-mono text-[10px]">
                      ΔE00 ≤ {threshold}
                    </Badge>
                    <Tooltip>
                      <TooltipTrigger asChild>
                        <Button
                          variant="outline"
                          size="sm"
                          className="h-11 gap-1.5 px-3 text-xs"
                          onClick={analyseNow}
                          aria-label="Re-run colour grouping analysis"
                        >
                          <RefreshCw className={cn('size-3.5', computing && 'animate-spin')} aria-hidden />
                          Analyse
                        </Button>
                      </TooltipTrigger>
                      <TooltipContent side="bottom">Re-run the clustering now</TooltipContent>
                    </Tooltip>
                  </div>
                </div>
                <Slider
                  id="group-threshold"
                  value={[threshold]}
                  min={2}
                  max={40}
                  step={1}
                  onValueChange={(v) => setThreshold(v[0] ?? DEFAULT_GROUPING_THRESHOLD)}
                  onValueCommit={commitThreshold}
                  aria-label="Colour grouping ΔE00 threshold"
                />
                <p className="text-[11px] text-muted-foreground">
                  Ranks which groups merge first. Merging only ever happens when the combined
                  colours still fit one palette — every setting is lossless.
                </p>
              </div>

              {/* spinner while the worker crunches */}
              {computing && (
                <div
                  className="flex items-center justify-center gap-2 rounded-md border border-dashed p-4 text-xs text-muted-foreground"
                  role="status"
                >
                  <Loader2 className="size-4 animate-spin" aria-hidden />
                  Analysing block colours…
                </div>
              )}

              {result && (
                <>
                  {/* summary + preview grid */}
                  <div className="flex flex-col gap-2">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
                        Preview
                      </span>
                      <Badge
                        className="border-emerald-500/40 bg-emerald-500/10 text-emerald-700 dark:text-emerald-400"
                        aria-label={`${groups.length} colour groups found`}
                      >
                        {groups.length} {groups.length === 1 ? 'group' : 'groups'}
                      </Badge>
                      <Badge variant="secondary" className="font-mono text-[10px]">
                        {sheet.blocks.length} blocks
                      </Badge>
                      <Badge
                        variant="outline"
                        className="border-emerald-500/40 bg-emerald-500/10 font-mono text-[10px] text-emerald-700 dark:text-emerald-400"
                        title="The exact engine never rewrites pixels — group palettes are the blocks' true colour sets."
                      >
                        ✓ lossless
                      </Badge>
                    </div>
                    <div className="grid grid-cols-8 gap-1.5 rounded-md border bg-neutral-100 p-2 dark:bg-neutral-900/60 sm:grid-cols-12">
                      {sheet.blocks.map((b) => (
                        <GroupCell
                          key={b.id}
                          block={b}
                          palette={effectivePalette(sheet, b)}
                          chip={groupChipColor(assignment.get(b.id) ?? 0)}
                        />
                      ))}
                    </div>
                  </div>

                  {/* per-group rows (scrollable — the exact engine may produce many groups) */}
                  <div className="nice-scroll flex max-h-64 flex-col gap-1.5 overflow-y-auto pr-1">
                    {groups.map((g, i) => {
                      const chip = groupChipColor(i);
                      const colors = g.palette.length - 1;
                      return (
                        <div key={g.id} className="flex items-center gap-2 rounded-md border p-2">
                          <span
                            className="size-4 shrink-0 rounded-full ring-1 ring-inset ring-black/20"
                            style={{ backgroundColor: chip }}
                            title={`Group ${g.id} chip colour`}
                            aria-hidden
                          />
                          <Input
                            value={names[g.id] ?? g.name}
                            onChange={(e) =>
                              setNames((prev) => ({ ...prev, [g.id]: e.target.value }))
                            }
                            aria-label={`Group ${g.id} name`}
                            className="h-11 min-w-0 flex-1 text-xs"
                            spellCheck={false}
                          />
                          <Badge variant="secondary" className="shrink-0 font-mono text-[10px]">
                            {g.blockIds.length} {g.blockIds.length === 1 ? 'block' : 'blocks'}
                          </Badge>
                          <Badge
                            variant={colors > 15 ? 'outline' : 'secondary'}
                            className={cn(
                              'shrink-0 font-mono text-[10px]',
                              colors > 15 && 'border-amber-500/50 text-amber-700 dark:text-amber-400',
                            )}
                            title={colors > 15 ? 'Hi-colour group — kept verbatim; no GBA palette can hold it.' : 'Fits one GBA palette slot.'}
                          >
                            {colors}c{colors > 15 ? ' ⚠' : ''}
                          </Badge>
                          <div
                            className="flex shrink-0 overflow-hidden rounded border border-border/60"
                            title={`Group palette (${colors} colours)`}
                            aria-hidden
                          >
                            {g.palette.slice(0, 16).map((c, ci) => (
                              <span key={ci} className="size-2.5" style={{ background: cssOf(c) }} />
                            ))}
                          </div>
                        </div>
                      );
                    })}
                  </div>

                  {/* overflow warning (honest — never silently resolved) */}
                  {hasOverflow && (
                    <div
                      className="rounded-md border border-amber-500/40 bg-amber-500/10 p-3 text-amber-800 dark:text-amber-300"
                      role="alert"
                    >
                      <div className="flex items-start gap-2 text-xs">
                        <TriangleAlert className="mt-0.5 size-4 shrink-0" aria-hidden />
                        <div className="flex min-w-0 flex-col gap-2">
                          <p className="font-medium">
                            {groups.length} exact groups — GBA has 16 palette slots per tileset. The
                            studio keeps ALL of them losslessly; export will map slots explicitly.
                          </p>
                          <div className="flex flex-wrap items-center gap-2">
                            <Button
                              variant="outline"
                              size="sm"
                              className="h-11 gap-1.5 border-amber-500/50 px-3 text-xs text-amber-700 hover:bg-amber-500/10 dark:text-amber-400"
                              onClick={analyseNow}
                              aria-label="Re-run colour grouping analysis"
                            >
                              <RefreshCw className="size-3.5" aria-hidden />
                              Re-analyse
                            </Button>
                            <span className="text-muted-foreground">
                              …or use Export → “Export colour groups as separate tilesets”.
                              Manual reassignment is available after applying, from the Blocks
                              pane.
                            </span>
                          </div>
                        </div>
                      </div>
                    </div>
                  )}

                  {/* merge log (collapsed by default) */}
                  <Collapsible open={logOpen} onOpenChange={setLogOpen}>
                    <CollapsibleTrigger asChild>
                      <Button
                        variant="ghost"
                        size="sm"
                        className="h-11 w-full justify-between px-2 text-xs text-muted-foreground"
                        aria-label={logOpen ? 'Collapse merge log' : 'Expand merge log'}
                      >
                        <span className="flex items-center gap-1.5">
                          <ScrollText className="size-3.5" aria-hidden />
                          Merge log ({result.report.mergeLog.length})
                        </span>
                        <ChevronDown
                          className={cn('size-3.5 transition-transform', logOpen && 'rotate-180')}
                          aria-hidden
                        />
                      </Button>
                    </CollapsibleTrigger>
                    <CollapsibleContent>
                      <ul className="m-0 flex list-none flex-col gap-1 rounded-md bg-muted/50 p-2 font-mono text-[10px] text-muted-foreground">
                        {result.report.mergeLog.length === 0 ? (
                          <li>No merges needed — every group fits the 15-colour budget.</li>
                        ) : (
                          result.report.mergeLog.map((line, i) => <li key={i}>{line}</li>)
                        )}
                      </ul>
                    </CollapsibleContent>
                  </Collapsible>
                </>
              )}
            </div>
          )}

          <DialogFooter className="items-center gap-2 sm:justify-between">
            {sheet?.groups ? (
              <Button
                variant="outline"
                onClick={onClear}
                className="h-11 text-destructive hover:text-destructive"
                aria-label="Clear colour groups"
              >
                <Trash2 className="size-4" aria-hidden />
                Clear groups
              </Button>
            ) : (
              <span />
            )}
            <div className="flex gap-2">
              <Button variant="outline" className="h-11" onClick={() => onOpenChange(false)}>
                Cancel
              </Button>
              <Button
                onClick={onApply}
                disabled={!result || computing || !sheet}
                className="h-11 bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                aria-label="Apply colour groups to tileset"
              >
                {computing ? (
                  <Loader2 className="size-4 animate-spin" aria-hidden />
                ) : (
                  <Layers className="size-4" aria-hidden />
                )}
                Apply groups
              </Button>
            </div>
          </DialogFooter>
        </motion.div>
      </DialogContent>
    </Dialog>
  );
}
