import { createRequire } from 'node:module';
import path from 'node:path';
import sharp from 'sharp';
import { maxPixels } from './fileType.js';

const languageData = path.join(
  path.dirname(createRequire(import.meta.url).resolve('@tesseract.js-data/eng/package.json')),
  '4.0.0_best_int',
);

// Reads one image at a time in a separate thread that is stopped afterwards, to keep memory low
export function createTextReader({ enabled, timeoutMs, logger }) {
  let queue = Promise.resolve();

  async function recognize(content) {
    const started = Date.now();
    const { createWorker } = await import('tesseract.js');
    const image = await sharp(content, { limitInputPixels: maxPixels })
      .rotate()
      .flatten({ background: '#ffffff' })
      .grayscale()
      .resize(1600, 1600, { fit: 'inside', withoutEnlargement: true })
      .png()
      .toBuffer();
    let worker;
    let timer;
    let expired = false;
    try {
      const work = (async () => {
        worker = await createWorker('eng', 1, {
          langPath: languageData,
          cacheMethod: 'none',
          gzip: true,
          errorHandler: () => {},
        });
        if (expired) {
          await worker.terminate();
          return null;
        }
        return (await worker.recognize(image)).data;
      })();
      work.catch(() => {});
      const limit = new Promise((resolve) => {
        timer = setTimeout(() => {
          expired = true;
          resolve(null);
        }, timeoutMs);
      });
      const data = await Promise.race([work, limit]);
      logger.info({ ms: Date.now() - started, finished: data !== null }, 'text recognition');
      if (!data) return { status: 'timeout', text: '', confidence: null };
      return {
        status: 'ok',
        text: data.text.trim().slice(0, 8000),
        confidence: Math.round(data.confidence),
      };
    } finally {
      clearTimeout(timer);
      await worker?.terminate().catch(() => {});
    }
  }

  return {
    async read(content) {
      if (!enabled) return { status: 'disabled', text: '', confidence: null };
      const result = queue.then(() => recognize(content));
      queue = result.catch(() => {});
      try {
        return await result;
      } catch (error) {
        logger.warn({ err: error }, 'text recognition failed');
        return { status: 'failed', text: '', confidence: null };
      }
    },
  };
}
