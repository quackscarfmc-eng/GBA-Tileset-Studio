'use client';

// First-run / no-project state: hero card with demo + import CTAs.
import { useState } from 'react';
import { motion } from 'framer-motion';
import { Grid2x2, HardDriveDownload, Palette, Ruler, Sparkles, Upload } from 'lucide-react';
import { toast } from 'sonner';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { ImportDialog } from '@/components/studio/import-dialog';
import { FADE_IN } from '@/components/studio/widgets';
import { useStudio } from '@/store/studio';

const FEATURES = [
  { icon: <Grid2x2 className="size-4" />, text: '16×16 block (metatile) editing' },
  { icon: <Palette className="size-4" />, text: 'GBA 15-bit indexed palette' },
  { icon: <Ruler className="size-4" />, text: 'Resize any tileset to 16×16' },
  { icon: <HardDriveDownload className="size-4" />, text: 'Porymap ZIP in & out' },
] as const;

function PixelArtIcon() {
  // 8x8 pixel-art tile motif (emerald shades + amber accent)
  const cells = [
    'e5', 'e5', '00', 'e5', 'e5', 'e5', '00', 'e5',
    'e5', '00', 'e7', 'e7', 'e7', 'e5', '00', 'e5',
    '00', 'e7', 'e7', 'a5', 'e7', 'e7', 'e7', '00',
    'e5', 'e7', 'a5', 'a5', 'a5', 'e7', 'e5', 'e5',
    'e5', 'e7', 'e7', 'a5', 'e7', 'e7', 'e5', 'e5',
    'e5', '00', 'e7', 'e7', 'e7', '00', 'e5', 'e5',
    'e5', 'e5', '00', 'e7', '00', 'e5', 'e5', 'am',
    'e5', 'e5', 'e5', '00', 'e5', 'e5', 'am', 'am',
  ];
  const colors: Record<string, string> = {
    '00': '#0a0f0d',
    e5: '#10b981',
    e7: '#047857',
    a5: '#34d399',
    am: '#f59e0b',
  };
  return (
    <svg width="64" height="64" viewBox="0 0 8 8" aria-hidden className="mx-auto shape-rendering-crispEdges">
      {cells.map((c, i) => (
        <rect key={i} x={i % 8} y={Math.floor(i / 8)} width={1} height={1} fill={colors[c]} />
      ))}
    </svg>
  );
}

export function EmptyState() {
  const [importOpen, setImportOpen] = useState(false);

  return (
    <>
      {/* FADE_IN spread + this card's original 0.2s duration kept verbatim
          (the shared constant is 0.18s — the two were never identical here). */}
      <motion.div {...FADE_IN} transition={{ duration: 0.2, ease: 'easeOut' }}>
        <Card className="mx-auto my-8 max-w-xl rounded-lg p-5 text-center shadow-sm sm:p-8">
          <PixelArtIcon />
          <h1 className="mt-4 text-2xl font-bold tracking-tight">
            Design GBA tilesets in your browser
          </h1>
          <p className="mx-auto mt-2 max-w-md text-sm text-muted-foreground">
            Paint 16×16 blocks on a 16-color indexed palette with bottom/top layers and authentic
            pokeemerald behaviors — or import a tileset at any tile size and resize it to 16×16 —
            then export a Porymap-compatible ZIP for your pokeemerald(-expansion) project.
          </p>

          <div className="mt-6 flex flex-wrap items-center justify-center gap-2">
            <Button
              onClick={() => {
                useStudio.getState().loadDemo();
                toast.success('Demo tilesheet loaded', {
                  description: '32 sample blocks (8×4) — press Reset in the header to start fresh.',
                });
              }}
              className="h-10 bg-emerald-600 text-white hover:bg-emerald-700 focus-visible:ring-emerald-500"
              aria-label="Load demo tilesheet"
            >
              <Sparkles className="size-4" /> Load demo tilesheet
            </Button>
            <Button
              variant="outline"
              size="lg"
              className="h-10"
              onClick={() => setImportOpen(true)}
              aria-label="Import PNG"
            >
              <Upload className="size-4" /> Import PNG…
            </Button>
          </div>

          <div className="mt-6 grid grid-cols-2 gap-2 text-left">
            {FEATURES.map((f) => (
              <div
                key={f.text}
                className="flex items-center gap-2 rounded-md border bg-muted/40 px-2.5 py-2"
              >
                <span className="text-emerald-600 dark:text-emerald-400" aria-hidden>
                  {f.icon}
                </span>
                <span className="text-xs text-muted-foreground">{f.text}</span>
              </div>
            ))}
          </div>
        </Card>
      </motion.div>

      <ImportDialog open={importOpen} onOpenChange={setImportOpen} />
    </>
  );
}
