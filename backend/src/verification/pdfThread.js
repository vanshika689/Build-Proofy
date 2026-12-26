import { parentPort, workerData } from 'node:worker_threads';
import { getDocumentProxy } from 'unpdf';

// Runs in its own thread, see readPdf in documentText.js
const { content, maxPages, maxText } = workerData;

async function read() {
  let pdf;
  try {
    pdf = await getDocumentProxy(content, { isEvalSupported: false, verbosity: 0 });
    let text = '';
    const pages = Math.min(pdf.numPages, maxPages);
    for (let number = 1; number <= pages && text.length < maxText; number++) {
      const page = await pdf.getPage(number);
      const { items } = await page.getTextContent();
      text += `${items.map((item) => item.str + (item.hasEOL ? '\n' : ' ')).join('')}\n`;
      page.cleanup();
    }
    const clean = text.replace(/[ \t]+/g, ' ').trim();
    return {
      status: clean ? 'ok' : 'no_text',
      text: clean.slice(0, maxText),
      pages: pdf.numPages,
      truncated: pdf.numPages > maxPages || clean.length > maxText,
    };
  } catch (error) {
    const locked = error?.name === 'PasswordException';
    return { status: locked ? 'locked' : 'unreadable', text: '', pages: null, truncated: false };
  }
}

parentPort.postMessage(await read());
