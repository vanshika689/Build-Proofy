import { createHash } from 'node:crypto';
import sharp from 'sharp';
import { maxPixels } from './fileType.js';

export const sha256 = (content) => createHash('sha256').update(content).digest('hex');

const size = 32;
const kept = 8;
const cosines = Array.from({ length: kept }, (_, u) =>
  Array.from({ length: size }, (_, x) => Math.cos(((2 * x + 1) * u * Math.PI) / (2 * size))),
);

// 64-bit perceptual hash: similar pictures differ in few bits after resizing or compression.
// Returns null for nearly uniform pictures, whose hash would match anything blank
export async function perceptualHash(image) {
  const pixels = await sharp(image, { limitInputPixels: maxPixels })
    .rotate()
    .flatten({ background: '#ffffff' })
    .grayscale()
    .resize(size, size, { fit: 'fill' })
    .raw()
    .toBuffer();
  const mean = pixels.reduce((sum, value) => sum + value, 0) / pixels.length;
  const variance = pixels.reduce((sum, value) => sum + (value - mean) ** 2, 0) / pixels.length;
  if (Math.sqrt(variance) < 3) return null;

  const values = [];
  for (let v = 0; v < kept; v++) {
    for (let u = 0; u < kept; u++) {
      let sum = 0;
      for (let y = 0; y < size; y++) {
        for (let x = 0; x < size; x++) sum += pixels[y * size + x] * cosines[u][x] * cosines[v][y];
      }
      values.push(sum);
    }
  }
  // The first value is only the average brightness
  const sorted = values.slice(1).sort((a, b) => a - b);
  const median = sorted[Math.floor(sorted.length / 2)];
  let hash = 0n;
  values.forEach((value, index) => {
    if (index > 0 && value > median) hash |= 1n << BigInt(index);
  });
  return hash.toString(16).padStart(16, '0');
}

export function hashDistance(a, b) {
  let difference = BigInt(`0x${a}`) ^ BigInt(`0x${b}`);
  let count = 0;
  while (difference) {
    count += Number(difference & 1n);
    difference >>= 1n;
  }
  return count;
}
