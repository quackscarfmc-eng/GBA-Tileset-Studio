'use client';

// "Resize tileset" dialog: resample the whole sheet from a source tile-grid
// size (e.g. 32px tiles) down/up to the studio's 16×16 block model, with a
// live before/after preview. Apply runs store.rescaleSheet (undoable).
import { useMemo, useState } from 'react';
import { motion } from 'framer-motion';
import { Ruler } from 'lucide-react';
import { toast } from 'sonner';
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog';
import { Button } from '@/components/ui/button';
import { FADE_IN, SizeMethodPicker } from '@/components/studio/widgets';
import { sheetToImageData, useStudio } from '@/store/studio';
import { renderTilesheetCanvas } from '@/lib/gba/render';
import { imageDataToCanvas } from '@/lib/gba/image';
import { resizeCells, type ResizeMethod } from '@/lib/gba/rescale';
import { BLOCK_PX } from '@/lib/gba/types';

function PreviewCanvas({ url, alt }: { url: string | null; alt: string }) {
  return (
    <div className="flex h-40 w-full items-center justify-center overflow-hidden rounded-md border bg-neutral-100 p-1 dark:bg-neutral-900/60">
      {url ? (
        <img
          src={url}
          alt={alt}
          className="pixelated max-h-full max-w-full object-contain"
          draggable={false}
        />
      ) : (
        <span className="text-xs text-muted-foreground">No preview</span>
      )}
    </div>
  );
}

export function RescaleDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const sheet = useStudio((s) => s.sheet);
  const [size, setSize] = useState('16');
  const [method, setMethod] = useState<ResizeMethod>('auto');

  // before: current sheet as literal palette colors (magenta = index 0)
  const beforeUrl = useMemo(() => {
    if (!sheet || !open) return null;
    return renderTilesheetCanvas(sheet, 1, { transparent: 'magenta' }).toDataURL();
  }, [sheet, open]);

  // after: composite → resizeCells(size → 16) at raw RGBA level
  const afterUrl = useMemo(() => {
    if (!sheet || !open) return null;
    try {
      const src = Number(size);
      const img = sheetToImageData(sheet);
      const resized = src === BLOCK_PX ? img : resizeCells(img, src, BLOCK_PX, method);
      return imageDataToCanvas(resized).toDataURL();
    } catch {
      return null;
    }
  }, [sheet, open, size, method]);

  const dims = useMemo(() => {
    if (!sheet) return null;
    const src = Number(size);
    const cellsX = Math.floor((sheet.columns * BLOCK_PX) / src);
    const cellsY = Math.floor((sheet.rows * BLOCK_PX) / src);
    return { before: `${sheet.columns * BLOCK_PX}×${sheet.rows * BLOCK_PX}`, after: `${cellsX * BLOCK_PX}×${cellsY * BLOCK_PX}` };
  }, [sheet, size]);

  const apply = () => {
    if (!sheet) return;
    const src = Number(size);
    const result = useStudio.getState().rescaleSheet(src, method);
    if (result.ok) {
      toast.success(`Tileset resized: ${src}px cells → 16px`, {
        description: 'Pixel layers rebuilt — attributes reset. Undo (Ctrl+Z) restores the previous sheet.',
      });
      onOpenChange(false);
    } else {
      toast.error('Resize failed', {
        description: result.error ?? 'Unknown error.',
      });
    }
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="rounded-lg sm:max-w-lg">
        <motion.div {...FADE_IN} className="flex flex-col gap-4">
          <DialogHeader>
            <DialogTitle className="flex items-center gap-2">
              <Ruler className="size-4 text-emerald-600 dark:text-emerald-400" aria-hidden />
              Resize tileset
            </DialogTitle>
            <DialogDescription>
              Resample the sheet from {size}px source cells to the studio’s 16×16 blocks. Blocks
              are rebuilt with default attributes; the palette and project name are kept. Fully
              undoable.
            </DialogDescription>
          </DialogHeader>

          {!sheet ? (
            <p className="rounded-md border border-dashed p-4 text-center text-sm text-muted-foreground">
              Load or import a tileset first — there is nothing to resize yet.
            </p>
          ) : (
            <>
              <SizeMethodPicker
                sizeId="rescale-size"
                sizeLabel="Current source tile size"
                size={size}
                onSizeChange={setSize}
                currentSuffix=" — current model"
                methodId="rescale-method"
                method={method}
                onMethodChange={setMethod}
              />

              <div className="grid grid-cols-2 gap-3">
                <div className="flex flex-col gap-1.5">
                  <span className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
                    Before{dims ? ` · ${dims.before}px` : ''}
                  </span>
                  <PreviewCanvas url={beforeUrl} alt="Current tilesheet preview" />
                </div>
                <div className="flex flex-col gap-1.5">
                  <span className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
                    After{dims ? ` · ${dims.after}px` : ''}
                  </span>
                  <PreviewCanvas url={afterUrl} alt="Resized tilesheet preview" />
                </div>
              </div>
            </>
          )}

          <DialogFooter className="items-center gap-2 sm:justify-between">
            <p className="text-xs text-muted-foreground">Applies to the whole sheet.</p>
            <div className="flex gap-2">
              <Button variant="outline" onClick={() => onOpenChange(false)}>
                Cancel
              </Button>
              <Button
                onClick={apply}
                disabled={!sheet}
                className="bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
                aria-label="Apply resize to tileset"
              >
                <Ruler className="size-4" />
                Apply resize
              </Button>
            </div>
          </DialogFooter>
        </motion.div>
      </DialogContent>
    </Dialog>
  );
}
