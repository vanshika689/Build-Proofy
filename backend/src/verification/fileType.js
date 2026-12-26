import sharp from 'sharp';
import { AppError } from '../utils/errors.js';

export const maxFileBytes = 10 * 1024 * 1024;
export const maxPixels = 40_000_000;
const imageTypes = { jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp' };

const refused = (message) => new AppError(415, 'unsupported_file', message);

// The real type comes from the content; the name and declared type are ignored
export async function inspectFile(content, { markdown = false } = {}) {
  if (!content?.length) throw new AppError(400, 'empty_file', 'The file is empty.');
  if (content.length > maxFileBytes) {
    throw new AppError(413, 'file_too_large', 'Files can be up to 10 MB.');
  }
  if (content.subarray(0, 1024).includes('%PDF-')) {
    return { kind: 'document', mimeType: 'application/pdf', extension: 'pdf' };
  }
  const start = content.subarray(0, 12);
  const looksLikeImage =
    start.subarray(0, 3).equals(Buffer.from([0xff, 0xd8, 0xff])) ||
    start.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10])) ||
    (start.toString('latin1', 0, 4) === 'RIFF' && start.toString('latin1', 8) === 'WEBP');
  if (looksLikeImage) {
    try {
      const image = sharp(content, { limitInputPixels: maxPixels });
      const { format } = await image.metadata();
      if (!imageTypes[format]) throw new Error('unsupported image');
      // Reading the pixels proves that the file is complete
      await image.resize(8, 8, { fit: 'fill' }).toBuffer();
      return {
        kind: 'image',
        mimeType: imageTypes[format],
        extension: format === 'jpeg' ? 'jpg' : format,
      };
    } catch {
      throw refused('This image is damaged or too large.');
    }
  }
  let text;
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(content);
  } catch {
    throw refused('Use a JPEG, PNG or WebP image, a PDF, or a plain text file.');
  }
  // eslint-disable-next-line no-control-regex
  if (/[\x00-\x08\x0e-\x1f]/.test(text)) {
    throw refused('Use a JPEG, PNG or WebP image, a PDF, or a plain text file.');
  }
  if (!text.trim()) throw new AppError(400, 'empty_file', 'The file has no text.');
  return {
    kind: 'document',
    mimeType: markdown ? 'text/markdown' : 'text/plain',
    extension: markdown ? 'md' : 'txt',
  };
}
