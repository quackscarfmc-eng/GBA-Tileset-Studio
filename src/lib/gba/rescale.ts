// Texture-map resizing engine: detect the source tile-grid size of a pixel-art
// tilesheet and resample each source cell to a new cell size.
//
// Pure functions over ImageData — no DOM. ImageData construction is guarded so
// the module also runs headless (bun/node tests, SSR safety).
//
// Methods:
// - area  (integer downscale k = srcTile/dstTile): premultiplied box average per
//   k×k cell. Lossless for clean pixel art (averaging identical pixels returns
//   the identical color) and de-halos anti-aliased art.
// - nearest (upscale / equal / non-integer): crisp nearest-neighbor sampling.
// - auto: area for integer downscale, nearest otherwise.

export const RESIZE_CANDIDATES = [8, 16, 24, 32, 48, 64] as const;

export type ResizeMethod = 'auto' | 'area' | 'nearest';

const EPS = 1e-6;

/** A score of 1.0 means "no grid"; detections must clear this by a margin. */
const DETECT_MARGIN = 1.15;

function makeImageData(w: number, h: number): ImageData {
  if (typeof ImageData !== 'undefined') return new ImageData(w, h);
  return { width: w, height: h, data: new Uint8ClampedArray(w * h * 4) } as ImageData;
}

/* ------------------------------------------------------------------ */
/* detectTileSize                                                      */
/* ------------------------------------------------------------------ */

/** Euclidean RGB distance between the pixels at byte offsets i and j. */
function pixelDist(d: Uint8ClampedArray, i: number, j: number): number {
  const dr = d[i] - d[j];
  const dg = d[i + 1] - d[j + 1];
  const db = d[i + 2] - d[j + 2];
  return Math.sqrt(dr * dr + dg * dg + db * db);
}

/** boundaryMean / (interiorMean + eps) of adjacent-pixel RGB distance. */
function gridScore(img: ImageData, s: number, stride: number): number {
  const { width, height, data } = img;
  let boundarySum = 0;
  let boundaryCount = 0;
  let interiorSum = 0;
  let interiorCount = 0;
  // vertical neighbors: pair (x-1, x) straddles a boundary when x ≡ 0 (mod s)
  for (let y = 0; y < height; y += stride) {
    for (let x = s; x < width; x++) {
      const i = (y * width + x) * 4;
      const dist = pixelDist(data, i - 4, i);
      if (x % s === 0) {
        boundarySum += dist;
        boundaryCount++;
      } else {
        interiorSum += dist;
        interiorCount++;
      }
    }
  }
  // horizontal neighbors: pair (y-1, y) straddles a boundary when y ≡ 0 (mod s)
  for (let y = s; y < height; y++) {
    const row = y * width * 4;
    const prev = row - width * 4;
    for (let x = 0; x < width; x += stride) {
      const dist = pixelDist(data, prev + x * 4, row + x * 4);
      if (y % s === 0) {
        boundarySum += dist;
        boundaryCount++;
      } else {
        interiorSum += dist;
        interiorCount++;
      }
    }
  }
  const boundaryMean = boundaryCount ? boundarySum / boundaryCount : 0;
  const interiorMean = interiorCount ? interiorSum / interiorCount : 0;
  return boundaryMean / (interiorMean + EPS);
}

/**
 * Detect the source tile-grid size of a tileset image. Returns the best
 * RESIZE_CANDIDATES entry whose grid score is meaningfully above the no-grid
 * baseline AND clearly ahead of the runner-up candidate (guards flat images
 * and ambiguous/tied grids). Returns null when nothing stands out — the caller
 * defaults to 16.
 */
export function detectTileSize(img: ImageData): number | null {
  const stride = img.width * img.height > 262144 ? 2 : 1; // keep large imports fast
  let best: { size: number; score: number } | null = null;
  let runnerUp = 0;
  for (const s of RESIZE_CANDIDATES) {
    if (img.width % s !== 0 || img.height % s !== 0) continue;
    const score = gridScore(img, s, stride);
    if (best === null || score > best.score) {
      runnerUp = best === null ? 0 : best.score;
      best = { size: s, score };
    } else if (score > runnerUp) {
      runnerUp = score;
    }
  }
  if (!best || best.score < DETECT_MARGIN || best.score < DETECT_MARGIN * runnerUp) return null;
  return best.size;
}

/* ------------------------------------------------------------------ */
/* resizeCells                                                         */
/* ------------------------------------------------------------------ */

/**
 * Resize a texture map so each source cell (srcTile px) becomes dstTile px.
 * Output dims are floored to whole source cells (partial cells are dropped);
 * callers pad first (image.padToMultiple) when alignment is not guaranteed.
 */
export function resizeCells(
  img: ImageData,
  srcTile: number,
  dstTile: number,
  method: ResizeMethod = 'auto',
): ImageData {
  if (!Number.isInteger(srcTile) || srcTile < 1 || !Number.isInteger(dstTile) || dstTile < 1) {
    throw new Error(`resizeCells: tile sizes must be positive integers (got ${srcTile} → ${dstTile}).`);
  }
  const k = srcTile / dstTile;
  const integerDownscale = srcTile > dstTile && srcTile % dstTile === 0;
  const useArea = integerDownscale && (method === 'auto' || method === 'area');

  const cellsX = Math.floor(img.width / srcTile);
  const cellsY = Math.floor(img.height / srcTile);
  const out = makeImageData(cellsX * dstTile, cellsY * dstTile);
  if (out.width < 1 || out.height < 1) {
    throw new Error(`resizeCells: image (${img.width}×${img.height}) is smaller than one ${srcTile}px cell.`);
  }
  const src = img.data;
  const dst = out.data;

  for (let cy = 0; cy < cellsY; cy++) {
    for (let cx = 0; cx < cellsX; cx++) {
      if (useArea) {
        // premultiplied box average of each k×k source block (de-halos; exact
        // whenever the block is a single color, i.e. clean pixel art)
        for (let y = 0; y < dstTile; y++) {
          const by = cy * srcTile + y * k;
          for (let x = 0; x < dstTile; x++) {
            const bx = cx * srcTile + x * k;
            let rSum = 0;
            let gSum = 0;
            let bSum = 0;
            let aSum = 0;
            for (let j = 0; j < k; j++) {
              const row = (by + j) * img.width;
              for (let i = 0; i < k; i++) {
                const si = (row + bx + i) * 4;
                const a = src[si + 3];
                rSum += src[si] * a;
                gSum += src[si + 1] * a;
                bSum += src[si + 2] * a;
                aSum += a;
              }
            }
            const di = ((cy * dstTile + y) * out.width + (cx * dstTile + x)) * 4;
            if (aSum === 0) {
              dst[di] = 0;
              dst[di + 1] = 0;
              dst[di + 2] = 0;
              dst[di + 3] = 0;
            } else {
              dst[di] = Math.round(rSum / aSum);
              dst[di + 1] = Math.round(gSum / aSum);
              dst[di + 2] = Math.round(bSum / aSum);
              dst[di + 3] = Math.round(aSum / (k * k));
            }
          }
        }
      } else {
        // nearest-neighbor sampling at ratio srcTile/dstTile (crisp for
        // upscale/equal and non-integer ratios)
        for (let y = 0; y < dstTile; y++) {
          const sy = cy * srcTile + Math.min(srcTile - 1, Math.floor((y * srcTile) / dstTile));
          for (let x = 0; x < dstTile; x++) {
            const sx = cx * srcTile + Math.min(srcTile - 1, Math.floor((x * srcTile) / dstTile));
            const si = (sy * img.width + sx) * 4;
            const di = ((cy * dstTile + y) * out.width + (cx * dstTile + x)) * 4;
            dst[di] = src[si];
            dst[di + 1] = src[si + 1];
            dst[di + 2] = src[si + 2];
            dst[di + 3] = src[si + 3];
          }
        }
      }
    }
  }
  return out;
}
