import { metrics } from '../services/usageService.js';
import { nextUtcDay, ServiceUnavailable } from '../utils/errors.js';

const sessionSeconds = 60;

// Opens pages in a hosted browser, or in an installed Chrome during development
export function createBrowserRunner({ env, usage, logger }) {
  let queue = Promise.resolve();

  async function open() {
    const { chromium } = await import('playwright-core');
    if (env.BROWSER_PROVIDER === 'local') return chromium.launch({ channel: 'chrome' });
    const address =
      `wss://api.cloudflare.com/client/v4/accounts/${env.CLOUDFLARE_ACCOUNT_ID}` +
      `/browser-run/devtools/browser?keep_alive=${sessionSeconds * 1000}`;
    try {
      return await chromium.connectOverCDP(address, {
        headers: { authorization: `Bearer ${env.CLOUDFLARE_API_TOKEN}` },
        timeout: 30_000,
      });
    } catch (error) {
      const limited = /\b429\b|limit exceeded/i.test(error.message);
      const daily = /time limit exceeded/i.test(error.message);
      throw new ServiceUnavailable(limited ? 'quota' : 'provider_unavailable', 'no browser', {
        retryAt: daily ? nextUtcDay() : new Date(Date.now() + 60_000),
      });
    }
  }

  const run = (work) =>
    usage.withShared(
      metrics.browser,
      sessionSeconds,
      env.LIMIT_BROWSER_SECONDS_PER_DAY,
      async (settle) => {
        const started = Date.now();
        let browser;
        let timer;
        try {
          browser = await open();
          const limit = new Promise((resolve, reject) => {
            timer = setTimeout(
              () => reject(new ServiceUnavailable('provider_unavailable', 'browser time ran out')),
              (sessionSeconds - 5) * 1000,
            );
          });
          return await Promise.race([work(browser), limit]);
        } finally {
          clearTimeout(timer);
          await browser?.close().catch(() => {});
          const seconds = browser ? (Date.now() - started) / 1000 : 0;
          settle(seconds);
          logger.info({ seconds: Math.ceil(seconds) }, 'browser session finished');
        }
      },
    );

  return {
    available: env.BROWSER_PROVIDER !== 'none',
    // One session at a time keeps memory and the shared allowance under control
    use(work) {
      const result = queue.then(() => run(work));
      queue = result.catch(() => {});
      return result;
    },
  };
}
