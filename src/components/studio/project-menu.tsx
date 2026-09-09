'use client';

// Project menu — a header trigger + popover "Project panel" that combines the
// .tilesetproj save/open flows with an at-a-glance resource overview (project
// file dirty state, last import source, export artefacts, prefab library and
// colour-group counts) plus an auto-save explainer.
//
// Also exports ProjectSaveShortcut: a global Ctrl/Cmd+S handler that reuses
// the exact same save flow (guarded like the page.tsx shortcuts).
import { useEffect, useRef, useState, type ChangeEvent, type ReactNode } from 'react';
import {
  Boxes,
  FileText,
  FileUp,
  Folder,
  FolderOpen,
  Info,
  Palette,
  Save,
  Upload,
} from 'lucide-react';
import { toast } from 'sonner';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Popover, PopoverContent, PopoverTrigger } from '@/components/ui/popover';
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip';
import { useStudio } from '@/store/studio';
import { usePrefabs } from '@/store/prefabs';
import { PROJECT_EXTENSION } from '@/lib/gba/project';
import { downloadBlob } from '@/lib/gba/image';
import { sanitizeTilesetName } from '@/lib/gba/export';
import { errorMessage, isTextEntryTarget } from '@/components/studio/widgets';
import { cn } from '@/lib/utils';

/* ------------------------------------------------------------------ */
/* Shared save flow (panel button + Ctrl/Cmd+S shortcut)               */
/* ------------------------------------------------------------------ */

/** Serialize the current project + prefab library and download it as a
 *  .tilesetproj file. Returns the file name on success, null when there is
 *  nothing to save or serialization failed (both toasted). */
function saveProjectToDisk(): string | null {
  const { name, sheet } = useStudio.getState();
  if (!sheet) {
    toast.error('Nothing to save', {
      description: 'Import a PNG/ZIP or load the demo first.',
    });
    return null;
  }
  try {
    const payload = useStudio.getState().saveProject(usePrefabs.getState().prefabs);
    const fileName = `${sanitizeTilesetName(name)}${PROJECT_EXTENSION}`;
    downloadBlob(new Blob([payload], { type: 'application/json' }), fileName);
    toast.success(`Saved ${fileName}`, {
      description: 'Portable project file — reopen it any time via Open…',
    });
    return fileName;
  } catch (err) {
    toast.error('Save failed', {
      description: errorMessage(err),
    });
    return null;
  }
}

/* ------------------------------------------------------------------ */
/* Resource tree row (overview only — not interactive)                 */
/* ------------------------------------------------------------------ */

interface TreeRowProps {
  icon: ReactNode;
  label: ReactNode;
  right?: ReactNode;
  tooltip?: string;
  className?: string;
}

function TreeRow({ icon, label, right, tooltip, className }: TreeRowProps) {
  const row = (
    <div
      className={cn(
        'flex h-8 items-center gap-2 rounded-md px-2 font-mono text-xs text-muted-foreground',
        className,
      )}
    >
      {icon}
      <span className="min-w-0 truncate">{label}</span>
      {right ? <span className="ml-auto flex shrink-0 items-center gap-1.5">{right}</span> : null}
    </div>
  );
  if (!tooltip) return row;
  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <div className="cursor-default">{row}</div>
      </TooltipTrigger>
      <TooltipContent side="left">{tooltip}</TooltipContent>
    </Tooltip>
  );
}

/* ------------------------------------------------------------------ */
/* ProjectMenuButton                                                   */
/* ------------------------------------------------------------------ */

export function ProjectMenuButton() {
  const [open, setOpen] = useState(false);
  const fileInputRef = useRef<HTMLInputElement>(null);

  // Dirty = a sheet exists AND the session rev has moved past the last
  // explicit save (store contract, Task 15-a).
  const dirty = useStudio((s) => !!s.sheet && s.rev !== s.lastSavedRev);
  const hasSheet = useStudio((s) => !!s.sheet);
  const name = useStudio((s) => s.name);
  const sourceFile = useStudio((s) => s.sourceFile);
  const groupCount = useStudio((s) => s.sheet?.groups?.length ?? 1);
  const prefabCount = usePrefabs((s) => s.prefabs.length);

  const handleSave = () => {
    if (saveProjectToDisk()) setOpen(false);
  };

  const handleOpenFile = async (file: File) => {
    let json: unknown;
    try {
      json = JSON.parse(await file.text());
    } catch {
      toast.error('Invalid project file', {
        description: `${file.name} is not valid JSON.`,
      });
      return;
    }
    const result = useStudio.getState().openProject(json);
    if (!result.ok) {
      toast.error('Open failed', { description: result.error });
      return;
    }
    const added = usePrefabs.getState().mergeFromProject(result.prefabs);
    toast.success(
      `Opened "${result.name ?? name}"${added ? ` · merged ${added} prefab(s)` : ''}`,
      { description: 'The project sheet replaced the workspace; prefabs merged into your library.' },
    );
    setOpen(false);
  };

  const handleFileChange = (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = ''; // allow re-opening the same file
    if (file) void handleOpenFile(file);
  };

  return (
    <>
      <Popover open={open} onOpenChange={setOpen}>
        <PopoverTrigger asChild>
          <Button
            variant="outline"
            size="sm"
            className="h-9"
            aria-label={dirty ? 'Project menu — unsaved changes' : 'Project menu'}
          >
            <FolderOpen className="size-4" aria-hidden />
            <span className="hidden sm:inline">Project</span>
            {dirty && <span aria-hidden className="size-1.5 rounded-full bg-amber-500" />}
          </Button>
        </PopoverTrigger>

        <PopoverContent align="end" className="w-80 p-4" aria-label="Project panel">
          <div className="flex flex-col gap-3">
            {/* name + saved state */}
            <div className="flex items-center gap-2">
              <span className="min-w-0 flex-1 truncate font-mono text-sm font-semibold">
                {name}
              </span>
              {dirty ? (
                <Badge className="border-amber-500/40 bg-amber-500/10 text-amber-700 dark:text-amber-400">
                  Unsaved changes
                </Badge>
              ) : (
                <Badge variant="secondary" className="text-muted-foreground">
                  Saved
                </Badge>
              )}
            </div>

            {/* resources overview tree */}
            <div className="rounded-md border bg-muted/40 p-1.5" role="group" aria-label="Project resources">
              <TreeRow
                icon={<FileText className="size-3.5 shrink-0 text-emerald-600 dark:text-emerald-400" aria-hidden />}
                label="project.tilesetproj"
                className="text-foreground"
                right={
                  dirty ? (
                    <span className="flex items-center gap-1 text-[10px] font-semibold uppercase tracking-wide text-amber-600 dark:text-amber-400">
                      <span aria-hidden className="size-1.5 rounded-full bg-amber-500" />
                      unsaved
                    </span>
                  ) : (
                    <span className="text-[10px] uppercase tracking-wide text-emerald-600 dark:text-emerald-400">
                      saved
                    </span>
                  )
                }
              />
              <TreeRow
                className="pl-6"
                icon={<FileUp className="size-3.5 shrink-0" aria-hidden />}
                label={`source: ${sourceFile ?? '—'}`}
              />
              <TreeRow
                className="pl-6"
                icon={<Folder className="size-3.5 shrink-0" aria-hidden />}
                label="tiles.png · palettes/ · metatiles.bin"
                tooltip="Written by Export ZIP"
              />
              <TreeRow
                className="pl-6"
                icon={<Boxes className="size-3.5 shrink-0" aria-hidden />}
                label={`prefabs: ${prefabCount}`}
              />
              <TreeRow
                className="pl-6"
                icon={<Palette className="size-3.5 shrink-0" aria-hidden />}
                label={`colour groups: ${groupCount}`}
              />
            </div>

            {/* auto-save explainer */}
            <p
              className="flex items-start gap-2 text-xs leading-relaxed text-muted-foreground"
              role="note"
              aria-label="Auto-save note"
            >
              <Info className="mt-0.5 size-3.5 shrink-0 text-amber-500" aria-hidden />
              <span>
                Auto-save keeps your latest edits in this browser (localStorage, 600ms debounce).
                Use Save to keep a portable file.
              </span>
            </p>

            {/* actions (44px targets) */}
            <div className="flex items-center gap-2">
              <Button
                onClick={handleSave}
                disabled={!hasSheet}
                className="h-11 flex-1 bg-emerald-600 text-xs text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                aria-label="Save .tilesetproj"
              >
                <Save className="size-4" aria-hidden />
                Save .tilesetproj
              </Button>
              <Button
                variant="outline"
                onClick={() => fileInputRef.current?.click()}
                className="h-11 text-xs"
                aria-label="Open .tilesetproj file"
              >
                <Upload className="size-4" aria-hidden />
                Open…
              </Button>
            </div>
          </div>
        </PopoverContent>
      </Popover>

      {/* hidden file picker — reset after each pick so the same file can be
          re-opened; lives outside the popover so it never unmounts mid-read */}
      <input
        ref={fileInputRef}
        type="file"
        accept=".tilesetproj,application/json"
        className="hidden"
        aria-hidden
        tabIndex={-1}
        onChange={handleFileChange}
      />
    </>
  );
}

/* ------------------------------------------------------------------ */
/* ProjectSaveShortcut — global Ctrl/Cmd+S                             */
/* ------------------------------------------------------------------ */

/** Renders nothing; attaches a window keydown listener that saves the
 *  project on Ctrl/Cmd+S (same flow as the panel button, so the same
 *  "Saved <file>" toast confirms it). Input/textarea targets are ignored,
 *  matching the page.tsx shortcut guard. */
export function ProjectSaveShortcut(): null {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!(e.ctrlKey || e.metaKey) || e.key.toLowerCase() !== 's') return;
      if (isTextEntryTarget(e.target)) return;
      e.preventDefault();
      if (!useStudio.getState().sheet) return;
      saveProjectToDisk();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);

  return null;
}
