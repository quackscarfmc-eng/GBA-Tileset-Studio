// GBA 15-bit BGR color math.
import type { GbaColor } from './types';

export const TRANSPARENT_COLOR: GbaColor = { r: 31, g: 0, b: 31 }; // magenta convention

export const clamp5 = (v: number): number => Math.max(0, Math.min(31, Math.round(v)));

/** Snap an 8-bit RGB triplet down to GBA 5-bit channels. */
export function rgb8ToGba(r: number, g: number, b: number): GbaColor {
  return {
    r: clamp5((r / 255) * 31),
    g: clamp5((g / 255) * 31),
    b: clamp5((b / 255) * 31),
  };
}

/** Expand to 8-bit RGB for canvas rendering. */
export function gbaToRgb8(c: GbaColor): [number, number, number] {
  return [Math.round((c.r / 31) * 255), Math.round((c.g / 31) * 255), Math.round((c.b / 31) * 255)];
}

/** Pack to the 15-bit BGR halfword used by GBA palettes. */
export function bgr15(c: GbaColor): number {
  return ((c.b & 31) << 10) | ((c.g & 31) << 5) | (c.r & 31);
}

/** '#RRGGBB' of the expanded 8-bit value. */
export function gbaHex24(c: GbaColor): string {
  const [r, g, b] = gbaToRgb8(c);
  return '#' + [r, g, b].map((v) => v.toString(16).padStart(2, '0')).join('');
}

/** '0x7FFF' style packing display. */
export function formatBgr15(c: GbaColor): string {
  return '0x' + bgr15(c).toString(16).toUpperCase().padStart(4, '0');
}

export function cssOf(c: GbaColor, alpha = 1): string {
  const [r, g, b] = gbaToRgb8(c);
  return alpha >= 1 ? `rgb(${r}, ${g}, ${b})` : `rgba(${r}, ${g}, ${b}, ${alpha})`;
}

/** Is this (8-bit) pixel considered transparent for index-aware import? */
export function isTransparentPixel(r: number, g: number, b: number, a: number): boolean {
  if (a < 128) return true;
  // treat exact magenta as transparent too (classic spritesheet key color)
  return r === 255 && g === 0 && b === 255;
}
