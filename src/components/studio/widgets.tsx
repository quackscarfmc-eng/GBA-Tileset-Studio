'use client';

// Shared UI atoms for the studio components (Task 9-c structural refactor).
// Consolidated 1:1 from local copies in metatile-pane / tilesheet-editor /
// header / prefab-panel / tile-pixel-editor / status-footer / palette-swatch /
// import-dialog / rescale-dialog / grouping-dialog / project-menu / page —
// every exported atom renders byte-identical output at each former site.
import { Button } from '@/components/ui/button';
import { Label } from '@/components/ui/label';
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select';
import { ToggleGroup, ToggleGroupItem } from '@/components/ui/toggle-group';
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip';
import { BLOCK_PX } from '@/lib/gba/types';
import { RESIZE_CANDIDATES, type ResizeMethod } from '@/lib/gba/rescale';
import { cn } from '@/lib/utils';

/* ---------- tooltip icon button ---------- */

/**
 * The one tooltip-wrapped ghost icon button — union of the four former local
 * copies (metatile-pane, tilesheet-editor, header, prefab-panel).
 *
 * The SIZE classes are supplied by each call site via `className` so every
 * site keeps its exact original metrics ('h-9 w-9 lg:h-10 lg:w-10' for the
 * header/pane standard, 'h-7 w-7' for compact prefab rows). `className` is
 * merged FIRST so the destructive/active tints keep their exact position in
 * the original class strings.
 */
export function IconBtn({
  label,
  onClick,
  disabled,
  children,
  destructive,
  active,
  tooltip,
  className,
}: {
  label: string;
  onClick: () => void;
  disabled?: boolean;
  children: React.ReactNode;
  destructive?: boolean;
  active?: boolean;
  /** Overrides the tooltip text (defaults to the aria-label). */
  tooltip?: string;
  /** Exact size classes for this call site (e.g. 'h-9 w-9 lg:h-10 lg:w-10'). */
  className?: string;
}) {
  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <Button
          variant="ghost"
          size="icon"
          aria-label={label}
          aria-pressed={active}
          disabled={disabled}
          onClick={onClick}
          className={cn(
            className,
            destructive && 'text-destructive hover:text-destructive',
            active && 'bg-emerald-500/10 text-emerald-600 dark:text-emerald-400',
          )}
        >
          {children}
        </Button>
      </TooltipTrigger>
      <TooltipContent side="bottom">{tooltip ?? label}</TooltipContent>
    </Tooltip>
  );
}

/* ---------- section heading ---------- */

export function SectionTitle({ children }: { children: React.ReactNode }) {
  return (
    <h3 className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
      {children}
    </h3>
  );
}

/* ---------- keyboard key chip ---------- */

/**
 * Inline keyboard key chip. `wide` (default) is the pixel-editor variant with
 * min-w-4 + justify-center; the status footer's compact cheat-sheet keeps its
 * exact original metrics via wide={false} (single-char keys would otherwise
 * widen by 2px).
 */
export function Kbd({ children, wide = true }: { children: React.ReactNode; wide?: boolean }) {
  return (
    <kbd
      className={
        wide
          ? 'inline-flex h-4 min-w-4 select-none items-center justify-center rounded border bg-muted px-1 font-mono text-[10px] font-medium text-muted-foreground'
          : 'inline-flex h-4 select-none items-center rounded border bg-muted px-1 font-mono text-[10px] font-medium text-muted-foreground'
      }
    >
      {children}
    </kbd>
  );
}

/* ---------- checkerboard for the transparent slot ---------- */

export const CHECKER_CSS =
  'conic-gradient(rgba(0,0,0,0.30) 25%, transparent 0 50%, rgba(0,0,0,0.30) 0 75%, transparent 0)';

/* ---------- shared motion intro ---------- */

export const FADE_IN = {
  initial: { opacity: 0, y: 8 },
  animate: { opacity: 1, y: 0 },
  transition: { duration: 0.18, ease: 'easeOut' as const },
};

/* ---------- misc helpers ---------- */

/** Normalize an unknown caught value into a toast description string. */
export function errorMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/** True when a keyboard event's target is a text-entry element (INPUT,
 *  TEXTAREA, SELECT or contentEditable) — global shortcuts must not fire
 *  while the user is typing. */
export function isTextEntryTarget(t: EventTarget | null): boolean {
  const el = t as HTMLElement | null;
  return (
    !!el &&
    (el.tagName === 'INPUT' ||
      el.tagName === 'TEXTAREA' ||
      el.tagName === 'SELECT' ||
      el.isContentEditable)
  );
}

/** Suggested name for the next captured prefab — `prefab_<n>` (1-based). */
export function nextPrefabName(count: number): string {
  return `prefab_${count + 1}`;
}

/* ---------- colour-group chip palette ---------- */

/** Stable chip colour per group index (no indigo/blue — emerald/amber theme). */
export const GROUP_CHIP_COLORS: string[] = [
  '#10b981', // emerald-500
  '#f59e0b', // amber-500
  '#f43f5e', // rose-500
  '#06b6d4', // cyan-500
  '#f97316', // orange-500
  '#14b8a6', // teal-500
  '#d946ef', // fuchsia-500
  '#84cc16', // lime-500
  '#047857', // emerald-700
  '#b45309', // amber-700
  '#be123c', // rose-700
  '#155e75', // cyan-800
  '#c2410c', // orange-700
  '#0f766e', // teal-700
  '#86198f', // fuchsia-800
  '#4d7c0f', // lime-700
];

/** Chip colour for group `index` (wraps around the 16-entry palette). */
export function groupChipColor(index: number): string {
  const n = GROUP_CHIP_COLORS.length;
  return GROUP_CHIP_COLORS[((index % n) + n) % n] ?? GROUP_CHIP_COLORS[0] ?? '#10b981';
}

/* ---------- source-size + resample picker (Import / Rescale dialogs) ---------- */

export const METHOD_HINTS: Record<ResizeMethod, string> = {
  auto: 'Auto: smooth area-average when downscaling, crisp nearest otherwise.',
  area: 'Smooth: box-average per cell — lossless on clean pixel art.',
  nearest: 'Crisp: nearest neighbor — best for upscaling sharp pixels.',
};

/**
 * The duplicated "source tile size" Select + Auto/Smooth/Crisp ToggleGroup row
 * (plus its hint line), shared by the Import and Rescale dialogs. Ids, labels
 * and the optional Auto-detect entry are passed in so each dialog keeps its
 * exact markup and accessibility labels.
 */
export function SizeMethodPicker({
  sizeId,
  sizeLabel,
  size,
  onSizeChange,
  autoDetect,
  currentSuffix,
  methodId,
  method,
  onMethodChange,
}: {
  /** id shared by the size <Label htmlFor> and <SelectTrigger id>. */
  sizeId: string;
  sizeLabel: string;
  size: string;
  onSizeChange: (v: string) => void;
  /** Import-only Auto-detect entry rendered above the size candidates. */
  autoDetect?: { value: string; label: string };
  /** Suffix after the current-model size (' — no resize' / ' — current model'). */
  currentSuffix: string;
  /** id shared by the resample <Label htmlFor> and <ToggleGroupItem> group. */
  methodId: string;
  method: ResizeMethod;
  onMethodChange: (m: ResizeMethod) => void;
}) {
  return (
    <>
      <div className="flex items-end gap-3">
        <div className="flex min-w-0 flex-1 flex-col gap-1.5">
          <Label htmlFor={sizeId}>{sizeLabel}</Label>
          <Select value={size} onValueChange={onSizeChange}>
            <SelectTrigger id={sizeId} aria-label="Source tile size" className="h-9 w-full text-xs">
              <SelectValue />
            </SelectTrigger>
            <SelectContent className="nice-scroll">
              {autoDetect && (
                <SelectItem value={autoDetect.value} className="text-xs">
                  {autoDetect.label}
                </SelectItem>
              )}
              {RESIZE_CANDIDATES.map((n) => (
                <SelectItem key={n} value={String(n)} className="text-xs">
                  {n} × {n} px{n === BLOCK_PX ? currentSuffix : ''}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        <div className="flex flex-col gap-1.5">
          <Label htmlFor={methodId}>Resample</Label>
          <ToggleGroup
            type="single"
            variant="outline"
            value={method}
            onValueChange={(v) => v && onMethodChange(v as ResizeMethod)}
            aria-label="Resample method"
          >
            <ToggleGroupItem value="auto" aria-label="Auto method" className="h-9 px-2.5 text-xs">
              Auto
            </ToggleGroupItem>
            <ToggleGroupItem value="area" aria-label="Smooth (area) method" className="h-9 px-2.5 text-xs">
              Smooth
            </ToggleGroupItem>
            <ToggleGroupItem value="nearest" aria-label="Crisp (nearest) method" className="h-9 px-2.5 text-xs">
              Crisp
            </ToggleGroupItem>
          </ToggleGroup>
        </div>
      </div>
      <p className="text-[11px] text-muted-foreground">{METHOD_HINTS[method]}</p>
    </>
  );
}
