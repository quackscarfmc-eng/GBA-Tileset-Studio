'use client';

// Shared import dialog — used by the header and the empty state.
// Routes by extension: .zip → Porymap ZIP project import, anything else → PNG
// quantization with an optional source-cell resize (e.g. 32×32 tiles → 16×16).
// PNG extras: smart indexing (colour groups), empty-metatile cleanup and
// pre-import prefab capture (drag-select a region on the source preview).
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, memo } from 'react';
import { motion } from 'framer-motion';
import { Blocks, Crop, Loader2, Maximize2, Ruler, ZoomIn, ZoomOut } from 'lucide-react';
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
import { Checkbox } from '@/components/ui/checkbox';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Slider } from '@/components/ui/slider';
import { Switch } from '@/components/ui/switch';
import { useStudio } from '@/store/studio';
import { usePrefabs, savePrefab } from '@/store/prefabs';
import { imageDataToCanvas, fileToImageData, padToMultiple } from '@/lib/gba/image';
import { detectTileSize, resizeCells, type ResizeMethod } from '@/lib/gba/rescale';
import { DEFAULT_GROUPING_THRESHOLD } from '@/lib/gba/grouping';
import { describeCleanup } from '@/lib/gba/cleanup';
import { renderBlockImageData } from '@/lib/gba/render';
import { BLOCK_PX } from '@/lib/gba/types';
import { blockLike, capturePrefabFromImage } from '@/lib/gba/prefab-capture';
import type { Prefab, PrefabLayerPair } from '@/lib/gba/prefabs';
import { FADE_IN, SizeMethodPicker, errorMessage, nextPrefabName } from '@/components/studio/widgets';
import { cn } from '@/lib/utils';

const isZipName = (name: string): boolean => /\.zip$/i.test(name);

const AUTO = '__auto__';

// Source image scaled to a small raster for the preview <img> (pixelated CSS
// upscales it further). The source-cell GRID is NOT baked in anymore — it is
// drawn into the selection overlay at SCREEN resolution inside <SourceSelector>,
// so it stays crisp at any zoom level (a baked raster grid turned into thick
// amber bands once the enlarged view zoomed in).
// Module-scope on purpose: the preview useMemo below runs before component
// consts are initialized, and this is a pure function of its arguments.
const renderSourceImage = (img: ImageData): { url: string; w: number; h: number } => {
  const maxPx = 192;
  const scale = Math.max(1, Math.min(8, Math.floor(maxPx / Math.max(img.width, img.height)) || 1));
  const canvas = imageDataToCanvas(img);
  const off = document.createElement('canvas');
  off.width = canvas.width * scale;
  off.height = canvas.height * scale;
  const octx = off.getContext('2d');
  if (!octx) return { url: canvas.toDataURL(), w: canvas.width, h: canvas.height };
  octx.imageSmoothingEnabled = false;
  octx.drawImage(canvas, 0, 0, off.width, off.height);
  return { url: off.toDataURL(), w: off.width, h: off.height };
};

/** Normalized selection rect in SOURCE-grid cell units (c0<=c1, r0<=r1). */
interface SelRect {
  c0: number;
  r0: number;
  c1: number;
  r1: number;
}

/** Display size presets for the prefab source preview (max edge in px). */
const PREVIEW_SIZES = [192, 288, 384] as const;

interface PreviewData {
  url: string;
  w: number;
  h: number;
  srcGridUrl: string;
  /** Natural pixel size of the grid-overlaid source image (pre CSS). */
  srcGridW: number;
  srcGridH: number;
  srcCell: number;
  srcW: number;
  srcH: number;
}

/**
 * The drag-to-select source image with a live screen-resolution grid overlay +
 * selection rect. Self-contained (own refs/observers) so it can render BOTH
 * inline and inside the full-screen Enlarge dialog while sharing the parent's
 * `sel` state.
 *
 * Enlarged mode (`scrollZoom`): the mouse wheel zooms the image around the
 * cursor, +/−/Fit buttons show the zoom %, HOLDING THE RIGHT MOUSE BUTTON
 * pans the view, and native scrollbars work too — large tilesets finally
 * scale nicely. The image keeps its exact source aspect ratio at every zoom
 * level (height:auto + explicit aspect-ratio; only the width is rounded), and
 * the LEFT button is strictly for prefab selection.
 */
const SOURCE_ZOOM_MAX = 16; // max CSS px per source-raster px
const SOURCE_ZOOM_WHEEL = 0.0022; // wheel deltaY → zoom exponent

const SourceSelector = memo(function SourceSelector({
  preview,
  sel,
  onSel,
  disabled,
  maxPx,
  label,
  scrollZoom = false,
}: {
  preview: PreviewData;
  sel: SelRect | null;
  onSel: (sel: SelRect | null) => void;
  disabled?: boolean;
  maxPx: number;
  label: string;
  /** Enlarged mode: wheel zooms cursor-anchored, scrollbars pan, toolbar shown. */
  scrollZoom?: boolean;
}) {
  const boxRef = useRef<HTMLDivElement>(null);
  const scrollRef = useRef<HTMLDivElement>(null);
  const overlayRef = useRef<HTMLCanvasElement>(null);
  const dragAnchor = useRef<{ c: number; r: number } | null>(null);
  const [boxVersion, setBoxVersion] = useState(0);
  const [zoom, setZoom] = useState(1); // multiplier over the fit scale
  // measured visible area of the scroll container (scrollZoom mode) — makes
  // "fit" account for the dialog chrome instead of guessing from window size
  const [avail, setAvail] = useState<{ w: number; h: number } | null>(null);

  // display scale (CSS px per source-raster px) at zoom === 1.
  // Inline: fit `maxPx` with a 192px floor. Enlarged: fit the MEASURED scroll
  // area so the whole image is visible without scrolling at 100%.
  const fitScale = (() => {
    const W = preview.srcGridW;
    const H = preview.srcGridH;
    const natural = Math.max(W, H);
    if (natural <= 0) return 1;
    if (!scrollZoom || !avail || avail.w < 32 || avail.h < 32) {
      return Math.min(8, Math.max(maxPx / natural, 192 / natural));
    }
    return Math.max(0.05, Math.min(8, Math.min(avail.w / W, avail.h / H)));
  })();
  const scale = fitScale * zoom;
  // Only the WIDTH is rounded — the height follows via the img's exact
  // aspect-ratio, so the source proportions can never drift/wobble as the
  // zoom level changes (two independent Math.rounds distorted large sheets).
  const dispW = Math.round(preview.srcGridW * scale);

  // refs mirror live values for the non-passive wheel listener + toolbar
  // (kept in sync after commit — the react-hooks/refs rule forbids writes
  // during render, and the listener reads them before any later event)
  const zoomRef = useRef(zoom);
  const fitRef = useRef(fitScale);
  useEffect(() => {
    zoomRef.current = zoom;
    fitRef.current = fitScale;
  }, [zoom, fitScale]);
  // scroll correction consumed right after the zoomed image re-lays out
  const pendingPan = useRef<{ mx: number; my: number; ratio: number } | null>(null);

  const clampScale = (s: number): number =>
    Math.max(Math.min(fitRef.current, 0.5), Math.min(SOURCE_ZOOM_MAX, s));

  const zoomBy = (factor: number) => {
    const fit = fitRef.current;
    // update the ref IMMEDIATELY — rapid clicks/wheel events arrive before
    // React commits + the sync effect runs, so the ref must not lag behind
    const next = clampScale(fit * zoomRef.current * factor) / fit;
    zoomRef.current = next;
    setZoom(next);
  };

  // wheel = cursor-anchored zoom. Non-passive listener so preventDefault works
  // (React attaches wheel as passive — the page would scroll-jack otherwise).
  useEffect(() => {
    if (!scrollZoom) return;
    const el = scrollRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      if (e.shiftKey) return; // shift+wheel keeps native horizontal scroll
      e.preventDefault();
      const fit = fitRef.current;
      const prev = zoomRef.current;
      const factor = Math.exp(-e.deltaY * SOURCE_ZOOM_WHEEL); // scroll up = enlarge
      const nextScale = clampScale(fit * prev * factor);
      if (Math.abs(nextScale - fit * prev) < 1e-6) return; // parked at a bound
      const rect = el.getBoundingClientRect();
      const next = nextScale / fit;
      zoomRef.current = next; // keep the ref ahead of the React commit
      pendingPan.current = {
        mx: e.clientX - rect.left,
        my: e.clientY - rect.top,
        ratio: nextScale / (fit * prev),
      };
      setZoom(next);
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [scrollZoom]);

  // re-anchor the content under the cursor once the new scale has laid out
  useLayoutEffect(() => {
    const el = scrollRef.current;
    const p = pendingPan.current;
    if (!el || !p) return;
    pendingPan.current = null;
    el.scrollLeft = (el.scrollLeft + p.mx) * p.ratio - p.mx;
    el.scrollTop = (el.scrollTop + p.my) * p.ratio - p.my;
  }, [zoom]);

  const cellFromEvent = (e: React.PointerEvent<HTMLDivElement>) => {
    const el = boxRef.current;
    if (!el) return null;
    const rect = el.getBoundingClientRect();
    if (rect.width < 2 || rect.height < 2) return null;
    const cols = Math.max(1, Math.floor(preview.srcW / preview.srcCell));
    const rows = Math.max(1, Math.floor(preview.srcH / preview.srcCell));
    const c = Math.floor(((e.clientX - rect.left) / rect.width) * cols);
    const r = Math.floor(((e.clientY - rect.top) / rect.height) * rows);
    return {
      c: Math.max(0, Math.min(cols - 1, c)),
      r: Math.max(0, Math.min(rows - 1, r)),
    };
  };

  const onDown = (e: React.PointerEvent<HTMLDivElement>) => {
    // LEFT button selects prefabs — right (pan) / middle / other buttons and
    // modified clicks must never start a selection.
    if (disabled || !onSel || e.button !== 0) return;
    const p = cellFromEvent(e);
    if (!p) return;
    try {
      e.currentTarget.setPointerCapture(e.pointerId);
    } catch {
      // synthetic pointers (QA drivers) may not support capture — drag still works in-window
    }
    dragAnchor.current = { c: p.c, r: p.r };
    // click without drag selects a single cell
    onSel({ c0: p.c, r0: p.r, c1: p.c, r1: p.r });
  };

  const onMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const anchor = dragAnchor.current;
    if (!anchor || !onSel) return;
    const p = cellFromEvent(e);
    if (!p) return;
    const next = {
      c0: Math.min(anchor.c, p.c),
      r0: Math.min(anchor.r, p.r),
      c1: Math.max(anchor.c, p.c),
      r1: Math.max(anchor.r, p.r),
    };
    if (sel && sel.c0 === next.c0 && sel.r0 === next.r0 && sel.c1 === next.c1 && sel.r1 === next.r1) return;
    onSel(next);
  };

  const onUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!dragAnchor.current) return;
    dragAnchor.current = null;
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      // ignore — capture may already be gone
    }
  };

  // redraw the screen-resolution grid + selection overlay whenever the
  // selection, box size or zoom level changes
  useEffect(() => {
    const wrap = boxRef.current;
    const c = overlayRef.current;
    if (!wrap || !c) return;
    const w = wrap.clientWidth;
    const h = wrap.clientHeight;
    if (c.width !== w) c.width = w;
    if (c.height !== h) c.height = h;
    const ctx = c.getContext('2d');
    if (!ctx) return;
    ctx.clearRect(0, 0, w, h);
    if (w < 2 || h < 2) return;
    const cols = Math.max(1, Math.floor(preview.srcW / preview.srcCell));
    const rows = Math.max(1, Math.floor(preview.srcH / preview.srcCell));
    const cw = w / cols;
    const ch = h / rows;
    // source-cell grid at SCREEN resolution — crisp at any zoom; skipped when
    // cells get too small to be useful (moiré on exceptionally large sheets)
    if (cw >= 4 && ch >= 4) {
      ctx.strokeStyle = 'rgba(245,158,11,0.7)'; // amber, project accent
      ctx.lineWidth = 1;
      ctx.beginPath();
      for (let x = 1; x < cols; x++) {
        const gx = Math.round(x * cw) + 0.5;
        ctx.moveTo(gx, 0);
        ctx.lineTo(gx, h);
      }
      for (let y = 1; y < rows; y++) {
        const gy = Math.round(y * ch) + 0.5;
        ctx.moveTo(0, gy);
        ctx.lineTo(w, gy);
      }
      ctx.stroke();
    }
    if (!sel) return;
    const x = sel.c0 * cw;
    const y = sel.r0 * ch;
    const rw = (sel.c1 - sel.c0 + 1) * cw;
    const rh = (sel.r1 - sel.r0 + 1) * ch;
    ctx.fillStyle = 'rgba(16,185,129,0.25)';
    ctx.fillRect(x, y, rw, rh);
    ctx.strokeStyle = 'rgba(5,150,105,0.95)';
    ctx.lineWidth = 2;
    ctx.strokeRect(x + 1, y + 1, rw - 2, rh - 2);
  }, [sel, preview, boxVersion, zoom]);

  // keep the overlay canvas aligned with the displayed image box
  useEffect(() => {
    const el = boxRef.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setBoxVersion((v) => v + 1));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  /* ---- right-button drag = pan (left stays selection-only) ---- */
  const panRef = useRef<{ id: number; x: number; y: number; sl: number; st: number } | null>(null);
  const [panning, setPanning] = useState(false);

  const onPanDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!scrollZoom || e.button !== 2) return;
    const el = scrollRef.current;
    if (!el) return;
    panRef.current = { id: e.pointerId, x: e.clientX, y: e.clientY, sl: el.scrollLeft, st: el.scrollTop };
    setPanning(true);
    try {
      e.currentTarget.setPointerCapture(e.pointerId);
    } catch {
      // synthetic pointers (QA drivers) may not support capture — pan still works in-window
    }
  };

  const onPanMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const p = panRef.current;
    const el = scrollRef.current;
    if (!p || !el || e.pointerId !== p.id) return;
    el.scrollLeft = p.sl - (e.clientX - p.x);
    el.scrollTop = p.st - (e.clientY - p.y);
  };

  const onPanUp = (e: React.PointerEvent<HTMLDivElement>) => {
    const p = panRef.current;
    if (!p || e.pointerId !== p.id) return;
    panRef.current = null;
    setPanning(false);
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      // ignore — capture may already be gone
    }
  };

  // measure the scroll viewport so 100% zoom truly fits the visible area
  useEffect(() => {
    if (!scrollZoom) return;
    const el = scrollRef.current;
    if (!el) return;
    const ro = new ResizeObserver(() => {
      // clientWidth/Height include the p-2 padding (8px per side)
      setAvail({ w: el.clientWidth - 16, h: el.clientHeight - 16 });
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, [scrollZoom]);

  const image = (
    <div
      ref={boxRef}
      role="group"
      aria-label={label}
      className={cn(
        // max-w-none + shrink-0: the img must NEVER be clamped to the scroll
        // viewport — Tailwind preflight's `max-width:100%` (plus flex shrink)
        // otherwise squashes the image flat against the container at high zoom
        // (width capped while height grew → distorted proportions + no
        // horizontal pan). The box keeps the img's true zoomed size instead.
        'relative m-auto max-w-none shrink-0 cursor-crosshair touch-none select-none rounded-sm',
        sel && 'ring-2 ring-emerald-500',
        panning && 'cursor-grabbing',
      )}
      onPointerDown={onDown}
      onPointerMove={onMove}
      onPointerUp={onUp}
      onPointerCancel={onUp}
    >
      <img
        src={preview.srcGridUrl}
        alt={`Source image ${preview.srcW}×${preview.srcH}`}
        className="pixelated block max-w-none rounded-sm border bg-neutral-100 dark:bg-neutral-900/60"
        // width only + exact source aspect-ratio → the image is ALWAYS in
        // proportion (the browser derives the height; no rounding drift)
        style={{ width: dispW, height: 'auto', aspectRatio: `${preview.srcGridW} / ${preview.srcGridH}` }}
        draggable={false}
      />
      <canvas ref={overlayRef} aria-hidden className="pointer-events-none absolute inset-0" />
    </div>
  );

  if (!scrollZoom) return image;

  return (
    <div className="flex min-h-0 w-full flex-1 flex-col gap-1.5">
      <div className="flex shrink-0 items-center gap-1.5" role="group" aria-label="Zoom controls">
        <Button
          type="button"
          variant="outline"
          size="sm"
          className="size-7 p-0"
          onClick={() => zoomBy(1 / 1.25)}
          aria-label="Zoom out"
        >
          <ZoomOut className="size-3.5" aria-hidden />
        </Button>
        <span
          className="w-14 text-center font-mono text-[11px] text-muted-foreground"
          aria-live="polite"
          aria-label={`Zoom ${Math.round(zoom * 100)} percent of fit size`}
        >
          {Math.round(zoom * 100)}%
        </span>
        <Button
          type="button"
          variant="outline"
          size="sm"
          className="size-7 p-0"
          onClick={() => zoomBy(1.25)}
          aria-label="Zoom in"
        >
          <ZoomIn className="size-3.5" aria-hidden />
        </Button>
        <Button
          type="button"
          variant="ghost"
          size="sm"
          className="h-7 px-2 text-[11px]"
          onClick={() => setZoom(1)}
          aria-label="Reset zoom to fit"
        >
          Fit
        </Button>
        <span className="ml-auto hidden font-mono text-[10px] text-muted-foreground sm:inline">
          scroll = zoom · left-drag = select · right-drag = pan
        </span>
      </div>
      <div
        ref={scrollRef}
        className={cn(
          'nice-scroll flex min-h-0 flex-1 overflow-auto rounded-md border bg-neutral-100 p-2 dark:bg-neutral-900/60',
          panning ? 'cursor-grabbing select-none' : 'cursor-grab',
        )}
        onPointerDown={onPanDown}
        onPointerMove={onPanMove}
        onPointerUp={onPanUp}
        onPointerCancel={onPanUp}
        // right-drag pans — the browser menu must not interrupt the gesture
        onContextMenu={(e) => e.preventDefault()}
      >
        {image}
      </div>
    </div>
  );
});

/** One selectable library prefab row: mini canvas preview + checkbox. Shown in
 *  the import dialog so prefabs can be stamped right after the import. */
const PrefabChip = memo(function PrefabChip({
  prefab,
  checked,
  onToggle,
}: {
  prefab: Prefab;
  checked: boolean;
  onToggle: () => void;
}) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const c = ref.current;
    if (!c) return;
    c.width = prefab.cols * BLOCK_PX;
    c.height = prefab.rows * BLOCK_PX;
    const ctx = c.getContext('2d');
    if (!ctx) return;
    ctx.clearRect(0, 0, c.width, c.height);
    prefab.blocks.forEach((pair: PrefabLayerPair, i: number) => {
      const img = renderBlockImageData(blockLike(pair.bottom, i, pair.top), prefab.palette, { checker: true });
      ctx.putImageData(img, (i % prefab.cols) * BLOCK_PX, Math.floor(i / prefab.cols) * BLOCK_PX);
    });
  }, [prefab]);
  const checkboxId = `stamp-prefab-${prefab.id}`;
  return (
    <label
      htmlFor={checkboxId}
      className={cn(
        'flex cursor-pointer items-center gap-2 rounded-md border p-1.5 transition-colors hover:bg-emerald-500/10',
        checked ? 'border-emerald-500/60 bg-emerald-500/10' : 'border-border/60 bg-background/40',
      )}
    >
      <Checkbox
        id={checkboxId}
        checked={checked}
        onCheckedChange={() => onToggle()}
        className="data-[state=checked]:border-emerald-600 data-[state=checked]:bg-emerald-600 data-[state=checked]:text-white"
        aria-label={`Stamp prefab ${prefab.name} after import`}
      />
      <canvas
        ref={ref}
        role="img"
        aria-label={`Prefab ${prefab.name} preview (${prefab.cols}×${prefab.rows} metatiles)`}
        className="pixelated max-h-10 w-auto shrink-0 rounded-sm border"
        style={{ maxHeight: 40, imageRendering: 'pixelated' }}
      />
      <span className="flex min-w-0 flex-col leading-tight">
        <span className="truncate font-mono text-[11px] font-medium" title={prefab.name}>
          {prefab.name}
        </span>
        <span className="font-mono text-[10px] text-muted-foreground">
          {prefab.cols}×{prefab.rows} · {prefab.cols * prefab.rows} mt
        </span>
      </span>
    </label>
  );
});

export function ImportDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const [reserve, setReserve] = useState(true);
  const [fileName, setFileName] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [decoded, setDecoded] = useState<{ img: ImageData; detected: number | null } | null>(null);
  // NATIVE 16×16 by default — auto-detected resizes misfire on real sheets
  // (a 16px sheet with strong 64px structures scores as "64px grid" and gets
  // silently averaged 4×4-into-1). Detection stays available as an explicit
  // Auto-detect choice in the dropdown.
  const [sizeChoice, setSizeChoice] = useState<string>(String(BLOCK_PX));
  const [method, setMethod] = useState<ResizeMethod>('auto');
  // smart indexing (colour groups)
  const [smartIndexing, setSmartIndexing] = useState(false);
  const [threshold, setThreshold] = useState<number>(DEFAULT_GROUPING_THRESHOLD);
  // empty-metatile cleanup (shared by PNG + ZIP paths, ON by default)
  const [removeEmpty, setRemoveEmpty] = useState(true);
  // prefab capture
  const [sel, setSel] = useState<SelRect | null>(null);
  const [prefabName, setPrefabName] = useState('');
  const [savingPrefab, setSavingPrefab] = useState(false);
  // prefab preview sizing: inline preview steps + full-screen Enlarge mode
  const [previewSize, setPreviewSize] = useState<number>(PREVIEW_SIZES[0]);
  const [enlarged, setEnlarged] = useState(false);
  // stamp-alongside-import: library prefabs selected to be appended after import
  const [stampIds, setStampIds] = useState<ReadonlySet<string>>(new Set());
  const prefabLibrary = usePrefabs((s) => s.prefabs);
  const prefabCount = prefabLibrary.length;

  const zipMode = fileName !== null && isZipName(fileName);

  const reset = () => {
    setFileName(null);
    setBusy(false);
    setDecoded(null);
    setSizeChoice(String(BLOCK_PX));
    setMethod('auto');
    setSmartIndexing(false);
    setThreshold(DEFAULT_GROUPING_THRESHOLD);
    setRemoveEmpty(true);
    setSel(null);
    setPrefabName('');
    setSavingPrefab(false);
    setStampIds(new Set());
    setPreviewSize(PREVIEW_SIZES[0]);
    setEnlarged(false);
  };

  const toggleStamp = (id: string) => {
    setStampIds((prev) => {
      const next = new Set(prev);
      if (next.has(id)) next.delete(id);
      else next.add(id);
      return next;
    });
  };

  /** Shared selection handler for the inline + enlarged <SourceSelector>s
   *  (previously byte-identical inline in both call sites). */
  const handleSelChange = useCallback((next: SelRect | null) => {
    setSel(next);
    if (next) {
      // suggest the next free name once a region is selected
      setPrefabName((n) => (n.trim() ? n : nextPrefabName(usePrefabs.getState().prefabs.length)));
    }
  }, []);

  /** Append every selected prefab to the freshly imported sheet. Returns
   *  { prefabs, metatiles } stamped (0/0 when nothing was selected). */
  const stampSelectedPrefabs = (): { prefabs: number; metatiles: number } => {
    if (stampIds.size === 0) return { prefabs: 0, metatiles: 0 };
    let metatiles = 0;
    let prefabs = 0;
    for (const p of usePrefabs.getState().prefabs) {
      if (!stampIds.has(p.id)) continue;
      metatiles += useStudio.getState().stampPrefab(p);
      prefabs++;
    }
    return { prefabs, metatiles };
  };

  const effectiveSize: number | null = useMemo(() => {
    if (!decoded) return null;
    if (sizeChoice === AUTO) return decoded.detected;
    return Number(sizeChoice);
  }, [decoded, sizeChoice]);

  // resized preview (source cells → 16px cells), padded to whole 16px cells
  const preview = useMemo<PreviewData | null>(() => {
    if (!decoded) return null;
    try {
      let img = decoded.img;
      if (effectiveSize !== null && effectiveSize !== BLOCK_PX) {
        img = resizeCells(img, effectiveSize, BLOCK_PX, method);
      }
      img = padToMultiple(img, BLOCK_PX);
      const gridCell = effectiveSize ?? BLOCK_PX;
      const grid = renderSourceImage(decoded.img);
      return {
        url: imageDataToCanvas(img).toDataURL(),
        w: img.width,
        h: img.height,
        srcGridUrl: grid.url,
        srcGridW: grid.w,
        srcGridH: grid.h,
        srcCell: gridCell,
        srcW: decoded.img.width,
        srcH: decoded.img.height,
      };
    } catch {
      return null;
    }
  }, [decoded, effectiveSize, method]);

  /* ---------- prefab selection lives in <SourceSelector> (inline + Enlarge) ---------- */

  /** Crop the selected source region → resize like the import → quantize on
   *  its own 16-colour palette → slice into 16×16 blocks → save as prefab. */
  const savePrefabFromSelection = () => {
    if (!decoded || !preview || !sel || !fileName || savingPrefab) return;
    const cols = sel.c1 - sel.c0 + 1;
    const rows = sel.r1 - sel.r0 + 1;
    if (cols * rows > 256) {
      toast.error('Prefab too large', {
        description: 'A prefab can span at most 256 metatiles (16×16). Shrink the selection.',
      });
      return;
    }
    const name = (prefabName.trim() || nextPrefabName(usePrefabs.getState().prefabs.length)).replace(/\s+/g, '_');
    setSavingPrefab(true);
    try {
      const cell = preview.srcCell;
      const sx = Math.min(sel.c0 * cell, decoded.img.width - 1);
      const sy = Math.min(sel.r0 * cell, decoded.img.height - 1);
      const sw = Math.min(cols * cell, decoded.img.width - sx);
      const sh = Math.min(rows * cell, decoded.img.height - sy);
      // steps 1–4 (crop → resize → quantize → slice 16×16) live in
      // prefab-capture.ts — logic relocated verbatim
      const { blocks, palette, cols: bcols, rows: brows } = capturePrefabFromImage(
        decoded.img,
        { x: sx, y: sy, w: sw, h: sh },
        cell,
        method,
      );
      // 5) register in the persistent library (dialog stays open for more)
      savePrefab(name, bcols, blocks, palette, fileName);
      toast.success(`Prefab "${name}" saved (${bcols}×${brows} blocks)`, {
        description: `${bcols * brows} metatiles · own 16-colour palette — stamp it from the Prefab library panel.`,
      });
      setSel(null);
      setPrefabName(nextPrefabName(usePrefabs.getState().prefabs.length));
    } catch (err) {
      toast.error('Prefab capture failed', {
        description: errorMessage(err),
      });
    } finally {
      setSavingPrefab(false);
    }
  };

  /* ---------- import flows ---------- */

  const handleFile = async (file: File) => {
    setFileName(file.name);
    setSel(null);
    setPrefabName('');
    if (isZipName(file.name)) {
      // Porymap ZIP project import (round-trip of Export ZIP) — immediate
      setBusy(true);
      try {
        const result = await useStudio
          .getState()
          .importPorymapZip(file.name, await file.arrayBuffer(), { removeEmpty });
        if (!result.ok) {
          throw new Error(result.error ?? 'The ZIP could not be imported.');
        }
        toast.success(`Imported ${result.tiles} tiles · ${result.metatiles} blocks from ZIP`, {
          description: `Imported ${file.name}`,
        });
        if (result.removedEmpty && result.removedEmpty.length > 0) {
          const line = describeCleanup({ removedIds: result.removedEmpty, blocks: [] });
          if (line) toast.info(line);
        }
        const stamped = stampSelectedPrefabs();
        if (stamped.prefabs > 0) {
          toast.info(`Stamped ${stamped.prefabs} prefab${stamped.prefabs === 1 ? '' : 's'} · ${stamped.metatiles} metatiles appended`, {
            description: 'Prefab pixels were re-coloured to the imported sheet palette.',
          });
        }
        onOpenChange(false);
        reset();
      } catch (err) {
        toast.error('Import failed', {
          description: errorMessage(err),
        });
        setBusy(false);
      }
      return;
    }

    // PNG: decode + detect grid first, then wait for the user to confirm
    setBusy(true);
    try {
      const img = await fileToImageData(file);
      const detected = detectTileSize(img);
      setDecoded({ img, detected });
      setSizeChoice(String(BLOCK_PX)); // always start native — resize is opt-in
      setBusy(false);
    } catch (err) {
      toast.error('Import failed', {
        description: errorMessage(err),
      });
      setBusy(false);
      setDecoded(null);
    }
  };

  const confirmImport = () => {
    if (!decoded || !fileName) return;
    void (async () => {
      try {
        const { blocks, sourceTiles, paletteSize, removedEmpty, groups, lossless, hiColorGroups } = await useStudio
          .getState()
          .importImageData(fileName, decoded.img, {
            reserveTransparent: reserve,
            sourceTileSize: effectiveSize,
            method,
            groupThreshold: smartIndexing ? threshold : null,
            removeEmpty,
          });
        toast.success(`${sourceTiles} tiles → ${blocks} blocks`, {
          description: `Imported ${fileName} · palette of ${paletteSize}+1 colors${
            groups > 1 ? ` · ${groups} colour groups` : ''
          }${
            smartIndexing
              ? lossless
                ? hiColorGroups && hiColorGroups > 0
                  ? ` · ${hiColorGroups} hi-colour group${hiColorGroups === 1 ? '' : 's'} kept verbatim — LOSSLESS ✓`
                  : ' · every pixel exact — LOSSLESS ✓'
                : ' · some pixels needed a fallback colour (see grouping dialog)'
              : ''
          }`,
        });
        if (removedEmpty.length > 0) {
          const line = describeCleanup({ removedIds: removedEmpty, blocks: [] });
          if (line) toast.info(line);
        }
        const stamped = stampSelectedPrefabs();
        if (stamped.prefabs > 0) {
          toast.info(`Stamped ${stamped.prefabs} prefab${stamped.prefabs === 1 ? '' : 's'} · ${stamped.metatiles} metatiles appended`, {
            description: 'Prefab pixels were re-coloured to the imported sheet palette.',
          });
        }
        onOpenChange(false);
        reset();
      } catch (err) {
        toast.error('Import failed', {
          description: errorMessage(err),
        });
      }
    })();
  };

  const selCols = sel ? sel.c1 - sel.c0 + 1 : 0;
  const selRows = sel ? sel.r1 - sel.r0 + 1 : 0;

  // enlarged overlay shows the source as large as the viewport allows
  const enlargePx = typeof window !== 'undefined' ? Math.max(384, Math.min(Math.floor(window.innerHeight * 0.78), Math.floor(window.innerWidth * 0.9))) : 640;

  return (
    <>
    <Dialog
      open={open}
      onOpenChange={(o) => {
        onOpenChange(o);
        if (!o) reset();
      }}
    >
      <DialogContent className="nice-scroll max-h-[85vh] overflow-y-auto rounded-lg sm:max-w-lg">
        <motion.div {...FADE_IN} className="flex flex-col gap-4">
          <DialogHeader>
            <DialogTitle>Import tileset</DialogTitle>
            <DialogDescription>
              PNG files are snapped to GBA 15-bit BGR (5 bits per channel). Smart indexing groups
              tiles into EXACT colour palettes — every pixel keeps its precise colour, always.
              Tile grids of other sizes (8, 24, 32…) are resized to 16×16 blocks, fully transparent
              metatiles can be dropped automatically, and regions of the source image can be
              captured as reusable prefabs. Porymap ZIP exports can be re-imported for further
              editing.
            </DialogDescription>
          </DialogHeader>

          {zipMode ? (
            <div className="flex flex-col gap-3">
              <div
                className="rounded-md border border-amber-500/40 bg-amber-500/10 p-3 text-xs leading-relaxed text-amber-700 dark:text-amber-400"
                aria-live="polite"
              >
                <span className="font-semibold">Porymap ZIP:</span> tiles.png + palettes.json +
                metatiles.bin are parsed back into an editable project. A{' '}
                <span className="font-mono">studio_meta.json</span> inside the ZIP (written by
                Export ZIP) restores everything pixel-perfectly.
              </div>
              <div className="flex items-center justify-between gap-2 rounded-md border bg-muted/40 p-3">
                <div className="flex flex-col gap-0.5">
                  <Label htmlFor="import-remove-empty-zip" className="text-sm">
                    Remove empty metatiles
                  </Label>
                  <p className="text-xs text-muted-foreground">
                    Drop metatiles that are fully transparent after import and re-index the rest.
                  </p>
                </div>
                <Switch
                  id="import-remove-empty-zip"
                  checked={removeEmpty}
                  onCheckedChange={setRemoveEmpty}
                  className="data-[state=checked]:bg-emerald-600"
                  aria-label="Remove empty metatiles after ZIP import"
                />
              </div>
              <p className="font-mono text-[10px] text-muted-foreground">
                opts · removeEmpty={String(removeEmpty)}
              </p>
            </div>
          ) : decoded ? (
            <div className="flex flex-col gap-3 rounded-md border bg-muted/40 p-3" aria-live="polite">
              {/* detected grid line */}
              <p className="flex items-center gap-1.5 text-xs">
                <Ruler className="size-3.5 shrink-0 text-emerald-600 dark:text-emerald-400" aria-hidden />
                {decoded.detected !== null ? (
                  <span>
                    Possible <span className="font-mono font-medium">{decoded.detected}×{decoded.detected}</span> source grid —
                    importing at <span className="font-mono font-medium">native 16×16</span>. Pick
                    “Auto-detect” below ONLY if the sheet really uses that grid.
                  </span>
                ) : (
                  <span>
                    Importing at <span className="font-mono font-medium">native 16×16</span> cells
                    (no resize).
                  </span>
                )}
              </p>

              <SizeMethodPicker
                sizeId="import-src-size"
                sizeLabel="Source tile size"
                size={sizeChoice}
                onSizeChange={setSizeChoice}
                autoDetect={{
                  value: AUTO,
                  label: `Auto-detect${decoded.detected !== null ? ` (${decoded.detected}px)` : ' (none found)'}`,
                }}
                currentSuffix=" — no resize"
                methodId="import-method"
                method={method}
                onMethodChange={setMethod}
              />

              <div className="flex items-start gap-3">
                {preview && (
                  <>
                    <div className="flex shrink-0 flex-col items-center gap-1">
                      {/* selectable source preview — drag to capture a prefab */}
                      <SourceSelector
                        preview={preview}
                        sel={sel}
                        onSel={handleSelChange}
                        disabled={savingPrefab}
                        maxPx={previewSize}
                        label="Prefab selection: drag on the source image to select a tile region"
                      />
                      <span className="font-mono text-[10px] text-muted-foreground">
                        source · {preview.srcCell}px grid
                        {sel ? ` · selected ${selCols}×${selRows}` : ' · drag to select prefab'}
                      </span>
                      {/* size stepper + Enlarge */}
                      <div className="flex items-center gap-1" role="group" aria-label="Preview size">
                        {PREVIEW_SIZES.map((px) => (
                          <Button
                            key={px}
                            type="button"
                            variant={previewSize === px ? 'default' : 'outline'}
                            size="sm"
                            className="h-7 px-2 font-mono text-[10px]"
                            onClick={() => setPreviewSize(px)}
                            aria-pressed={previewSize === px}
                            aria-label={`Preview size ${px} pixels`}
                          >
                            {px}px
                          </Button>
                        ))}
                        <Button
                          type="button"
                          variant="outline"
                          size="sm"
                          className="h-7 gap-1 px-2 text-[10px]"
                          onClick={() => setEnlarged(true)}
                          aria-label="Enlarge prefab selection window to full screen"
                          title="Enlarge to full screen — see exactly what you are selecting"
                        >
                          <Maximize2 className="size-3" aria-hidden />
                          Enlarge
                        </Button>
                      </div>
                    </div>
                    <div className="flex shrink-0 flex-col items-center gap-1">
                      <img
                        src={preview.url}
                        alt="Resized import preview"
                        className="pixelated rounded-sm border bg-neutral-100 dark:bg-neutral-900/60"
                        style={{ maxHeight: 192, maxWidth: 192, width: 'auto', height: 'auto' }}
                        draggable={false}
                      />
                      <span className="font-mono text-[10px] text-muted-foreground">
                        {preview.srcW}×{preview.srcH} → {preview.w}×{preview.h}
                      </span>
                    </div>
                  </>
                )}
                <div className="flex min-w-0 flex-1 flex-col gap-3">
                  <div className="flex items-center justify-between gap-2">
                    <div className="flex flex-col gap-0.5">
                      <Label htmlFor="import-reserve" className="text-sm">
                        Reserve index 0
                      </Label>
                      <p className="text-xs text-muted-foreground">Transparent key color slot.</p>
                    </div>
                    <Switch
                      id="import-reserve"
                      checked={reserve}
                      onCheckedChange={setReserve}
                      className="data-[state=checked]:bg-emerald-600"
                      aria-label="Reserve index 0 for transparency"
                    />
                  </div>
                  <p className="text-xs text-muted-foreground">
                    The image is sliced into 16×16 blocks, 8 per sheet row. Blank padding areas
                    become transparent.
                  </p>
                </div>
              </div>

              {/* smart indexing (colour groups) — exact / lossless */}
              <div className="flex flex-col gap-2 border-t pt-3">
                <div className="flex items-center justify-between gap-2">
                  <div className="flex flex-col gap-0.5">
                    <Label htmlFor="import-smart" className="text-sm">
                      Exact colour-group indexing (lossless)
                    </Label>
                    <p className="text-[11px] text-muted-foreground">
                      Every pixel keeps its exact colour — metatiles that need more than 15 colours
                      get their own verbatim hi-colour palette.
                    </p>
                  </div>
                  <Switch
                    id="import-smart"
                    checked={smartIndexing}
                    onCheckedChange={setSmartIndexing}
                    className="data-[state=checked]:bg-emerald-600"
                    aria-label="Smart indexing: group tiles into palettes"
                  />
                </div>
                {smartIndexing && (
                  <div className="flex flex-col gap-1.5">
                    <div className="flex items-center justify-between">
                      <Label htmlFor="import-threshold" className="text-xs text-muted-foreground">
                        Merge preference (ΔE00)
                      </Label>
                      <span className="font-mono text-xs text-emerald-700 dark:text-emerald-400">
                        {threshold}
                      </span>
                    </div>
                    <Slider
                      id="import-threshold"
                      min={2}
                      max={40}
                      step={1}
                      value={[threshold]}
                      onValueChange={(v) => setThreshold(v[0] ?? DEFAULT_GROUPING_THRESHOLD)}
                      aria-label="Colour grouping ΔE00 threshold"
                    />
                    <p className="text-[11px] leading-relaxed text-muted-foreground">
                      Ranks which colour groups merge first. Groups only ever merge when their
                      combined colours still fit one palette — this setting can NOT introduce
                      colour loss.
                    </p>
                  </div>
                )}
              </div>

              {/* empty-metatile cleanup */}
              <div className="flex items-center justify-between gap-2 border-t pt-3">
                <div className="flex flex-col gap-0.5">
                  <Label htmlFor="import-remove-empty" className="text-sm">
                    Remove empty metatiles
                  </Label>
                  <p className="text-[11px] text-muted-foreground">
                    Drop metatiles that are fully transparent after import and re-index the rest.
                  </p>
                </div>
                <Switch
                  id="import-remove-empty"
                  checked={removeEmpty}
                  onCheckedChange={setRemoveEmpty}
                  className="data-[state=checked]:bg-emerald-600"
                  aria-label="Remove empty metatiles after import"
                />
              </div>

              {/* effective options being sent */}
              <p className="font-mono text-[10px] leading-relaxed text-muted-foreground">
                opts · groupThreshold={smartIndexing ? threshold : 'null'} ·
                removeEmpty={String(removeEmpty)} · reserveTransparent={String(reserve)} ·
                sourceTileSize={effectiveSize ?? 'auto'} · method={method}
              </p>

              {/* pre-import prefab capture */}
              {preview && (
                <div className="flex flex-col gap-2 rounded-md border border-emerald-500/30 bg-emerald-500/5 p-3">
                  <div className="flex items-center gap-2">
                    <Crop className="size-3.5 shrink-0 text-emerald-600 dark:text-emerald-400" aria-hidden />
                    <h4 className="text-xs font-semibold">Capture prefabs</h4>
                    <Badge variant="secondary" className="ml-auto font-mono text-[10px]">
                      {prefabCount} in library
                    </Badge>
                  </div>
                  <p className="text-[11px] leading-relaxed text-muted-foreground">
                    Drag on the source image to select tiles, then save the region as a reusable
                    prefab with its own 16-colour palette. Saved prefabs live in the Prefab library
                    panel — stamp them into any sheet.
                  </p>
                  {sel && (
                    <>
                      <div className="flex items-end gap-2">
                        <div className="flex min-w-0 flex-1 flex-col gap-1">
                          <Label htmlFor="prefab-name">Prefab name</Label>
                          <Input
                            id="prefab-name"
                            value={prefabName}
                            onChange={(e) => setPrefabName(e.target.value)}
                            onKeyDown={(e) => {
                              if (e.key === 'Enter') savePrefabFromSelection();
                            }}
                            placeholder={`prefab_${prefabCount + 1}`}
                            className="h-8 font-mono text-xs"
                            aria-label="Prefab name"
                            spellCheck={false}
                          />
                        </div>
                        <Button
                          onClick={savePrefabFromSelection}
                          disabled={savingPrefab}
                          className="h-8 gap-1.5 bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                          aria-label={`Save selected ${selCols}×${selRows} region as prefab`}
                        >
                          {savingPrefab && <Loader2 className="size-3.5 animate-spin" aria-hidden />}
                          Save prefab
                        </Button>
                      </div>
                      <p className="font-mono text-[10px] text-muted-foreground" aria-live="polite">
                        selection {selCols}×{selRows} source cells → {selCols}×{selRows} metatiles
                        (16×16)
                      </p>
                    </>
                  )}
                </div>
              )}
            </div>
          ) : (
            <div className="flex flex-col gap-3">
              <div className="flex items-center justify-between gap-3 rounded-md border bg-muted/40 p-3">
                <div className="flex flex-col gap-0.5">
                  <Label htmlFor="import-reserve-default" className="text-sm">
                    Reserve index 0 for transparency
                  </Label>
                  <p className="text-xs text-muted-foreground">
                    Keeps slot 0 as the transparent key color.
                  </p>
                </div>
                <Switch
                  id="import-reserve-default"
                  checked={reserve}
                  onCheckedChange={setReserve}
                  className="data-[state=checked]:bg-emerald-600"
                  aria-label="Reserve index 0 for transparency"
                />
              </div>
              <div className="flex items-center justify-between gap-3 rounded-md border bg-muted/40 p-3">
                <div className="flex flex-col gap-0.5">
                  <Label htmlFor="import-remove-empty-default" className="text-sm">
                    Remove empty metatiles
                  </Label>
                  <p className="text-xs text-muted-foreground">
                    Drop metatiles that are fully transparent after import and re-index the rest.
                  </p>
                </div>
                <Switch
                  id="import-remove-empty-default"
                  checked={removeEmpty}
                  onCheckedChange={setRemoveEmpty}
                  className="data-[state=checked]:bg-emerald-600"
                  aria-label="Remove empty metatiles after import"
                />
              </div>
            </div>
          )}

          {/* stamp-alongside-import: pick saved prefabs to append right after the import */}
          {prefabLibrary.length > 0 && (
            <div className="flex flex-col gap-2 rounded-md border border-emerald-500/30 bg-emerald-500/5 p-3">
              <div className="flex items-center gap-2">
                <Blocks className="size-3.5 shrink-0 text-emerald-600 dark:text-emerald-400" aria-hidden />
                <h4 className="text-xs font-semibold">Stamp prefabs after import</h4>
                <Badge
                  variant="secondary"
                  className="ml-auto font-mono text-[10px]"
                  aria-live="polite"
                >
                  {stampIds.size}/{prefabLibrary.length} selected
                </Badge>
                {stampIds.size > 0 && (
                  <Button
                    variant="ghost"
                    size="sm"
                    className="h-6 px-2 text-[11px] text-muted-foreground hover:text-foreground"
                    onClick={() => setStampIds(new Set())}
                    aria-label="Clear prefab stamp selection"
                  >
                    Clear
                  </Button>
                )}
              </div>
              <p className="text-[11px] leading-relaxed text-muted-foreground">
                Selected prefabs are re-coloured to the imported sheet&apos;s palette and appended
                as new metatiles as soon as the import finishes — one action, ready-to-map sheet.
              </p>
              <div
                className="nice-scroll grid max-h-40 gap-1.5 overflow-y-auto pr-0.5 sm:grid-cols-2"
                role="group"
                aria-label="Prefab stamp selection"
              >
                {prefabLibrary.map((p) => (
                  <PrefabChip
                    key={p.id}
                    prefab={p}
                    checked={stampIds.has(p.id)}
                    onToggle={() => toggleStamp(p.id)}
                  />
                ))}
              </div>
              {stampIds.size > 0 && (
                <p className="font-mono text-[10px] text-emerald-700 dark:text-emerald-400" aria-live="polite">
                  {prefabLibrary
                    .filter((p) => stampIds.has(p.id))
                    .reduce((sum, p) => sum + p.cols * p.rows, 0)}{' '}
                  metatiles will be appended
                </p>
              )}
            </div>
          )}

          <div className="flex flex-col gap-2">
            <Label htmlFor="import-file">PNG or ZIP file</Label>
            <Input
              id="import-file"
              type="file"
              accept="image/*,.zip,application/zip,application/x-zip-compressed"
              disabled={busy}
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) void handleFile(f);
              }}
              aria-label="PNG or ZIP file to import"
              className="file:mr-2 file:rounded-sm file:border-0 file:bg-secondary file:px-2 file:py-0.5 file:text-xs file:font-medium file:text-secondary-foreground cursor-pointer"
            />
            {fileName && (
              <p
                className="flex items-center gap-1.5 truncate font-mono text-xs text-muted-foreground"
                aria-live="polite"
              >
                {busy && <Loader2 className="size-3.5 shrink-0 animate-spin" aria-hidden />}
                <span className="truncate">{fileName}</span>
              </p>
            )}
          </div>

          <DialogFooter className="items-center gap-2 sm:justify-between">
            <p className="text-xs text-muted-foreground">
              Importing replaces the current tilesheet.
            </p>
            <div className="flex gap-2">
              <Button variant="outline" onClick={() => onOpenChange(false)} disabled={busy}>
                Cancel
              </Button>
              {decoded && (
                <Button
                  onClick={confirmImport}
                  className="bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                  aria-label="Import PNG as 16×16 blocks"
                >
                  Import
                </Button>
              )}
            </div>
          </DialogFooter>
        </motion.div>
      </DialogContent>
    </Dialog>

    {/* ---- full-screen Enlarge: see exactly what you are selecting ---- */}
    <Dialog open={open && enlarged} onOpenChange={setEnlarged}>
      <DialogContent className="flex h-[100dvh] max-h-none w-screen max-w-none flex-col gap-3 rounded-none border-0 p-4 sm:max-w-none">
        <DialogHeader className="shrink-0">
          <DialogTitle className="flex items-center gap-2 text-base">
            <Crop className="size-4 text-emerald-600 dark:text-emerald-400" aria-hidden />
            Enlarged prefab selection
            {sel && (
              <Badge variant="secondary" className="ml-2 font-mono text-[10px]" aria-live="polite">
                selected {selCols}×{selRows}
              </Badge>
            )}
          </DialogTitle>
          <DialogDescription>
            Left-drag on the enlarged source to select {preview?.srcCell ?? 16}px tiles — scroll to
            zoom in and out, hold the RIGHT mouse button to drag-pan the view, and the selection
            syncs with the dialog behind you.
          </DialogDescription>
        </DialogHeader>
        {preview && (
          <SourceSelector
            preview={preview}
            sel={sel}
            onSel={handleSelChange}
            disabled={savingPrefab}
            maxPx={enlargePx}
            scrollZoom
            label="Enlarged prefab selection: drag to select a tile region"
          />
        )}
        <div className="flex shrink-0 flex-col gap-2">
          {sel && (
            <div className="flex items-end gap-2">
              <div className="flex min-w-0 flex-1 flex-col gap-1">
                <Label htmlFor="prefab-name-enlarged">Prefab name</Label>
                <Input
                  id="prefab-name-enlarged"
                  value={prefabName}
                  onChange={(e) => setPrefabName(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter') {
                      savePrefabFromSelection();
                      setEnlarged(false);
                    }
                  }}
                  placeholder={`prefab_${prefabCount + 1}`}
                  className="h-9 font-mono text-xs"
                  aria-label="Prefab name"
                  spellCheck={false}
                />
              </div>
              <Button
                onClick={() => {
                  savePrefabFromSelection();
                  setEnlarged(false);
                }}
                disabled={savingPrefab}
                className="h-9 gap-1.5 bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                aria-label={`Save selected ${selCols}×${selRows} region as prefab`}
              >
                {savingPrefab && <Loader2 className="size-3.5 animate-spin" aria-hidden />}
                Save prefab
              </Button>
            </div>
          )}
          <div className="flex justify-end gap-2">
            <Button variant="outline" className="h-9" onClick={() => setEnlarged(false)} aria-label="Close enlarged selection">
              Done
            </Button>
          </div>
        </div>
      </DialogContent>
    </Dialog>
    </>
  );
}
