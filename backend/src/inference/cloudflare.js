import { nextUtcDay, ServiceUnavailable } from '../utils/errors.js';

const minutes = (count) => new Date(Date.now() + count * 60_000);

// Quick repeats inside one request for rate limits and brief outages; longer waits are left to
// the verification worker, which keeps the job and its evidence
const tries = 3;
const firstWaitMs = 1000;
const longestWaitMs = 8000;
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const transient = (status) => status === 429 || status >= 500;

export function createCloudflareProvider(
  env,
  { fetch = globalThis.fetch, sleep = pause, random = Math.random } = {},
) {
  function waitBefore(attempt, response) {
    const asked = Number(response?.headers?.get?.('retry-after')) * 1000;
    const growing = firstWaitMs * 2 ** (attempt - 1) * (0.75 + random() * 0.5);
    return Math.min(longestWaitMs, asked > 0 ? asked : growing);
  }

  const url = `https://api.cloudflare.com/client/v4/accounts/${env.CLOUDFLARE_ACCOUNT_ID}/ai/v1/chat/completions`;

  function failure(status, body) {
    const codes = (body?.errors ?? [body?.error]).map((error) => Number(error?.code));
    const detail = `hosted model answered ${status} (${codes.filter(Boolean).join(', ') || 'no code'})`;
    if (codes.includes(3036)) {
      return new ServiceUnavailable('quota', detail, { retryAt: nextUtcDay() });
    }
    // Wrong credentials or a removed model need the owner, so waiting work retries slowly.
    // Other failures are retried by the worker with growing waits
    const permanent = [400, 401, 403, 404, 410].includes(status);
    return new ServiceUnavailable(
      'provider_unavailable',
      detail,
      permanent ? { retryAt: minutes(60) } : {},
    );
  }

  return {
    name: 'cloudflare',
    model: env.INFERENCE_MODEL,

    async complete({ system, text, images = [], jsonSchema, maxTokens }) {
      const content = images.length
        ? [
            { type: 'text', text },
            ...images.map((image) => ({
              type: 'image_url',
              image_url: { url: `data:${image.type};base64,${image.data.toString('base64')}` },
            })),
          ]
        : text;
      const send = () =>
        fetch(url, {
          method: 'POST',
          headers: {
            authorization: `Bearer ${env.CLOUDFLARE_API_TOKEN}`,
            'content-type': 'application/json',
          },
          body: JSON.stringify({
            model: env.INFERENCE_MODEL,
            messages: [
              { role: 'system', content: system },
              { role: 'user', content },
            ],
            response_format: { type: 'json_schema', json_schema: jsonSchema },
            chat_template_kwargs: { enable_thinking: false },
            temperature: 0.1,
            max_tokens: maxTokens,
          }),
          signal: AbortSignal.timeout(env.INFERENCE_TIMEOUT_SECONDS * 1000),
        });

      let response;
      let body;
      for (let attempt = 1; ; attempt++) {
        try {
          response = await send();
        } catch (error) {
          // After a timeout the model may still be working, so it is not asked again at once
          if (error?.name !== 'TimeoutError' && attempt < tries) {
            await sleep(waitBefore(attempt));
            continue;
          }
          throw new ServiceUnavailable('provider_unavailable', 'hosted model did not answer', {
            cause: error,
          });
        }
        body = await response.json().catch(() => null);
        if (response.ok && body?.success !== false) break;
        const problem = failure(response.status, body);
        if (problem.reason === 'quota' || !transient(response.status) || attempt >= tries) {
          throw problem;
        }
        await sleep(waitBefore(attempt, response));
      }

      const result = body?.result ?? body;
      const usage = result?.usage ?? {};
      return {
        output: result?.choices?.[0]?.message?.content ?? result?.response ?? null,
        inputTokens: Number(usage.prompt_tokens) || null,
        outputTokens: Number(usage.completion_tokens) || null,
      };
    },
  };
}
