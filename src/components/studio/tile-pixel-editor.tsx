'use client';

// Active-block pixel editor: 16×16 canvas (configurable per-pixel scale),
// Bottom/Top layer segmented toggle, tool toggle group, palette swatch and
// active color card with 5-bit RGB sliders. Painting targets the active layer.
import { memo, useCallback, useEffect, useRef, useState } from 'react';
import { toast } from 'sonner';
import { Copy, Download, Eraser, PaintBucket, Pencil, Pipette, Trash2 } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Label } from '@/components/ui/label';
import { Slider } from '@/components/ui/slider';
import { ToggleGroup, ToggleGroupItem } from '@/components/ui/toggle-group';
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip';
import { PaletteSwatch } from '@/components/studio/palette-swatch';
import { CHECKER_CSS, Kbd } from '@/components/studio/widgets';
import { useStudio } from '@/store/studio';
import type { BlockLayer, Tool } from '@/lib/gba/types';
import { BLOCK_PX } from '@/lib/gba/types';
import { drawBlock } from '@/lib/gba/render';
import { effectivePalette } from '@/lib/gba/palette';
import { downloadBlob } from '@/lib/gba/image';
import { cssOf, formatBgr15, gbaToRgb8, gbaHex24 } from '@/lib/gba/color';
import { cn } from '@/lib/utils';

const PX_SCALES = [8, 12, 16]; // px per block-pixel

const TOOLS: Array<{ value: Tool; icon: React.ReactNode; label: string; kbd: string }> = [
  { value: 'pencil', icon: <Pencil className="size-4" />, label: 'Pencil', kbd: 'B' },
  { value: 'eraser', icon: <Eraser className="size-4" />, label: 'Eraser', kbd: 'E' },
  { value: 'picker', icon: <Pipette className="size-4" />, label: 'Pipette', kbd: 'I' },
  { value: 'fill', icon: <PaintBucket className="size-4" />, label: 'Bucket fill', kbd: 'F' },
];

export const TilePixelEditor = memo(function TilePixelEditor() {
  const sheet = useStudio((s) => s.sheet);
  const tool = useStudio((s) => s.tool);
  const activeColor = useStudio((s) => s.activeColor);
  const activeLayer = useStudio((s) => s.activeLayer);
  const selectedBlock = useStudio((s) => s.selectedBlock);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const paintingRef = useRef(false);
  const [hoverPx, setHoverPx] = useState<{ x: number; y: number } | null>(null);
  const [pxScale, setPxScale] = useState(12);

  const block = sheet?.blocks[selectedBlock] ?? null;
  // Effective palette of the ACTIVE BLOCK — its colour group's exact palette
  // in multi-palette mode, else the sheet primary. Rendering/edits against the
  // raw sheet primary made every grouped block show wrong colours, and any
  // index ≥ 16 (hi-colour groups) fell back to literal magenta.
  const effPalette = sheet && block ? effectivePalette(sheet, block) : null;
  const color = effPalette?.[activeColor];

  // ---------- raster ----------
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas || !sheet || !block) return;
    canvas.width = BLOCK_PX * pxScale;
    canvas.height = BLOCK_PX * pxScale;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    ctx.clearRect(0, 0, canvas.width, canvas.height);

    // active layer solid, inactive layer ghosted (single-layer editing mode)
    drawBlock(ctx, block, 0, 0, pxScale, effPalette ?? sheet.palette, {
      layerMode: activeLayer,
      checker: true,
      ghostInactive: true,
    });

    // pixel grid
    ctx.lineWidth = 1;
    ctx.strokeStyle = 'rgba(0,0,0,0.10)';
    for (let i = 1; i < BLOCK_PX; i++) {
      ctx.beginPath();
      ctx.moveTo(i * pxScale + 0.5, 0);
      ctx.lineTo(i * pxScale + 0.5, canvas.height);
      ctx.stroke();
      ctx.beginPath();
      ctx.moveTo(0, i * pxScale + 0.5);
      ctx.lineTo(canvas.width, i * pxScale + 0.5);
      ctx.stroke();
    }

    if (hoverPx) {
      ctx.strokeStyle = 'rgba(225,29,72,0.9)'; // rose-600-ish crosshair
      ctx.lineWidth = 2;
      ctx.strokeRect(hoverPx.x * pxScale + 1, hoverPx.y * pxScale + 1, pxScale - 2, pxScale - 2);
    }
  }, [sheet, block, effPalette, activeLayer, pxScale, hoverPx]);

  const pixelFromEvent = useCallback(
    (e: React.PointerEvent<HTMLCanvasElement>) => {
      const rect = e.currentTarget.getBoundingClientRect();
      const x = Math.floor(((e.clientX - rect.left) / rect.width) * BLOCK_PX);
      const y = Math.floor(((e.clientY - rect.top) / rect.height) * BLOCK_PX);
      if (x < 0 || x > BLOCK_PX - 1 || y < 0 || y > BLOCK_PX - 1) return null;
      return { x, y };
    },
    [],
  );

  const paintAt = useCallback(
    (e: React.PointerEvent<HTMLCanvasElement>) => {
      const p = pixelFromEvent(e);
      if (!p) return;
      useStudio.getState().paintBlockPixel(useStudio.getState().selectedBlock, p.x, p.y);
    },
    [pixelFromEvent],
  );

  const onPointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    if (e.button !== 0) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    paintingRef.current = true;
    paintAt(e);
  };

  const onPointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const p = pixelFromEvent(e);
    setHoverPx(p);
    if (paintingRef.current && e.buttons > 0) paintAt(e);
  };

  const endPaint = (e: React.PointerEvent<HTMLCanvasElement>) => {
    paintingRef.current = false;
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      /* already released */
    }
  };

  const onContextMenu = (e: React.MouseEvent<HTMLCanvasElement>) => {
    e.preventDefault();
    const st = useStudio.getState();
    if (st.tool !== 'eraser') st.setTool('eraser'); // right-click = erase
    const rect = e.currentTarget.getBoundingClientRect();
    const x = Math.floor(((e.clientX - rect.left) / rect.width) * BLOCK_PX);
    const y = Math.floor(((e.clientY - rect.top) / rect.height) * BLOCK_PX);
    if (x >= 0 && x <= BLOCK_PX - 1 && y >= 0 && y <= BLOCK_PX - 1) st.paintBlockPixel(st.selectedBlock, x, y);
  };

  if (!sheet || !block || !color) {
    return <p className="text-sm text-muted-foreground">Load a tilesheet to edit pixels.</p>;
  }

  return (
    <div className="flex flex-col gap-4">
      {/* layer + tools */}
      <section className="flex flex-col gap-2">
        <h3 className="flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
          Layer <Kbd>T</Kbd>
          <span className="font-normal normal-case opacity-70">to switch</span>
        </h3>
        <ToggleGroup
          type="single"
          variant="outline"
          value={activeLayer}
          onValueChange={(v) => v && useStudio.getState().setActiveLayer(v as BlockLayer)}
          aria-label="Active block layer"
          className="w-full"
        >
          <ToggleGroupItem
            value="bottom"
            aria-label="Edit bottom layer"
            className="h-9 flex-1 data-[state=on]:border-emerald-500 data-[state=on]:bg-emerald-500/10 data-[state=on]:text-emerald-700 dark:data-[state=on]:text-emerald-400"
          >
            Bottom
          </ToggleGroupItem>
          <ToggleGroupItem
            value="top"
            aria-label="Edit top layer"
            className="h-9 flex-1 data-[state=on]:border-amber-500 data-[state=on]:bg-amber-500/10 data-[state=on]:text-amber-700 dark:data-[state=on]:text-amber-400"
          >
            Top
          </ToggleGroupItem>
        </ToggleGroup>

        <ToggleGroup
          type="single"
          variant="outline"
          value={tool}
          onValueChange={(v) => v && useStudio.getState().setTool(v as Tool)}
          aria-label="Paint tool"
          className="w-full"
        >
          {TOOLS.map((t) => (
            <Tooltip key={t.value}>
              <TooltipTrigger asChild>
                <ToggleGroupItem
                  value={t.value}
                  aria-label={`${t.label} (${t.kbd})`}
                  className="h-9 flex-1 gap-1.5 data-[state=on]:border-emerald-500 data-[state=on]:bg-emerald-500/10 data-[state=on]:text-emerald-700 dark:data-[state=on]:text-emerald-400"
                >
                  {t.icon}
                  <Kbd>{t.kbd}</Kbd>
                </ToggleGroupItem>
              </TooltipTrigger>
              <TooltipContent side="bottom">{t.label}</TooltipContent>
            </Tooltip>
          ))}
        </ToggleGroup>
      </section>

      {/* canvas + zoom stepper */}
      <div className="flex flex-col gap-1.5">
        <div className="flex items-center justify-between gap-2">
          <h3 className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
            Block #{block.id} · 16×16
          </h3>
          <ToggleGroup
            type="single"
            variant="outline"
            value={String(pxScale)}
            onValueChange={(v) => v && setPxScale(Number(v))}
            aria-label="Pixel editor zoom"
          >
            {PX_SCALES.map((s) => (
              <ToggleGroupItem
                key={s}
                value={String(s)}
                aria-label={`${s}px per pixel`}
                className="h-7 w-9 px-1 font-mono text-[10px] data-[state=on]:border-emerald-500 data-[state=on]:bg-emerald-500/10 data-[state=on]:text-emerald-700 dark:data-[state=on]:text-emerald-400"
              >
                {s}
              </ToggleGroupItem>
            ))}
          </ToggleGroup>
        </div>
        <div className="nice-scroll overflow-auto rounded-md border bg-neutral-100 p-2 dark:bg-neutral-900/60">
          <canvas
            ref={canvasRef}
            className="pixelated block cursor-crosshair touch-none select-none rounded-sm"
            style={{ width: BLOCK_PX * pxScale, height: BLOCK_PX * pxScale }}
            onPointerDown={onPointerDown}
            onPointerMove={onPointerMove}
            onPointerUp={endPaint}
            onPointerCancel={endPaint}
            onPointerLeave={() => {
              paintingRef.current = false;
              setHoverPx(null);
            }}
            onContextMenu={onContextMenu}
            aria-label={`Pixel editor for block #${block.id} ${activeLayer} layer — drag to paint, right-click to erase`}
            role="img"
          />
        </div>
        <p className={cn('text-[11px] text-muted-foreground')}>
          Editing <span className="font-medium capitalize text-foreground">{activeLayer}</span> layer
          · inactive layer shown ghosted
        </p>
      </div>

      {/* palette */}
      <section className="flex flex-col gap-2">
        <div className="flex items-center justify-between gap-2">
          <h3 className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
            Palette
          </h3>
          <Button
            variant="ghost"
            size="sm"
            className="h-7 px-2 text-[11px] text-muted-foreground hover:text-foreground"
            aria-label="Download palette as JASC .pal file"
            onClick={() => {
              if (!sheet) return;
              const lines = ['JASC-PAL', '0100', '16'];
              for (let i = 0; i < 16; i++) {
                const [r, g, b] = gbaToRgb8(sheet.palette[i]!);
                lines.push(`${r} ${g} ${b}`);
              }
              const blob = new Blob([lines.join('\n')], { type: 'text/plain' });
              const base = (sheet.name || 'palette').replace(/[^a-z0-9_]+/gi, '_');
              downloadBlob(blob, `${base}.pal`);
              toast.success('Palette downloaded (.pal)', {
                description: 'JASC-PAL format — 16 GBA colors at 8-bit precision.',
              });
            }}
          >
            <Download className="size-3.5" /> .pal
          </Button>
        </div>
        <PaletteSwatch />
      </section>

      {/* active color */}
      <section className="flex flex-col gap-3 rounded-md border bg-card p-3 shadow-sm">
        <h3 className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
          Active color · {activeColor}
        </h3>
        <div className="flex items-center gap-3">
          <span
            className="relative h-10 w-10 shrink-0 rounded-md border"
            title={gbaHex24(color)}
            style={{ backgroundColor: cssOf(color) }}
          >
            {activeColor === 0 && (
              <span
                aria-hidden
                className="absolute inset-0 rounded-[inherit]"
                style={{ backgroundImage: CHECKER_CSS, backgroundSize: '50% 50%' }}
              />
            )}
          </span>
          <div className="min-w-0 font-mono text-xs">
            <div className="truncate">{gbaHex24(color)}</div>
            <div className="truncate text-muted-foreground">{formatBgr15(color)}</div>
          </div>
          <Button
            variant="ghost"
            size="icon"
            className="ml-auto h-7 w-7"
            aria-label="Copy color hex value"
            onClick={() => {
              void navigator.clipboard
                .writeText(gbaHex24(color))
                .then(() => toast.success(`Copied ${gbaHex24(color)}`))
                .catch(() => toast.error('Clipboard unavailable'));
            }}
          >
            <Copy className="size-3.5" />
          </Button>
        </div>
        <div className="grid gap-2">
          {(
            [
              ['R', color.r, (r: number) => ({ ...color, r })],
              ['G', color.g, (g: number) => ({ ...color, g })],
              ['B', color.b, (b: number) => ({ ...color, b })],
            ] as const
          ).map(([ch, val, mk]) => (
            <div key={ch} className="flex items-center gap-3">
              <Label htmlFor={`gba-${ch}`} className="w-3 font-mono text-xs">
                {ch}
              </Label>
              <Slider
                id={`gba-${ch}`}
                min={0}
                max={31}
                step={1}
                value={[val]}
                onValueChange={([v]) => useStudio.getState().setPaletteColor(activeColor, mk(v))}
                aria-label={`${ch} channel (5-bit)`}
                className="[&_[role=slider]]:border-emerald-600 [&_[role=slider]]:bg-emerald-600"
              />
              <span className="w-6 text-right font-mono text-xs tabular-nums text-muted-foreground">
                {val}
              </span>
            </div>
          ))}
        </div>
        <div className="flex gap-2">
          <Button
            size="sm"
            onClick={() => useStudio.getState().fillBlock(selectedBlock, activeColor)}
            className="h-9 flex-1 bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
            aria-label={`Fill block #${block.id} ${activeLayer} layer with color ${activeColor}`}
          >
            <PaintBucket className="size-4" /> Fill layer
          </Button>
          <Button
            size="sm"
            variant="ghost"
            onClick={() => useStudio.getState().clearBlock(selectedBlock)}
            className="h-9 text-destructive hover:text-destructive"
            aria-label={`Clear block #${block.id} ${activeLayer} layer`}
          >
            <Trash2 className="size-4" /> Clear layer
          </Button>
        </div>
      </section>
    </div>
  );
});
