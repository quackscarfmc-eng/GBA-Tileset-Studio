'use client';

// Palette swatch grid for the ACTIVE BLOCK's effective palette (its colour
// group's exact palette in multi-palette mode, else the sheet primary).
// Index 0 shows a checkerboard underneath (CSS conic-gradient) to hint the
// transparent slot. Hi-colour palettes (> 16 entries from the lossless
// indexing engine) scroll instead of truncating — every colour stays pickable.
import { memo } from 'react';
import { useStudio } from '@/store/studio';
import { cssOf, gbaHex24 } from '@/lib/gba/color';
import { effectivePalette } from '@/lib/gba/palette';
import { CHECKER_CSS } from '@/components/studio/widgets';
import { cn } from '@/lib/utils';

export const PaletteSwatch = memo(function PaletteSwatch({ className }: { className?: string }) {
  const sheet = useStudio((s) => s.sheet);
  const selectedBlock = useStudio((s) => s.selectedBlock);
  const activeColor = useStudio((s) => s.activeColor);
  const setActiveColor = useStudio((s) => s.setActiveColor);

  const block = sheet?.blocks[selectedBlock];
  const palette = sheet ? effectivePalette(sheet, block ?? undefined) : undefined;
  const count = palette?.length ?? 0;
  const hiColor = count > 16;

  return (
    <div className={cn('flex flex-col gap-1', className)}>
      {hiColor && (
        <div className="flex items-center justify-between gap-2">
          <span
            className="rounded border border-amber-500/40 bg-amber-500/10 px-1.5 py-0.5 font-mono text-[10px] text-amber-700 dark:text-amber-400"
            title="This metatile's colour group keeps more than 15 opaque colours — every one stays editable here, verbatim."
          >
            hi-colour · {count - 1} opaque
          </span>
        </div>
      )}
      <div
        className={cn('nice-scroll grid grid-cols-8 gap-1', hiColor && 'max-h-44 overflow-y-auto pr-1')}
        role="listbox"
        aria-label={hiColor ? `Palette (${count - 1} colors, hi-colour)` : 'Palette (16 colors)'}
      >
        {Array.from({ length: count }, (_, i) => {
          const c = palette?.[i];
          const active = i === activeColor;
          return (
            <button
              key={i}
              type="button"
              role="option"
              aria-selected={active}
              aria-label={`Color ${i}${c ? ` · ${gbaHex24(c)}` : ''}`}
              title={`Index ${i}${c ? ` · ${gbaHex24(c)}` : ''}`}
              disabled={!c}
              onClick={() => setActiveColor(i)}
              className={cn(
                'relative h-7 w-7 shrink-0 rounded-sm border transition-all duration-150',
                'hover:scale-105 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-emerald-500',
                active && 'ring-2 ring-emerald-500 scale-110 border-emerald-600/60 z-10',
                !c && 'cursor-not-allowed opacity-50',
              )}
            >
              {i === 0 ? (
                <>
                  <span
                    aria-hidden
                    className="absolute inset-0 rounded-[inherit]"
                    style={{ backgroundImage: CHECKER_CSS, backgroundSize: '50% 50%' }}
                  />
                  <span
                    aria-hidden
                    className="absolute inset-0 rounded-[inherit]"
                    style={{ backgroundColor: c ? cssOf(c, 0.35) : 'transparent' }}
                  />
                </>
              ) : (
                <span
                  aria-hidden
                  className="absolute inset-0 rounded-[inherit]"
                  style={{ backgroundColor: c ? cssOf(c) : 'transparent' }}
                />
              )}
            </button>
          );
        })}
      </div>
    </div>
  );
});
