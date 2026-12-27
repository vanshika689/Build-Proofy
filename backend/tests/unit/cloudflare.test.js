import { describe, expect, it } from 'vitest';
import { createCloudflareProvider } from '../../src/inference/cloudflare.js';
import { ServiceUnavailable } from '../../src/utils/errors.js';

const env = {
  CLOUDFLARE_ACCOUNT_ID: 'a'.repeat(32),
  CLOUDFLARE_API_TOKEN: 'test-token',
  INFERENCE_MODEL: '@cf/test/model',
  INFERENCE_TIMEOUT_SECONDS: 30,
};
const reply = (status, body, headers = {}) => ({
  ok: status < 400,
  status,
  headers: new Headers(headers),
  json: async () => body,
});
const answered = reply(200, {
  result: { choices: [{ message: { content: '{"ok":true}' } }], usage: {} },
});
const request = { system: 's', text: 't', jsonSchema: {}, maxTokens: 10 };

function provider(answers) {
  const waits = [];
  const queue = [...answers];
  let calls = 0;
  const fetch = async () => {
    calls++;
    const next = queue.shift();
    if (next instanceof Error) throw next;
    return next;
  };
  const model = createCloudflareProvider(env, {
    fetch,
    sleep: async (ms) => waits.push(ms),
    random: () => 0.5,
  });
  return { model, waits, calls: () => calls };
}

describe('the Cloudflare model', () => {
  it('tries again with growing waits after a rate limit or a server error', async () => {
    const { model, waits, calls } = provider([reply(429, {}), reply(503, {}), answered]);
    expect((await model.complete(request)).output).toBe('{"ok":true}');
    expect(calls()).toBe(3);
    expect(waits).toEqual([1000, 2000]);
  });

  it('follows the wait the service asks for, up to a limit', async () => {
    const { model, waits } = provider([
      reply(429, {}, { 'retry-after': '3' }),
      reply(429, {}, { 'retry-after': '60' }),
      answered,
    ]);
    await model.complete(request);
    expect(waits).toEqual([3000, 8000]);
  });

  it('stops after three tries and leaves later waits to the worker', async () => {
    const { model, calls } = provider([reply(500, {}), reply(500, {}), reply(500, {})]);
    const error = await model.complete(request).catch((problem) => problem);
    expect(error).toBeInstanceOf(ServiceUnavailable);
    expect(error.reason).toBe('provider_unavailable');
    expect(error.retryAt).toBeUndefined();
    expect(calls()).toBe(3);
  });

  it('does not repeat a used-up allowance or a refused request', async () => {
    const quota = provider([reply(429, { errors: [{ code: 3036 }] })]);
    const used = await quota.model.complete(request).catch((problem) => problem);
    expect(used.reason).toBe('quota');
    expect(used.retryAt).toBeInstanceOf(Date);
    expect(quota.calls()).toBe(1);

    const refused = provider([reply(401, {})]);
    const wrong = await refused.model.complete(request).catch((problem) => problem);
    expect(wrong.reason).toBe('provider_unavailable');
    expect(wrong.retryAt.getTime()).toBeGreaterThan(Date.now() + 50 * 60_000);
    expect(refused.calls()).toBe(1);
  });

  it('tries again after a lost connection, but not after a timeout', async () => {
    const lost = provider([new TypeError('fetch failed'), answered]);
    await lost.model.complete(request);
    expect(lost.calls()).toBe(2);

    const timeout = Object.assign(new Error('timed out'), { name: 'TimeoutError' });
    const slow = provider([timeout, answered]);
    const error = await slow.model.complete(request).catch((problem) => problem);
    expect(error.reason).toBe('provider_unavailable');
    expect(slow.calls()).toBe(1);
  });
});
