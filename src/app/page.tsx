'use client';

// GBA Tileset Studio — single-page editor shell.
import { useEffect, useState } from 'react';
import { ThemeProvider } from 'next-themes';
import { motion } from 'framer-motion';
import { Panel, PanelGroup, PanelResizeHandle } from 'react-resizable-panels';
import { toast } from 'sonner';
import { Card } from '@/components/ui/card';
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs';
import { Header } from '@/components/studio/header';
import { StatusFooter } from '@/components/studio/status-footer';
import { EmptyState } from '@/components/studio/empty-state';
import { TilesheetEditor } from '@/components/studio/tilesheet-editor';
import { TilePixelEditor } from '@/components/studio/tile-pixel-editor';
import { MetatilePane } from '@/components/studio/metatile-pane';
import { PrefabPanel } from '@/components/studio/prefab-panel';
import { FADE_IN, isTextEntryTarget } from '@/components/studio/widgets';
import { useStudio } from '@/store/studio';

/** matchMedia hook for the lg breakpoint (desktop gets resizable panels). */
function useIsDesktop() {
  const [isDesktop, setIsDesktop] = useState<boolean | null>(null);
  useEffect(() => {
    const mql = window.matchMedia('(min-width: 1024px)');
    const onChange = () => setIsDesktop(mql.matches);
    onChange();
    mql.addEventListener('change', onChange);
    return () => mql.removeEventListener('change', onChange);
  }, []);
  return isDesktop;
}

// Shared fade-in (widgets.FADE_IN — same values as the former local const).

function MobileWorkspace() {
  return (
    <Tabs defaultValue="tilesheet" className="w-full">
      <TabsList className="grid w-full grid-cols-4" aria-label="Editor sections">
        <TabsTrigger value="tilesheet">Sheet</TabsTrigger>
        <TabsTrigger value="pixels">Paint</TabsTrigger>
        <TabsTrigger value="blocks">Tiles</TabsTrigger>
        <TabsTrigger value="prefabs">Prefabs</TabsTrigger>
      </TabsList>
      <TabsContent value="tilesheet" className="mt-3">
        <motion.div {...FADE_IN}>
          <Card className="rounded-lg p-4 shadow-sm">
            <TilesheetEditor />
          </Card>
        </motion.div>
      </TabsContent>
      <TabsContent value="pixels" className="mt-3">
        <motion.div {...FADE_IN}>
          <Card className="rounded-lg p-4 shadow-sm">
            <TilePixelEditor />
          </Card>
        </motion.div>
      </TabsContent>
      <TabsContent value="blocks" className="mt-3">
        <motion.div {...FADE_IN}>
          <Card className="rounded-lg p-4 shadow-sm">
            <MetatilePane />
          </Card>
        </motion.div>
      </TabsContent>
      <TabsContent value="prefabs" className="mt-3">
        <motion.div {...FADE_IN}>
          <Card className="rounded-lg p-4 shadow-sm">
            <PrefabPanel />
          </Card>
        </motion.div>
      </TabsContent>
    </Tabs>
  );
}

function DesktopWorkspace() {
  return (
    <PanelGroup direction="horizontal" className="min-h-[70vh]" autoSaveId="gts-panels">
      <Panel defaultSize={34} minSize={20}>
        <Card className="flex h-full min-h-0 flex-col overflow-hidden rounded-lg p-4 shadow-sm lg:p-5">
          <div className="nice-scroll flex min-h-0 flex-1 flex-col overflow-y-auto pr-1">
            <TilesheetEditor />
          </div>
        </Card>
      </Panel>
      <PanelResizeHandle className="w-1 rounded bg-transparent transition-colors hover:bg-emerald-500/40 data-[resize-handle-active]:bg-emerald-500/60" />
      <Panel defaultSize={26} minSize={20}>
        <Card className="flex h-full min-h-0 flex-col overflow-hidden rounded-lg p-4 shadow-sm lg:p-5">
          <div className="nice-scroll min-h-0 flex-1 overflow-y-auto pr-1">
            <TilePixelEditor />
          </div>
        </Card>
      </Panel>
      <PanelResizeHandle className="w-1 rounded bg-transparent transition-colors hover:bg-emerald-500/40 data-[resize-handle-active]:bg-emerald-500/60" />
      <Panel defaultSize={26} minSize={20}>
        <Card className="flex h-full min-h-0 flex-col overflow-hidden rounded-lg p-4 shadow-sm lg:p-5">
          <MetatilePane />
        </Card>
      </Panel>
      <PanelResizeHandle className="w-1 rounded bg-transparent transition-colors hover:bg-emerald-500/40 data-[resize-handle-active]:bg-emerald-500/60" />
      <Panel defaultSize={14} minSize={10}>
        <Card className="flex h-full min-h-0 flex-col overflow-hidden rounded-lg p-4 shadow-sm lg:p-5">
          <div className="nice-scroll min-h-0 flex-1 overflow-y-auto pr-1">
            <PrefabPanel />
          </div>
        </Card>
      </Panel>
    </PanelGroup>
  );
}

export default function Home() {
  const sheet = useStudio((s) => s.sheet);
  const isDesktop = useIsDesktop();

  // ---- first-visit seeding (after persist hydration) ----
  useEffect(() => {
    const seed = () => {
      const s = useStudio.getState();
      if (!s.sheet && !localStorage.getItem('gts-seeded')) {
        s.loadDemo();
        localStorage.setItem('gts-seeded', '1');
        toast('Demo project loaded', {
          description:
            '32 sample blocks (8×4) generated — press Reset in header to start fresh.',
        });
      }
    };
    if (useStudio.persist.hasHydrated()) {
      seed();
      return;
    }
    const unsub = useStudio.persist.onFinishHydration(seed);
    return () => unsub();
  }, []);

  // ---- global keyboard shortcuts ----
  useEffect(() => {
    if (!sheet) return;
    const onKey = (e: KeyboardEvent) => {
      if (isTextEntryTarget(e.target)) return;
      const s = useStudio.getState();

      // history chords (ctrl or cmd; shift inverts z)
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z') {
        e.preventDefault();
        if (e.shiftKey) s.redo();
        else s.undo();
        return;
      }
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'y') {
        e.preventDefault();
        s.redo();
        return;
      }
      if (e.ctrlKey || e.metaKey) return;

      switch (e.key) {
        case 'c': {
          const n = s.copySelection();
          if (n) toast.success(`Copied ${n} block${n === 1 ? '' : 's'}`);
          break;
        }
        case 'v': {
          const n = s.pasteAt(s.selectedBlock);
          if (n) toast.success(`Pasted ${n} block${n === 1 ? '' : 's'}`);
          break;
        }
        case 'x': {
          const n = s.cutSelection();
          if (n) toast.success(`Cut ${n} block${n === 1 ? '' : 's'}`);
          break;
        }
        case 'Delete':
        case 'Backspace': {
          e.preventDefault();
          if (e.shiftKey) {
            s.deleteSelection();
            toast.success('Selection pixels cleared');
          } else {
            const n = s.deleteSelectedBlocks();
            if (n) toast.success(`Removed ${n} metatile${n === 1 ? '' : 's'}`);
          }
          break;
        }
        case 'b':
        case 'B':
          s.setTool('pencil');
          break;
        case 'e':
        case 'E':
          s.setTool('eraser');
          break;
        case 'i':
        case 'I':
          s.setTool('picker');
          break;
        case 'f':
        case 'F':
          s.setTool('fill');
          break;
        case 't':
        case 'T':
          s.setActiveLayer(s.activeLayer === 'bottom' ? 'top' : 'bottom');
          break;
        case '+':
        case '=':
          s.zoomIn();
          break;
        case '-':
          s.zoomOut();
          break;
        case 'ArrowRight':
        case 'ArrowLeft':
        case 'ArrowDown':
        case 'ArrowUp': {
          if (!sheet) break;
          e.preventDefault();
          const cols = sheet.columns;
          const total = sheet.blocks.length;
          const cur =
            s.selection && e.shiftKey
              ? s.selection.end
              : s.selection
                ? s.selection.start
                : s.selectedBlock;
          const delta =
            e.key === 'ArrowRight' ? 1 : e.key === 'ArrowLeft' ? -1 : e.key === 'ArrowDown' ? cols : -cols;
          const next = Math.max(0, Math.min(total - 1, cur + delta));
          if (next === cur) break;
          if (e.shiftKey) {
            const anchor = s.selection ? s.selection.start : s.selectedBlock;
            s.setSelectionRange(anchor, next);
          } else {
            s.selectBlock(next);
          }
          break;
        }
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [sheet]);

  return (
    <ThemeProvider
      attribute="class"
      defaultTheme="system"
      enableSystem
      disableTransitionOnChange
    >
      <div className="flex min-h-screen flex-col bg-background text-foreground">
        <Header />
        <main className="mx-auto w-full max-w-[1600px] flex-1 px-2 py-4 sm:px-4">
          {!sheet ? (
            <EmptyState />
          ) : isDesktop === null ? (
            <div className="min-h-[70vh] rounded-lg border bg-card/40 shadow-sm" aria-hidden />
          ) : isDesktop ? (
            <DesktopWorkspace />
          ) : (
            <MobileWorkspace />
          )}
        </main>
        <StatusFooter />
      </div>
    </ThemeProvider>
  );
}
