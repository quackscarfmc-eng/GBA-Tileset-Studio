'use client';

// Sticky app header: brand, project name, history, import/rescale/export
// dialogs, demo loader, theme toggle, PWA install button.
import { useState, useSyncExternalStore } from 'react';
import { useTheme } from 'next-themes';
import { motion } from 'framer-motion';
import {
  Download,
  Loader2,
  Moon,
  Palette,
  Redo2,
  RotateCcw,
  Ruler,
  Sparkles,
  Sun,
  Undo2,
  Upload,
} from 'lucide-react';
import { toast } from 'sonner';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Separator } from '@/components/ui/separator';
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip';
import { ImportDialog } from '@/components/studio/import-dialog';
import { RescaleDialog } from '@/components/studio/rescale-dialog';
import { GroupingDialog } from '@/components/studio/grouping-dialog';
import { ProjectMenuButton, ProjectSaveShortcut } from '@/components/studio/project-menu';
import { FADE_IN, IconBtn, errorMessage } from '@/components/studio/widgets';
import { PwaButton } from './pwa-button';
import { useStudio } from '@/store/studio';
import { usePrefabs } from '@/store/prefabs';
import {
  buildPorymapZip,
  exportStats,
  sanitizeTilesetName,
  MAX_METATILES_PER_SEGMENT,
} from '@/lib/gba/export';
import { downloadBlob } from '@/lib/gba/image';
import { Switch } from '@/components/ui/switch';

/* 2x2 pixel motif: emerald-500 / emerald-700 / amber-500 / neutral-800 */
function LogoMark() {
  return (
    <svg
      width="24"
      height="24"
      viewBox="0 0 24 24"
      aria-hidden
      className="shrink-0 rounded-[4px] shadow-sm"
    >
      <rect x="0" y="0" width="11" height="11" rx="1.5" fill="#10b981" />
      <rect x="13" y="0" width="11" height="11" rx="1.5" fill="#047857" />
      <rect x="0" y="13" width="11" height="11" rx="1.5" fill="#f59e0b" />
      <rect x="13" y="13" width="11" height="11" rx="1.5" fill="#262626" />
    </svg>
  );
}

const emptySubscribe = () => () => {};

/** Hydration guard without setState-in-effect. */
function useMounted() {
  return useSyncExternalStore(
    emptySubscribe,
    () => true,
    () => false,
  );
}

function ThemeToggle() {
  const { resolvedTheme, setTheme } = useTheme();
  const mounted = useMounted();
  const dark = resolvedTheme === 'dark';
  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <Button
          variant="ghost"
          size="icon"
          aria-label={mounted ? `Switch to ${dark ? 'light' : 'dark'} theme` : 'Toggle theme'}
          onClick={() => setTheme(dark ? 'light' : 'dark')}
          className="h-9 w-9 lg:h-10 lg:w-10"
        >
          {mounted && dark ? <Sun className="size-4" /> : <Moon className="size-4" />}
        </Button>
      </TooltipTrigger>
      <TooltipContent side="bottom">Toggle theme</TooltipContent>
    </Tooltip>
  );
}

export function Header() {
  const name = useStudio((s) => s.name);
  const sheet = useStudio((s) => s.sheet);
  const past = useStudio((s) => s.past);
  const future = useStudio((s) => s.future);

  const [importOpen, setImportOpen] = useState(false);
  const [rescaleOpen, setRescaleOpen] = useState(false);
  const [groupingOpen, setGroupingOpen] = useState(false);
  const [exportOpen, setExportOpen] = useState(false);
  const [exportName, setExportName] = useState('');
  const [exporting, setExporting] = useState(false);
  const [groupSplit, setGroupSplit] = useState(false);
  const hasGroups = (sheet?.groups?.length ?? 0) > 0;

  const canExport = !!sheet && sheet.blocks.length > 0;

  const openExport = () => {
    setExportName(sanitizeTilesetName(name));
    setGroupSplit(false);
    setExportOpen(true);
  };

  const doExport = async () => {
    if (!sheet) return;
    setExporting(true);
    try {
      const { blob, fileName, segments, groups, warnings, lossless } = await buildPorymapZip(exportName, sheet, {
        groupSplit,
        prefabs: usePrefabs.getState().prefabs,
      });
      downloadBlob(blob, fileName);
      const detail = groups
        ? `Split into ${groups} colour-group tilesets — drop each groups/ folder into your pokeemerald tilesets.`
        : sheet.blocks.length > MAX_METATILES_PER_SEGMENT
          ? `Split into ${segments} segments — drop each segments/ folder into your pokeemerald tilesets.`
          : 'Drop the files into your pokeemerald tileset folder.';
      if (warnings.length > 0) {
        toast.warning(`Exported ${fileName} — with colour decisions`, {
          description: `${detail} ${lossless ? '' : 'The GBA 16-palette format forced explicit colour mappings:'} ${warnings[0] ?? ''}${warnings.length > 1 ? ` (+${warnings.length - 1} more — see the ZIP README.)` : ''}`,
          duration: 12000,
        });
      } else {
        toast.success(`Exported ${fileName}`, {
          description: lossless ? `${detail} Every colour exported bit-exact.` : detail,
        });
      }
      setExportOpen(false);
    } catch (err) {
      toast.error('Export failed', {
        description: errorMessage(err),
      });
    } finally {
      setExporting(false);
    }
  };

  return (
    <header className="sticky top-0 z-40 border-b bg-background/80 backdrop-blur supports-[backdrop-filter]:bg-background/70">
      <div className="mx-auto flex min-h-14 w-full max-w-[1600px] flex-wrap items-center gap-1.5 px-2 py-1 sm:px-4 sm:gap-3 sm:py-0">
        {/* brand */}
        <div className="flex items-center gap-2">
          <LogoMark />
          <span className="hidden font-bold tracking-tight sm:inline">GBA Tileset Studio</span>
          <Badge className="border-amber-500/40 bg-amber-500/10 text-amber-700 dark:text-amber-400">
            beta
          </Badge>
        </div>

        {/* project name */}
        <Input
          value={name}
          onChange={(e) => useStudio.getState().setName(e.target.value)}
          className="h-9 w-28 font-mono text-xs sm:w-44"
          aria-label="Tileset name"
          spellCheck={false}
        />

        <div className="ml-auto flex flex-wrap items-center gap-1 sm:gap-1.5">
          <IconBtn
            label="Undo (Ctrl+Z)"
            className="h-9 w-9 lg:h-10 lg:w-10"
            disabled={past.length === 0}
            onClick={() => useStudio.getState().undo()}
          >
            <Undo2 className="size-4" />
          </IconBtn>
          <IconBtn
            label="Redo (Ctrl+Y)"
            className="h-9 w-9 lg:h-10 lg:w-10"
            disabled={future.length === 0}
            onClick={() => useStudio.getState().redo()}
          >
            <Redo2 className="size-4" />
          </IconBtn>
          <Separator orientation="vertical" className="mx-1 hidden h-6 sm:block" />

          <Button
            variant="outline"
            size="sm"
            className="h-9"
            onClick={() => setImportOpen(true)}
            aria-label="Import PNG or ZIP"
          >
            <Upload className="size-4" />
            <span className="hidden sm:inline">Import</span>
          </Button>

          <Tooltip>
            <TooltipTrigger asChild>
              <Button
                variant="outline"
                size="sm"
                className="h-9"
                onClick={() => setRescaleOpen(true)}
                disabled={!sheet}
                aria-label="Resize tileset"
              >
                <Ruler className="size-4" />
                <span className="hidden sm:inline">Resize</span>
              </Button>
            </TooltipTrigger>
            <TooltipContent side="bottom">Resize tileset to 16×16 blocks</TooltipContent>
          </Tooltip>

          <Tooltip>
            <TooltipTrigger asChild>
              <Button
                variant="outline"
                size="sm"
                className="h-9"
                onClick={() => setGroupingOpen(true)}
                disabled={!sheet}
                aria-label="Smart colour grouping"
              >
                <Palette className="size-4" />
                <span className="hidden sm:inline">Groups</span>
                {hasGroups && (
                  <Badge
                    variant="outline"
                    className="ml-1 hidden font-mono text-[10px] lg:inline-flex"
                    title="Colour groups active"
                  >
                    {sheet?.groups?.length}
                  </Badge>
                )}
              </Button>
            </TooltipTrigger>
            <TooltipContent side="bottom">Smart colour grouping (up to 16 palettes)</TooltipContent>
          </Tooltip>

          <Dialog open={exportOpen} onOpenChange={setExportOpen}>
            <Button
              size="sm"
              className="h-9 bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
              onClick={openExport}
              disabled={!sheet}
              aria-label="Export Porymap ZIP"
            >
              <Download className="size-4" />
              <span className="hidden sm:inline">Export ZIP</span>
            </Button>
            <DialogContent className="rounded-lg sm:max-w-md">
              <motion.div {...FADE_IN} className="flex flex-col gap-4">
                <DialogHeader>
                  <DialogTitle>Export Porymap tileset</DialogTitle>
                  <DialogDescription>
                    Builds a ZIP with tiles.png, palettes, metatiles.bin,
                    metatile_attributes.bin, labels and README — ready for pokeemerald.
                  </DialogDescription>
                </DialogHeader>

                <div className="grid gap-2">
                  <Label htmlFor="export-name">Tileset name</Label>
                  <Input
                    id="export-name"
                    value={exportName}
                    onChange={(e) => setExportName(e.target.value)}
                    className="h-9 font-mono text-xs"
                    aria-label="Export tileset name"
                    spellCheck={false}
                  />
                </div>

                {sheet && sheet.blocks.length > MAX_METATILES_PER_SEGMENT && (
                  <div
                    className="rounded-md border border-amber-500/40 bg-amber-500/10 p-3 text-xs leading-relaxed text-amber-700 dark:text-amber-400"
                    role="status"
                  >
                    <span className="font-semibold">Segmented export:</span> pokeemerald caps a
                    tileset at {MAX_METATILES_PER_SEGMENT} metatiles, so your{' '}
                    {sheet.blocks.length} metatiles are split into self-contained tileset folders
                    under <span className="font-mono">segments/</span> in the ZIP. Re-importing
                    the ZIP keeps everything as one project via{' '}
                    <span className="font-mono">studio_meta.json</span>.
                  </div>
                )}

                {sheet && hasGroups && (
                  <div className="flex items-center justify-between gap-2 rounded-md border bg-muted/40 p-3">
                    <div className="flex flex-col gap-0.5">
                      <Label htmlFor="export-group-split" className="text-sm">
                        Export colour groups as separate tilesets
                      </Label>
                      <p className="text-xs text-muted-foreground">
                        One self-contained, palette-optimised tileset folder per group under{' '}
                        <span className="font-mono">groups/</span> (metatile ids re-based).
                      </p>
                    </div>
                    <Switch
                      id="export-group-split"
                      checked={groupSplit}
                      onCheckedChange={setGroupSplit}
                      className="data-[state=checked]:bg-emerald-600"
                      aria-label="Export colour groups as separate tilesets"
                    />
                  </div>
                )}

                {sheet && (
                  <div className="rounded-md border bg-muted/40 p-3">
                    <p className="mb-1.5 text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
                      Contents
                    </p>
                    <ul className="list-inside list-disc font-mono text-xs text-muted-foreground">
                      {exportStats(sheet).map((line) => (
                        <li key={line}>{line}</li>
                      ))}
                      {usePrefabs.getState().prefabs.length > 0 && (
                        <li key="prefabs">prefabs.json ({usePrefabs.getState().prefabs.length} prefabs)</li>
                      )}
                    </ul>
                  </div>
                )}

                <DialogFooter className="items-center gap-2 sm:justify-between">
                  <p className="text-xs text-muted-foreground">
                    {canExport
                      ? 'Index 0 is exported as magenta (transparent).'
                      : 'Add at least one block to export.'}
                  </p>
                  <Button
                    onClick={() => void doExport()}
                    disabled={!canExport || exporting}
                    className="bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                    aria-label="Download ZIP"
                  >
                    {exporting ? (
                      <Loader2 className="size-4 animate-spin" aria-hidden />
                    ) : (
                      <Download className="size-4" />
                    )}
                    Download
                  </Button>
                </DialogFooter>
              </motion.div>
            </DialogContent>
          </Dialog>

          <Button
            variant="secondary"
            size="sm"
            className="h-9"
            onClick={() => {
              useStudio.getState().loadDemo();
              toast.success('Demo tilesheet loaded');
            }}
            aria-label="Load demo tilesheet"
          >
            <Sparkles className="size-4" />
            <span className="hidden sm:inline">Load Demo</span>
          </Button>

          <IconBtn
            label="Reset project"
            className="h-9 w-9 lg:h-10 lg:w-10"
            onClick={() => {
              useStudio.getState().resetProject();
              toast('Project reset', { description: 'Start fresh — import a PNG or load the demo.' });
            }}
          >
            <RotateCcw className="size-4" />
          </IconBtn>

          <ProjectMenuButton />

          <ThemeToggle />
          <PwaButton />
        </div>
      </div>

      <ImportDialog open={importOpen} onOpenChange={setImportOpen} />
      <RescaleDialog open={rescaleOpen} onOpenChange={setRescaleOpen} />
      <GroupingDialog open={groupingOpen} onOpenChange={setGroupingOpen} />
      <ProjectSaveShortcut />
    </header>
  );
}
