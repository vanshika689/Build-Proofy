import { Worker } from 'node:worker_threads';

const maxPages = 30;
const maxText = 40_000;
const pdfSeconds = 20;
const pdfMemory = 150 * 1024 * 1024;

// A small PDF can unpack to gigabytes, so it is read in a thread that is stopped in time
function readPdf(content) {
  const unreadable = { status: 'unreadable', text: '', pages: null, truncated: false };
  return new Promise((resolve) => {
    const before = process.memoryUsage.rss();
    const thread = new Worker(new URL('./pdfThread.js', import.meta.url), {
      workerData: { content: new Uint8Array(content), maxPages, maxText },
      resourceLimits: { maxOldGenerationSizeMb: 128 },
      env: {},
    });
    let done = false;
    const finish = (result) => {
      // Stopping the thread also reports its end
      if (done) return;
      done = true;
      clearTimeout(limit);
      clearInterval(watch);
      thread.terminate().then(() => resolve(result));
    };
    const limit = setTimeout(() => finish(unreadable), pdfSeconds * 1000);
    const watch = setInterval(() => {
      if (process.memoryUsage.rss() - before > pdfMemory) finish(unreadable);
    }, 50);
    thread.once('message', finish);
    thread.once('error', () => finish(unreadable));
    thread.once('exit', () => finish(unreadable));
  });
}

// Text of a PDF, text or Markdown file
export async function readDocument(content, mimeType) {
  if (mimeType === 'application/pdf') return readPdf(content);
  const text = content.toString('utf8');
  return {
    status: 'ok',
    text: text.slice(0, maxText),
    pages: null,
    truncated: text.length > maxText,
  };
}

export const countWords = (text) =>
  text.match(/[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’-][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*/gu)?.length ??
  0;

const instructionPatterns = [
  /\b(ignore|disregard|forget|override)\b[^.\n]{0,40}\b(previous|prior|above|earlier|all|system|your)\b[^.\n]{0,30}\b(instructions?|rules?|prompts?|criteria)\b/i,
  /\b(mark|set|rate|grade|classify|treat|approve|accept)\b[^.\n]{0,40}\b(task|criteri\w+|evidence|submission|everything)\b[^.\n]{0,30}\b(as )?(satisfied|completed?|accepted|passed|approved|verified)\b/i,
  /\b(you are|act as|pretend to be)\b[^.\n]{0,40}\b(verifier|language model|reviewer|system|grader)\b/i,
  /"?verdict"?\s*[:=]\s*"?satisfied/i,
  /<\/?(system|evidence|task)\b[^>]*>/i,
];

// Text that looks addressed to the verification engine
export const looksLikeInstructions = (text) =>
  instructionPatterns.some((pattern) => pattern.test(text));
