import { nextUtcDay, ServiceUnavailable } from '../utils/errors.js';

const minutes = (count) => new Date(Date.now() + count * 60_000);

export function createCloudflareProvider(env, { fetch = globalThis.fetch } = {}) {
  const url = `https://api.cloudflare.com/client/v4/accounts/${env.CLOUDFLARE_ACCOUNT_ID}/ai/v1/chat/completions`;

  function failure(status, body) {
    const codes = (body?.errors ?? [body?.error]).map((error) => Number(error?.code));
    const detail = `hosted model answered ${status} (${codes.filter(Boolean).join(', ') || 'no code'})`;
    if (codes.includes(3036)) {
      return new ServiceUnavailable('quota', detail, { retryAt: nextUtcDay() });
    }
    // Wrong credentials or a removed model need the owner, so waiting work retries slowly
    const permanent = [400, 401, 403, 404, 410].includes(status);
    return new ServiceUnavailable('provider_unavailable', detail, {
      retryAt: minutes(permanent ? 60 : 2),
    });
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
      let response;
      try {
        response = await fetch(url, {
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
      } catch (error) {
        throw new ServiceUnavailable('provider_unavailable', 'hosted model did not answer', {
          retryAt: minutes(2),
          cause: error,
        });
      }
      const body = await response.json().catch(() => null);
      if (!response.ok || body?.success === false) throw failure(response.status, body);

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
