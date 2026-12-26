import exifr from 'exifr';
import sharp from 'sharp';
import { maxPixels } from './fileType.js';

const editors = /photoshop|gimp|lightroom|snapseed|picsart|canva|pixelmator|affinity/i;
const shortText = (value) => (typeof value === 'string' ? value.trim().slice(0, 80) : '');

// Location is never read. Missing metadata is normal and means nothing by itself
export async function readImageFacts(content) {
  const { width, height, format } = await sharp(content).metadata();
  const exif = await exifr
    .parse(content, {
      gps: false,
      pick: ['Make', 'Model', 'Software', 'DateTimeOriginal', 'CreateDate'],
    })
    .catch(() => undefined);
  const taken = exif?.DateTimeOriginal ?? exif?.CreateDate;
  const software = shortText(exif?.Software);
  return {
    width,
    height,
    format,
    takenAt: taken instanceof Date && !Number.isNaN(Number(taken)) ? taken.toISOString() : null,
    camera: `${shortText(exif?.Make)} ${shortText(exif?.Model)}`.trim() || null,
    editedWith: editors.test(software) ? software : null,
  };
}

// Smaller copy without metadata, which is all the hosted model receives
export async function imageForAnalysis(content) {
  const data = await sharp(content, { limitInputPixels: maxPixels })
    .rotate()
    .flatten({ background: '#ffffff' })
    .resize(1280, 1280, { fit: 'inside', withoutEnlargement: true })
    .jpeg({ quality: 82 })
    .toBuffer();
  return { type: 'image/jpeg', data };
}
