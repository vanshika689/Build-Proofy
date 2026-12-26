import { ServiceUnavailable } from '../utils/errors.js';

// Local model for development only; production settings refuse it
export function createOllamaProvider(env, { fetch = globalThis.fetch } = {}) {
  return {
    name: 'ollama',
    model: env.INFERENCE_MODEL,

    async complete({ system, text, images = [], jsonSchema, maxTokens }) {
      let response;
      try {
        response = await fetch(`${env.OLLAMA_URL.replace(/\/$/, '')}/api/chat`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({
            model: env.INFERENCE_MODEL,
            stream: false,
            think: false,
            format: jsonSchema,
            options: { temperature: 0.1, num_predict: maxTokens },
            messages: [
              { role: 'system', content: system },
              {
                role: 'user',
                content: text,
                images: images.map((image) => image.data.toString('base64')),
              },
            ],
          }),
          signal: AbortSignal.timeout(env.INFERENCE_TIMEOUT_SECONDS * 1000),
        });
      } catch (error) {
        throw new ServiceUnavailable('provider_unavailable', 'local model did not answer', {
          cause: error,
        });
      }
      if (!response.ok) {
        throw new ServiceUnavailable(
          'provider_unavailable',
          `local model answered ${response.status}`,
        );
      }
      const body = await response.json();
      return {
        output: body.message?.content,
        inputTokens: body.prompt_eval_count ?? null,
        outputTokens: body.eval_count ?? null,
      };
    },
  };
}
