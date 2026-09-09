'use client';

// Tilesheet grid editor: one canvas of 16×16 blocks rendered via
// renderTilesheetCanvas, block selection (shift = rect select), clipboard ops,
// flips, zoom, grid overlay, index chips, colour-group chips, zoom-to-fit,
// quick tiles.png.
import { memo, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { toast } from 'sonner';
import {
  ClipboardPaste,
  Copy,
  Eraser,
  FlipHorizontal,
  FlipVertical,
  Grid3x3,
  Hash,
  ImageDown,
  Layers,
  Rows3,
  Scissors,
  Scan,
  Trash2,
  ZoomIn,
  ZoomOut,
} from 'lucide-react';
import { Badge } from '@/components/ui/badge';
import { useStudio } from '@/store/studio';
import { renderTilesheetCanvas } from '@/lib/gba/render';
import { BLOCK_PX } from '@/lib/gba/types';
import { canvasToPngBlob, downloadBlob } from '@/lib/gba/image';
import { IconBtn, errorMessage, groupChipColor } from '@/components/studio/widgets';
import { cn } from '@/lib/utils';

const EMERALD = '#10b981'; // emerald-500
const EMERALD_DARK = '#059669'; // emerald-600

export const TilesheetEditor = memo(function TilesheetEditor() {
  const sheet = useStudio((s) => s.sheet);
  const zoom = useStudio((s) => s.zoom);
  const selection = useStudio((s) => s.selection);
  const selectedBlock = useStudio((s) => s.selectedBlock);
  const showGrid = useStudio((s) => s.showGrid);
  const hasClipboard = useStudio((s) => s.clipboard !== null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const wrapRef = useRef<HTMLDivElement>(null);
  const anchorRef = useRef<number | null>(null);
  const draggingRef = useRef(false);
  /** Cached sheet raster — rebuilt ONLY when pixels/zoom/grid/indices change.
   *  Hover + selection redraws are then a single drawImage blit (perf). */
  const rasterRef = useRef<HTMLCanvasElement | null>(null);
  const [hover, setHover] = useState<number | null>(null);
  const [showIndices, setShowIndices] = useState(true);
  const [showGroups, setShowGroups] = useState(false);
  const hasGroups = !!sheet?.groups;

  // ---------- cached base raster (sheet pixels + grid + id chips) ----------
  useEffect(() => {
    const sheet_ = sheet;
    if (!sheet_) {
      rasterRef.current = null;
      return;
    }
    const raster = renderTilesheetCanvas(sheet_, zoom, {
      transparent: 'checker',
      gridOverlay: showGrid,
    });
    // colour-group chips (bar + ring in the group's chip colour) are static
    // per sheet+zoom → bake them into the cache too (under the id labels)
    if (showGroups && sheet_.groups) {
      const gctx = raster.getContext('2d');
      if (gctx) {
        for (let i = 0; i < sheet_.blocks.length; i++) {
          const b = sheet_.blocks[i];
          const slot = b?.palette ?? 0;
          if (!b || slot <= 0) continue;
          const x = (i % sheet_.columns) * BLOCK_PX * zoom;
          const y = Math.floor(i / sheet_.columns) * BLOCK_PX * zoom;
          const chip = groupChipColor(slot);
          gctx.fillStyle = chip;
          gctx.fillRect(x, y, BLOCK_PX * zoom, 6);
          gctx.globalAlpha = 0.8; // subtle ring
          gctx.strokeStyle = chip;
          gctx.lineWidth = 1;
          gctx.strokeRect(x + 0.5, y + 0.5, BLOCK_PX * zoom - 1, BLOCK_PX * zoom - 1);
          gctx.globalAlpha = 1;
        }
      }
    }
    // block id chips are static per sheet+zoom → bake them into the cache
    if (showIndices && zoom >= 2) {
      const ctx = raster.getContext('2d');
      if (ctx) {
        ctx.font = 'bold 10px ui-monospace, monospace';
        ctx.textBaseline = 'top';
        for (let i = 0; i < sheet_.blocks.length; i++) {
          const x = (i % sheet_.columns) * BLOCK_PX * zoom;
          const y = Math.floor(i / sheet_.columns) * BLOCK_PX * zoom;
          const label = String(sheet_.blocks[i]?.id ?? i);
          const cw = ctx.measureText(label).width + 6;
          ctx.fillStyle = 'rgba(2,6,23,0.72)';
          ctx.beginPath();
          ctx.roundRect(x + 2, y + 2, cw, 13, 3);
          ctx.fill();
          ctx.fillStyle = '#a7f3d0';
          ctx.fillText(label, x + 5, y + 3.5);
        }
      }
    }
    rasterRef.current = raster;
  }, [sheet, zoom, showGrid, showIndices, showGroups]);

  // ---------- overlays: blit raster + selection/hover/active outlines ----------
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas || !sheet) return;
    const w = sheet.columns * BLOCK_PX * zoom;
    const h = sheet.rows * BLOCK_PX * zoom;
    if (canvas.width !== w) canvas.width = w;
    if (canvas.height !== h) canvas.height = h;
    canvas.style.width = `${w}px`;
    canvas.style.height = `${h}px`;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    ctx.clearRect(0, 0, w, h);
    if (rasterRef.current) ctx.drawImage(rasterRef.current, 0, 0);

    const blockPx = BLOCK_PX * zoom;
    const blockRect = (i: number) => ({
      x: (i % sheet.columns) * blockPx,
      y: Math.floor(i / sheet.columns) * blockPx,
    });

    // selected block outline (when there is no rect selection)
    if (!selection && sheet.blocks[selectedBlock]) {
      const { x, y } = blockRect(selectedBlock);
      ctx.strokeStyle = EMERALD_DARK;
      ctx.lineWidth = 2;
      ctx.setLineDash([4, 3]);
      ctx.strokeRect(x + 1, y + 1, blockPx - 2, blockPx - 2);
      ctx.setLineDash([]);
    }

    // selection rect (inclusive block-index endpoints)
    if (selection) {
      const a = Math.min(selection.start, selection.end);
      const b = Math.max(selection.start, selection.end);
      const cols = sheet.columns;
      const c1 = Math.min(a % cols, b % cols);
      const c2 = Math.max(a % cols, b % cols);
      const r1 = Math.min(Math.floor(a / cols), Math.floor(b / cols));
      const r2 = Math.max(Math.floor(a / cols), Math.floor(b / cols));
      const x = c1 * blockPx;
      const y = r1 * blockPx;
      const rw = (c2 - c1 + 1) * blockPx;
      const rh = (r2 - r1 + 1) * blockPx;
      ctx.fillStyle = 'rgba(16,185,129,0.12)';
      ctx.fillRect(x, y, rw, rh);
      ctx.strokeStyle = EMERALD;
      ctx.lineWidth = 2;
      ctx.strokeRect(x + 1, y + 1, rw - 2, rh - 2);
    }

    // hover outline
    if (hover !== null) {
      const { x, y } = blockRect(hover);
      if (x < w && y < h) {
        ctx.strokeStyle = 'rgba(0,0,0,0.35)';
        ctx.lineWidth = 1;
        ctx.strokeRect(x + 0.5, y + 0.5, blockPx - 1, blockPx - 1);
        ctx.strokeStyle = 'rgba(255,255,255,0.5)';
        ctx.lineWidth = 2;
        ctx.strokeRect(x + 1, y + 1, blockPx - 2, blockPx - 2);
      }
    }
  }, [sheet, zoom, selection, selectedBlock, hover, showGrid, showIndices, showGroups]);

  const blockFromEvent = useCallback(
    (e: React.PointerEvent<HTMLCanvasElement>): number | null => {
      if (!sheet) return null;
      const rect = e.currentTarget.getBoundingClientRect();
      const x = Math.floor(((e.clientX - rect.left) / rect.width) * sheet.columns);
      const y = Math.floor(((e.clientY - rect.top) / rect.height) * sheet.rows);
      const cx = Math.max(0, Math.min(sheet.columns - 1, x));
      const cy = Math.max(0, Math.min(sheet.rows - 1, y));
      return cy * sheet.columns + cx;
    },
    [sheet],
  );

  const onPointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    if (!sheet) return;
    const idx = blockFromEvent(e);
    if (idx === null) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    draggingRef.current = true;
    const st = useStudio.getState();
    if (e.shiftKey) {
      const anchor = anchorRef.current ?? st.selectedBlock;
      st.setSelectionRange(anchor, idx);
    } else {
      anchorRef.current = idx;
      st.selectBlock(idx);
    }
  };

  const onPointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const idx = blockFromEvent(e);
    setHover(idx);
    if (!sheet || !draggingRef.current || !e.shiftKey) return;
    if (idx === null) return;
    const anchor = anchorRef.current ?? useStudio.getState().selectedBlock;
    useStudio.getState().setSelectionRange(anchor, idx);
  };

  const endDrag = (e: React.PointerEvent<HTMLCanvasElement>) => {
    draggingRef.current = false;
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      /* already released */
    }
  };

  // ---------- header actions ----------
  const onCopy = () => {
    const n = useStudio.getState().copySelection();
    if (n) toast.success(`Copied ${n} block${n === 1 ? '' : 's'}`);
  };
  const onCut = () => {
    const n = useStudio.getState().cutSelection();
    if (n) toast.success(`Cut ${n} block${n === 1 ? '' : 's'}`);
  };
  const onPaste = () => {
    const n = useStudio.getState().pasteAt(useStudio.getState().selectedBlock);
    if (n) toast.success(`Pasted ${n} block${n === 1 ? '' : 's'}`);
  };

  /** Remove the selected metatiles (or the active block) from the sheet. */
  const onDeleteBlocks = () => {
    const n = useStudio.getState().deleteSelectedBlocks();
    if (n) toast.success(`Removed ${n} metatile${n === 1 ? '' : 's'}`);
  };

  /** Zero both pixel layers of the selection; metatiles stay in place. */
  const onClearPixels = () => {
    useStudio.getState().deleteSelection();
    toast.success('Selection pixels cleared');
  };

  const onFit = () => {
    if (!sheet || !wrapRef.current) return;
    const avail = wrapRef.current.clientWidth - 20;
    const fit = Math.max(1, Math.min(8, Math.floor(avail / (sheet.columns * BLOCK_PX))));
    useStudio.getState().setZoom(fit);
  };

  const onDownloadPng = async () => {
    if (!sheet) return;
    try {
      const canvas = renderTilesheetCanvas(sheet, 1, { transparent: 'magenta' });
      const blob = await canvasToPngBlob(canvas);
      const base = sheet.name.replace(/[^a-z0-9_]+/gi, '_') || 'tilesheet';
      downloadBlob(blob, `${base}_blocks.png`);
      toast.success('Blocks PNG downloaded', {
        description: 'Magenta (index 0) marks transparency · 16×16 blocks, 8 per row.',
      });
    } catch (err) {
      toast.error('PNG export failed', {
        description: errorMessage(err),
      });
    }
  };

  const activeBlock = sheet?.blocks[selectedBlock];
  const activeSlot = activeBlock?.palette ?? 0;

  const selectionCount = useMemo(() => {
    if (!sheet || !selection) return 1;
    const a = Math.min(selection.start, selection.end);
    const b = Math.max(selection.start, selection.end);
    const cols = sheet.columns;
    const w = Math.abs((a % cols) - (b % cols)) + 1;
    const hRect = Math.abs(Math.floor(a / cols) - Math.floor(b / cols)) + 1;
    return w * hRect;
  }, [sheet, selection]);

  if (!sheet) return null;

  return (
    <div className="flex min-h-0 flex-col gap-2">
      <div className="flex flex-wrap items-center gap-1">
        <IconBtn label="Zoom out (−)" className="h-9 w-9 lg:h-10 lg:w-10" onClick={() => useStudio.getState().zoomOut()}>
          <ZoomOut className="size-4" />
        </IconBtn>
        <span
          className="w-9 text-center font-mono text-xs tabular-nums text-muted-foreground"
          aria-live="polite"
        >
          {zoom}×
        </span>
        <IconBtn label="Zoom in (+)" className="h-9 w-9 lg:h-10 lg:w-10" onClick={() => useStudio.getState().zoomIn()}>
          <ZoomIn className="size-4" />
        </IconBtn>
        <div className="mx-1 h-6 w-px shrink-0 self-center bg-border" aria-hidden />
        <IconBtn label="Copy (C)" className="h-9 w-9 lg:h-10 lg:w-10" onClick={onCopy}>
          <Copy className="size-4" />
        </IconBtn>
        <IconBtn label="Cut (X)" className="h-9 w-9 lg:h-10 lg:w-10" onClick={onCut}>
          <Scissors className="size-4" />
        </IconBtn>
        <IconBtn label="Paste at selected block (V)" className="h-9 w-9 lg:h-10 lg:w-10" onClick={onPaste} disabled={!hasClipboard}>
          <ClipboardPaste className="size-4" />
        </IconBtn>
        <IconBtn
          label="Delete selected metatiles (Del)"
          className="h-9 w-9 lg:h-10 lg:w-10"
          destructive
          onClick={onDeleteBlocks}
        >
          <Trash2 className="size-4" />
        </IconBtn>
        <IconBtn
          label="Clear selection pixels (Shift+Del)"
          className="h-9 w-9 lg:h-10 lg:w-10"
          destructive
          onClick={onClearPixels}
        >
          <Eraser className="size-4" />
        </IconBtn>
        <IconBtn label="Flip blocks horizontally" className="h-9 w-9 lg:h-10 lg:w-10" onClick={() => useStudio.getState().flipSelection(true, false)}>
          <FlipHorizontal className="size-4" />
        </IconBtn>
        <IconBtn label="Flip blocks vertically" className="h-9 w-9 lg:h-10 lg:w-10" onClick={() => useStudio.getState().flipSelection(false, true)}>
          <FlipVertical className="size-4" />
        </IconBtn>
        <div className="mx-1 h-6 w-px shrink-0 self-center bg-border" aria-hidden />
        <IconBtn
          label="Grid overlay (subtiles + block edges)"
          className="h-9 w-9 lg:h-10 lg:w-10"
          active={showGrid}
          onClick={() => useStudio.getState().setShowGrid(!showGrid)}
        >
          <Grid3x3 className="size-4" />
        </IconBtn>
        <IconBtn
          label="Block id labels"
          className="h-9 w-9 lg:h-10 lg:w-10"
          active={showIndices}
          onClick={() => setShowIndices((v) => !v)}
        >
          <Hash className="size-4" />
        </IconBtn>
        <IconBtn
          label="Colour group overlay"
          className="h-9 w-9 lg:h-10 lg:w-10"
          tooltip={hasGroups ? undefined : 'Run Smart colour grouping first'}
          active={showGroups}
          disabled={!hasGroups}
          onClick={() => setShowGroups((v) => !v)}
        >
          <Layers className="size-4" />
        </IconBtn>
        <IconBtn label="Zoom to fit width" className="h-9 w-9 lg:h-10 lg:w-10" onClick={onFit}>
          <Scan className="size-4" />
        </IconBtn>
        <IconBtn label="Download blocks PNG" className="h-9 w-9 lg:h-10 lg:w-10" onClick={() => void onDownloadPng()}>
          <ImageDown className="size-4" />
        </IconBtn>
        <div className="mx-1 h-6 w-px shrink-0 self-center bg-border" aria-hidden />
        <IconBtn
          label="Add blank row (8 blocks)"
          className="h-9 w-9 lg:h-10 lg:w-10"
          onClick={() => {
            useStudio.getState().addBlankBlocks(1);
            toast.success('Blank row added');
          }}
        >
          <Rows3 className="size-4" />
        </IconBtn>
        <div className="ml-auto flex items-center gap-2">
          {selection && selectionCount > 1 && (
            <Badge
              aria-label={`${selectionCount} blocks selected`}
              className="border-emerald-500/40 bg-emerald-500/10 text-emerald-700 dark:text-emerald-400"
            >
              {selectionCount} selected
            </Badge>
          )}
          <Badge variant="outline" className="font-mono text-[10px]">
            #{sheet.blocks[selectedBlock]?.id ?? selectedBlock}
          </Badge>
          {activeSlot > 0 && (
            <Badge
              variant="outline"
              className="font-mono text-[10px]"
              title="Colour group palette slot"
            >
              pal {activeSlot}
            </Badge>
          )}
        </div>
      </div>

      <div
        ref={wrapRef}
        className={cn(
          'nice-scroll overflow-auto rounded-md border bg-neutral-100 p-2 dark:bg-neutral-900/60',
          'max-h-[420px] lg:max-h-[520px]',
        )}
      >
        <canvas
          ref={canvasRef}
          className="pixelated block touch-none select-none"
          onPointerDown={onPointerDown}
          onPointerMove={onPointerMove}
          onPointerUp={endDrag}
          onPointerCancel={endDrag}
          onPointerLeave={() => {
            draggingRef.current = false;
            setHover(null);
          }}
          aria-label="Tilesheet canvas — click to select a block, shift-drag for a range"
          role="img"
        />
      </div>
    </div>
  );
});
