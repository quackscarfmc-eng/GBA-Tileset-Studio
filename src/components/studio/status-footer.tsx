'use client';

// Sticky footer strip: live stats, keyboard cheat-sheet, export badge.
import { AppWindow, HardDriveDownload, Layers } from 'lucide-react';
import { Badge } from '@/components/ui/badge';
import { Kbd } from '@/components/studio/widgets';
import { useStudio } from '@/store/studio';
import { BLOCK_PX } from '@/lib/gba/types';

const SHORTCUTS: Array<[string, string]> = [
  ['C', 'copy'],
  ['V', 'paste'],
  ['X', 'cut'],
  ['Del', 'delete MTs'],
  ['⇧Del', 'clear px'],
  ['Ctrl+Z', 'undo'],
  ['Ctrl+Y', 'redo'],
  ['Ctrl+S', 'save project'],
  ['+/−', 'zoom'],
  ['B/E/I/F', 'tools'],
  ['T', 'bottom/top'],
];

export function StatusFooter() {
  const sheet = useStudio((s) => s.sheet);
  const zoom = useStudio((s) => s.zoom);
  const tool = useStudio((s) => s.tool);
  const activeLayer = useStudio((s) => s.activeLayer);
  const groups = sheet?.groups?.length ?? 0;
  // Desktop shell detection — the Electron preload exposes `window.gbaDesktop`
  // (contextIsolation-safe); the value is simply absent in ordinary browsers.
  const isDesktop = typeof window !== 'undefined' && 'gbaDesktop' in window;

  return (
    <footer className="mt-auto border-t bg-background/95 px-4 pb-[env(safe-area-inset-bottom)] text-xs backdrop-blur supports-[backdrop-filter]:bg-background/80">
      <div className="mx-auto flex h-10 w-full max-w-[1600px] items-center gap-3 overflow-hidden">
        {/* stats */}
        <div className="flex shrink-0 items-center gap-1.5">
          <Badge variant="outline" className="font-mono text-[10px]" title="16×16 blocks (metatiles)">
            b {sheet?.blocks.length ?? 0}
          </Badge>
          <Badge
            variant="outline"
            className="hidden font-mono text-[10px] sm:inline-flex"
            title="Sheet pixel size"
          >
            {sheet ? `${sheet.columns * BLOCK_PX}×${sheet.rows * BLOCK_PX}px` : '—'}
          </Badge>
          <Badge variant="secondary" className="font-mono text-[10px]" title="Zoom">
            {zoom}×
          </Badge>
          {groups > 0 && (
            <Badge
              variant="outline"
              className="hidden font-mono text-[10px] text-emerald-700 sm:inline-flex dark:text-emerald-400 border-emerald-500/40 bg-emerald-500/10"
              title={`Exact colour groups (lossless multi-palette mode)${(sheet?.groups ?? []).some((g) => g.palette.length > 16) ? ' · includes hi-colour groups kept verbatim' : ''}`}
            >
              <Layers className="mr-0.5 size-3" aria-hidden />
              {groups} grp
            </Badge>
          )}
          <Badge
            className="border-emerald-500/40 bg-emerald-500/10 text-[10px] text-emerald-700 dark:text-emerald-400"
            title="Active tool"
          >
            {tool}
          </Badge>
          <Badge
            className={
              activeLayer === 'bottom'
                ? 'border-emerald-500/40 bg-emerald-500/10 text-[10px] text-emerald-700 dark:text-emerald-400'
                : 'border-amber-500/40 bg-amber-500/15 text-[10px] text-amber-700 dark:text-amber-400'
            }
            title={`Active layer: ${activeLayer}`}
          >
            {activeLayer === 'bottom' ? 'B' : 'T'}
          </Badge>
        </div>

        {/* shortcuts */}
        <div
          className="hidden min-w-0 items-center gap-2.5 overflow-hidden text-nowrap text-[10px] text-muted-foreground md:flex"
          aria-label="Keyboard shortcuts"
        >
          {SHORTCUTS.map(([k, action]) => (
            <span key={k} className="flex shrink-0 items-center gap-1">
              <Kbd wide={false}>{k}</Kbd>
              {action}
            </span>
          ))}
        </div>

        {/* right badges */}
        <div className="ml-auto flex shrink-0 items-center gap-1.5">
          {isDesktop && (
            <Badge
              variant="outline"
              className="hidden gap-1 text-[10px] text-muted-foreground sm:inline-flex"
              title="Running as the GBA Tileset Studio desktop app"
            >
              <AppWindow className="size-3" aria-hidden />
              Desktop
            </Badge>
          )}
          <Badge variant="outline" className="hidden gap-1 text-[10px] text-muted-foreground sm:inline-flex">
            <HardDriveDownload className="size-3" aria-hidden />
            Porymap-compatible ZIP
          </Badge>
        </div>
      </div>
    </footer>
  );
}
