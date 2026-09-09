// CIEDE2000 colour-difference (ΔE00) — the perceptual metric used by the
// smart-indexing engine to judge how similar two GBA colours look.
//
// Worker-safe: pure math, no DOM. Reference: Sharma, Wu & Dalal (2005),
// "The CIEDE2000 Color-Difference Formula".
import type { GbaColor } from './types';
import { gbaToRgb8 } from './color';

/** sRGB (8-bit) → CIE L*a*b* (D65). */
export function rgb8ToLab(r8: number, g8: number, b8: number): [number, number, number] {
  // sRGB → linear
  const lin = (c: number): number => {
    const v = c / 255;
    return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
  };
  const r = lin(r8);
  const g = lin(g8);
  const b = lin(b8);

  // linear RGB → XYZ (D65)
  const x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047;
  const y = r * 0.2126729 + g * 0.7151522 + b * 0.072175;
  const z = (r * 0.0193339 + g * 0.119192 + b * 0.9503041) / 1.08883;

  const f = (t: number): number => (t > 0.008856 ? Math.cbrt(t) : 7.787 * t + 16 / 116);
  const fx = f(x);
  const fy = f(y);
  const fz = f(z);

  return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)];
}

/** GBA 5-bit colour → Lab (through its 8-bit expansion). */
export function gbaToLab(c: GbaColor): [number, number, number] {
  const [r, g, b] = gbaToRgb8(c);
  return rgb8ToLab(r, g, b);
}

const DEG = Math.PI / 180;

/**
 * CIEDE2000 ΔE between two Lab triples. 0 = identical, ~2.3 = just-noticeable.
 * Returns ≥ 0.
 */
export function ciede2000(lab1: [number, number, number], lab2: [number, number, number]): number {
  const [L1, a1, b1] = lab1;
  const [L2, a2, b2] = lab2;

  const C1 = Math.sqrt(a1 * a1 + b1 * b1);
  const C2 = Math.sqrt(a2 * a2 + b2 * b2);
  const Cbar = (C1 + C2) / 2;

  const Cbar7 = Math.pow(Cbar, 7);
  const G = 0.5 * (1 - Math.sqrt(Cbar7 / (Cbar7 + 6103515625))); // 25^7
  const a1p = (1 + G) * a1;
  const a2p = (1 + G) * a2;
  const C1p = Math.sqrt(a1p * a1p + b1 * b1);
  const C2p = Math.sqrt(a2p * a2p + b2 * b2);

  const h1p = C1p === 0 ? 0 : ((Math.atan2(b1, a1p) / DEG) + 360) % 360;
  const h2p = C2p === 0 ? 0 : ((Math.atan2(b2, a2p) / DEG) + 360) % 360;

  const dLp = L2 - L1;
  const dCp = C2p - C1p;

  let dhp = 0;
  if (C1p * C2p !== 0) {
    const diff = h2p - h1p;
    if (Math.abs(diff) <= 180) dhp = diff;
    else if (diff > 180) dhp = diff - 360;
    else dhp = diff + 360;
  }
  const dHp = 2 * Math.sqrt(C1p * C2p) * Math.sin((dhp / 2) * DEG);

  const Lbarp = (L1 + L2) / 2;
  const Cbarp = (C1p + C2p) / 2;

  let hbarp = h1p + h2p;
  if (C1p * C2p !== 0) {
    if (Math.abs(h1p - h2p) > 180) hbarp = (h1p + h2p + 360 * (h1p + h2p < 360 ? 1 : -1)) / 2;
    else hbarp = (h1p + h2p) / 2;
  }

  const T =
    1 -
    0.17 * Math.cos((hbarp - 30) * DEG) +
    0.24 * Math.cos(2 * hbarp * DEG) +
    0.32 * Math.cos((3 * hbarp + 6) * DEG) -
    0.2 * Math.cos((4 * hbarp - 63) * DEG);

  const Lbarp50 = (Lbarp - 50) * (Lbarp - 50);
  const SL = 1 + (0.015 * Lbarp50) / Math.sqrt(20 + Lbarp50);
  const SC = 1 + 0.045 * Cbarp;
  const SH = 1 + 0.015 * Cbarp * T;

  const dTheta = 30 * Math.exp(-((hbarp - 275) / 25) * ((hbarp - 275) / 25));
  const Cbarp7 = Math.pow(Cbarp, 7);
  const RC = 2 * Math.sqrt(Cbarp7 / (Cbarp7 + 6103515625));
  const RT = -RC * Math.sin(2 * dTheta * DEG);

  const dL = dLp / SL;
  const dC = dCp / SC;
  const dH = dHp / SH;

  return Math.sqrt(Math.max(0, dL * dL + dC * dC + dH * dH + RT * dC * dH));
}

/** ΔE00 between two GBA colours. */
export function gbaDeltaE(a: GbaColor, b: GbaColor): number {
  return ciede2000(gbaToLab(a), gbaToLab(b));
}

/**
 * Average symmetric ΔE00 between two palettes: every colour of A to its
 * nearest colour in B and vice versa. Used as the group-merge cost — small
 * values mean the two groups visually agree and can share a palette.
 */
export function paletteDistance(a: GbaColor[], b: GbaColor[]): number {
  if (a.length === 0 || b.length === 0) return Infinity;
  const labsA = a.map(gbaToLab);
  const labsB = b.map(gbaToLab);
  const nearest = (labs: Array<[number, number, number]>, lab: [number, number, number]): number => {
    let best = Infinity;
    for (const other of labs) {
      const d = ciede2000(lab, other);
      if (d < best) best = d;
    }
    return best;
  };
  let sum = 0;
  for (let i = 0; i < labsA.length; i++) sum += nearest(labsB, labsA[i]!);
  for (let i = 0; i < labsB.length; i++) sum += nearest(labsA, labsB[i]!);
  return sum / (labsA.length + labsB.length);
}
