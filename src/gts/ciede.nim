## CIEDE2000 colour-difference (ΔE00) — port of `src/lib/gba/ciede.ts`.
## Reference: Sharma, Wu & Dalal (2005), "The CIEDE2000 Color-Difference
## Formula".
import std/[math, sequtils]
import types, color

proc rgb8ToLab*(r8, g8, b8: int): tuple[l, a, b: float64] =
  ## sRGB (8-bit) → CIE L*a*b* (D65).
  proc lin(c: int): float64 =
    let v = c.float64 / 255.0
    if v <= 0.04045: v / 12.92
    else: pow((v + 0.055) / 1.055, 2.4)
  let r = lin(r8)
  let g = lin(g8)
  let b = lin(b8)

  let x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047
  let y = r * 0.2126729 + g * 0.7151522 + b * 0.072175
  let z = (r * 0.0193339 + g * 0.119192 + b * 0.9503041) / 1.08883

  proc f(t: float64): float64 =
    if t > 0.008856: cbrt(t)
    else: 7.787 * t + 16.0 / 116.0
  let fx = f(x)
  let fy = f(y)
  let fz = f(z)

  result = (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))

proc gbaToLab*(c: GbaColor): tuple[l, a, b: float64] =
  let (r, g, b) = gbaToRgb8(c)
  rgb8ToLab(r, g, b)

const Deg = PI / 180.0

proc ciede2000*(lab1, lab2: tuple[l, a, b: float64]): float64 =
  ## CIEDE2000 ΔE between two Lab triples. 0 = identical, ~2.3 = just-noticeable.
  let (L1, a1, b1) = lab1
  let (L2, a2, b2) = lab2

  let C1 = sqrt(a1 * a1 + b1 * b1)
  let C2 = sqrt(a2 * a2 + b2 * b2)
  let Cbar = (C1 + C2) / 2

  let Cbar7 = pow(Cbar, 7)
  let G = 0.5 * (1 - sqrt(Cbar7 / (Cbar7 + 6103515625.0))) # 25^7
  let a1p = (1 + G) * a1
  let a2p = (1 + G) * a2
  let C1p = sqrt(a1p * a1p + b1 * b1)
  let C2p = sqrt(a2p * a2p + b2 * b2)

  template hueOf(av: float64, bv: float64): float64 =
    if av == 0 and bv == 0: 0.0
    else: `mod`(arctan2(bv, av) / Deg + 360.0, 360.0)
  # NOTE: C1p == 0 in the TS original guards atan2(0, 0) — keep both guards.
  let h1p = if C1p == 0: 0.0 else: hueOf(a1p, b1)
  let h2p = if C2p == 0: 0.0 else: hueOf(a2p, b2)

  let dLp = L2 - L1
  let dCp = C2p - C1p

  var dhp = 0.0
  if C1p * C2p != 0:
    let diff = h2p - h1p
    if abs(diff) <= 180: dhp = diff
    elif diff > 180: dhp = diff - 360
    else: dhp = diff + 360
  let dHPrime = 2 * sqrt(C1p * C2p) * sin((dhp / 2) * Deg)

  let Lbarp = (L1 + L2) / 2
  let Cbarp = (C1p + C2p) / 2

  var hbarp = h1p + h2p
  if C1p * C2p != 0:
    if abs(h1p - h2p) > 180:
      hbarp = (h1p + h2p + 360 * (if h1p + h2p < 360: 1.0 else: -1.0)) / 2
    else:
      hbarp = (h1p + h2p) / 2

  let T = 1 -
    0.17 * cos((hbarp - 30) * Deg) +
    0.24 * cos(2 * hbarp * Deg) +
    0.32 * cos((3 * hbarp + 6) * Deg) -
    0.2 * cos((4 * hbarp - 63) * Deg)

  let Lbarp50 = (Lbarp - 50) * (Lbarp - 50)
  let SL = 1 + (0.015 * Lbarp50) / sqrt(20 + Lbarp50)
  let SC = 1 + 0.045 * Cbarp
  let SH = 1 + 0.015 * Cbarp * T

  let dTheta = 30 * exp(-((hbarp - 275) / 25) * ((hbarp - 275) / 25))
  let Cbarp7 = pow(Cbarp, 7)
  let RC = 2 * sqrt(Cbarp7 / (Cbarp7 + 6103515625.0))
  let RT = -RC * sin(2 * dTheta * Deg)

  let dL = dLp / SL
  let dC = dCp / SC
  let dH = dHPrime / SH

  result = sqrt(max(0.0, dL * dL + dC * dC + dH * dH + RT * dC * dH))

proc gbaDeltaE*(a, b: GbaColor): float64 =
  ## ΔE00 between two GBA colours.
  ciede2000(gbaToLab(a), gbaToLab(b))

proc paletteDistance*(a, b: openArray[GbaColor]): float64 =
  ## Average symmetric ΔE00 between two palettes: every colour of A to its
  ## nearest colour in B and vice versa. Used as the group-merge cost.
  if a.len == 0 or b.len == 0: return Inf
  let labsA = a.map(gbaToLab)
  let labsB = b.map(gbaToLab)
  proc nearest(labs: openArray[tuple[l, a, b: float64]],
               lab: tuple[l, a, b: float64]): float64 =
    var best = Inf
    for other in labs:
      let d = ciede2000(lab, other)
      if d < best: best = d
    best
  var sum = 0.0
  for lab in labsA: sum += nearest(labsB, lab)
  for lab in labsB: sum += nearest(labsA, lab)
  sum / float64(labsA.len + labsB.len)
