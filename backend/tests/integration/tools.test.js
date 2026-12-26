import { generateKeyPairSync } from 'node:crypto';
import { existsSync } from 'node:fs';
import { createServer } from 'node:http';
import { once } from 'node:events';
import sharp from 'sharp';
import { chromium } from 'playwright-core';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createPushSender } from '../../src/integrations/pushSender.js';
import { runBrowserChecks } from '../../src/verification/browserChecks.js';
import { createTextReader } from '../../src/verification/ocr.js';

const logger = { info() {}, warn() {} };

describe('text recognition', () => {
  const picture = sharp(
    Buffer.from(
      `<svg xmlns="http://www.w3.org/2000/svg" width="900" height="300">
         <rect width="900" height="300" fill="white"/>
         <text x="40" y="170" font-size="72" font-family="Arial, sans-serif">Invoice total 250</text>
       </svg>`,
    ),
  )
    .png()
    .toBuffer();

  it('reads printed words without the internet', async () => {
    const reader = createTextReader({ enabled: true, timeoutMs: 60_000, logger });
    const result = await reader.read(await picture);
    expect(result.status).toBe('ok');
    expect(result.text).toMatch(/Invoice total 250/i);
  }, 90_000);

  it('gives up after the time limit and survives broken files', async () => {
    const reader = createTextReader({ enabled: true, timeoutMs: 1, logger });
    expect((await reader.read(await picture)).status).toBe('timeout');
    expect((await reader.read(Buffer.from('no image'))).status).toBe('failed');
    const off = createTextReader({ enabled: false, timeoutMs: 1, logger });
    expect((await off.read(Buffer.alloc(0))).status).toBe('disabled');
  }, 30_000);
});

describe('push messages', () => {
  const { privateKey } = generateKeyPairSync('rsa', {
    modulusLength: 2048,
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    publicKeyEncoding: { type: 'spki', format: 'pem' },
  });
  const env = {
    FIREBASE_SERVICE_ACCOUNT: JSON.stringify({
      project_id: 'demo',
      client_email: 'push@demo.test',
      private_key: privateKey,
    }),
  };
  const json = (body, status = 200) => new Response(JSON.stringify(body), { status });

  it('carry no task title and reuse the access token', async () => {
    const calls = [];
    const sender = createPushSender(env, {
      fetch: async (url, options) => {
        calls.push({ url: String(url), body: String(options.body) });
        return String(url).includes('oauth2')
          ? json({ access_token: 'access', expires_in: 3600 })
          : json({ name: 'message' });
      },
    });
    const message = { kind: 'verification_finished', task_id: 'task-1', title: 'Secret plan' };
    expect(await sender.send('phone', message)).toBe('sent');
    expect(await sender.send('phone', message)).toBe('sent');
    expect(calls).toHaveLength(3);
    expect(calls[1].url).toBe('https://fcm.googleapis.com/v1/projects/demo/messages:send');
    expect(JSON.parse(calls[1].body).message.data.taskId).toBe('task-1');
    expect(JSON.stringify(calls)).not.toContain('Secret plan');
  });

  it('recognise phones that are gone', async () => {
    const answer = (response) =>
      createPushSender(env, {
        fetch: async (url) =>
          String(url).includes('oauth2')
            ? json({ access_token: 'access', expires_in: 3600 })
            : response,
      }).send('phone', { kind: 'deadline' });
    expect(await answer(json({ error: 'UNREGISTERED' }, 404))).toBe('unregistered');
    await expect(answer(json({}, 500))).rejects.toThrow('500');
    expect(() => createPushSender({ FIREBASE_SERVICE_ACCOUNT: '{}' })).toThrow('not a valid');
    expect(createPushSender({}).available).toBe(false);
  });
});

// Needs an installed Chrome, as on most computers and build servers
const chrome = (() => {
  try {
    return [
      'C:/Program Files/Google/Chrome/Application/chrome.exe',
      '/opt/google/chrome/chrome',
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    ].some((path) => existsSync(path));
  } catch {
    return false;
  }
})();

const page = `<!doctype html><title>Demo</title>
<h1>Counter</h1><output id="n">0</output>
<button onclick="n.textContent = Number(n.textContent) + 1">Plus</button>
<button onclick="n.textContent = Number(n.textContent) - 1">Minus</button>
<button onclick="n.textContent = 0">Reset</button>
<button onclick="n.textContent = Number(n.textContent) + 2">Double</button>
<a href="/about">About</a>
<form onsubmit="event.preventDefault(); done.textContent = 'Thank you'">
  <input type="email" required><button>Send</button></form><p id="done"></p>
<input id="todo" aria-label="Todo"><button onclick="list.textContent = todo.value">Add</button>
<p id="list"></p>`;
const pages = {
  '/': page,
  '/about': '<h1>Our team</h1>',
  '/wide': '<div style="width:1500px">wide</div>',
  '/login': `<form><input type="password"><button>Enter</button></form>`,
  '/private': `<output id="r">waiting</output>
    <script>fetch('http://169.254.169.254/').then(() => r.textContent = 'reached',
      () => r.textContent = 'stopped')</script><a href="#x">Show</a>`,
};

describe.skipIf(!chrome)('browser checks', () => {
  let server;
  let browser;
  let origin;
  const requests = [];
  beforeAll(async () => {
    server = createServer((req, res) => {
      requests.push(`${req.method} ${req.url}`);
      res.setHeader('content-type', 'text/html');
      res.statusCode = pages[req.url] ? 200 : 404;
      res.end(pages[req.url] ?? 'missing');
    }).listen(0, '127.0.0.1');
    await once(server, 'listening');
    origin = `http://127.0.0.1:${server.address().port}`;
    browser = await chromium.launch({ channel: 'chrome' });
  });
  afterAll(async () => {
    await browser?.close();
    server?.closeAllConnections();
    server?.close();
  });

  // Only the test server counts as public here
  const guard = {
    checkUrl: (url) => new URL(url),
    async resolvePublic(url) {
      if (new URL(url).hostname !== '127.0.0.1') throw new Error('private');
    },
  };
  const run = async (check, path = '/') =>
    (
      await runBrowserChecks({
        runner: { use: (work) => work(browser) },
        guard,
        address: origin + path,
        checks: [check],
      })
    )[0];

  it.each([
    [{ kind: 'counter', increment: 'Plus', decrement: 'Minus', reset: 'Reset' }, '/', 'passed'],
    [{ kind: 'counter', increment: 'Double' }, '/', 'failed'],
    [{ kind: 'counter', increment: 'Absent' }, '/', 'failed'],
    [{ kind: 'form', submit: 'Send', expect: 'Thank you' }, '/', 'passed'],
    [{ kind: 'form', submit: 'Send', expect: 'Goodbye' }, '/', 'failed'],
    [{ kind: 'form', submit: 'Enter', expect: 'Hello' }, '/login', 'unavailable'],
    [{ kind: 'navigation', link: 'About', expect: 'Our team' }, '/', 'passed'],
    [{ kind: 'input', button: 'Add' }, '/', 'passed'],
    [{ kind: 'responsive' }, '/about', 'passed'],
    [{ kind: 'responsive' }, '/wide', 'failed'],
    [{ kind: 'responsive' }, '/missing', 'unavailable'],
    // The page cannot reach a private address through the browser
    [{ kind: 'navigation', link: 'Show', expect: 'stopped' }, '/private', 'unavailable'],
  ])(
    '%j on %s: %s',
    async (check, path, expected) => {
      const outcome = await run(check, path);
      expect(outcome.result, outcome.detail).toBe(expected);
    },
    45_000,
  );

  it('never send anything but the tested form', () => {
    expect(requests.filter((request) => !request.startsWith('GET'))).toEqual([]);
  });
});
