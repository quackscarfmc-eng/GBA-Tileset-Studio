// Browser image IO helpers (client-side only).
export function newCanvas(w: number, h: number): HTMLCanvasElement {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  return c;
}

/** ImageData constructor guarded for non-browser environments (SSR/tests). */
export function makeImageData(w: number, h: number): ImageData {
  if (typeof ImageData !== 'undefined') return new ImageData(w, h);
  return { width: w, height: h, data: new Uint8ClampedArray(w * h * 4) } as ImageData;
}

/** Decode an image file into raw RGBA ImageData via createImageBitmap. */
export async function fileToImageData(file: File | Blob): Promise<ImageData> {
  const bitmap = await createImageBitmap(file);
  const canvas = newCanvas(bitmap.width, bitmap.height);
  const ctx = canvas.getContext('2d', { willReadFrequently: true });
  if (!ctx) throw new Error('Canvas 2D unavailable');
  ctx.drawImage(bitmap, 0, 0);
  bitmap.close();
  return ctx.getImageData(0, 0, canvas.width, canvas.height);
}

/** Pad with transparent pixels (bottom/right) so width/height are multiples of
 *  `multiple`; content stays top-left anchored. Import flows run this before
 *  slicing texture maps into fixed-size cells. Returns the input untouched if
 *  already aligned. */
export function padToMultiple(img: ImageData, multiple: number): ImageData {
  if (!Number.isInteger(multiple) || multiple < 1) {
    throw new Error('padToMultiple: multiple must be a positive integer');
  }
  const pw = Math.ceil(img.width / multiple) * multiple;
  const ph = Math.ceil(img.height / multiple) * multiple;
  if (pw === img.width && ph === img.height) return img;
  const out = makeImageData(pw, ph);
  for (let y = 0; y < img.height; y++) {
    out.data.set(img.data.subarray(y * img.width * 4, (y + 1) * img.width * 4), y * pw * 4);
  }
  return out;
}

export function imageDataToCanvas(img: ImageData): HTMLCanvasElement {
  const canvas = newCanvas(img.width, img.height);
  const ctx = canvas.getContext('2d');
  if (ctx) ctx.putImageData(img, 0, 0);
  return canvas;
}

export async function canvasToPngBlob(canvas: HTMLCanvasElement): Promise<Blob> {
  return new Promise<Blob>((resolve, reject) => {
    canvas.toBlob((blob) => {
      if (blob) resolve(blob);
      else reject(new Error('PNG encode failed'));
    }, 'image/png');
  });
}

/** Trigger a browser download for a Blob. */
export function downloadBlob(blob: Blob, fileName: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = fileName;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 4000);
}
